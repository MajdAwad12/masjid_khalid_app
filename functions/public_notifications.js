"use strict";
/* eslint-disable require-jsdoc, valid-jsdoc */

// Publication routing and delivery receipts are server-owned.
const crypto = require("node:crypto");
const {onDocumentCreated, onDocumentWritten} =
    require("firebase-functions/v2/firestore");
const {getMessaging} = require("firebase-admin/messaging");
const {FieldPath} = require("firebase-admin/firestore");
const {onCall, HttpsError} = require("firebase-functions/v2/https");

const DELIVERY_COLLECTION = "security_public_notification_deliveries";

const kinds = {
  announcements: {
    functionName: "notifyNewAnnouncement",
    title: "إعلان جديد من المسجد:",
    section: "1",
  },
  courses: {
    functionName: "notifyNewCourse",
    title: "📚 دورة جديدة في المسجد",
    section: "2",
  },
  activities: {
    functionName: "notifyNewActivity",
    title: "نشاط جديد في المسجد",
    section: "3",
  },
  homework: {
    functionName: "notifyNewHomework",
    title: "✏️ وظيفة بيتية جديدة",
    section: "4",
  },
};

function publiclyVisible(kind, data) {
  if (!data || typeof data.title !== "string" || !data.title.trim()) {
    return false;
  }
  return kind === "announcements" || data.isVisible === true;
}

const installations = "security_public_installations";
const tokenOwners = "security_public_token_owners";
const digest = (text) => crypto.createHash("sha256").update(text).digest("hex");
const freshnessMs = 90 * 86400000;

function publicNotificationBody(title, reviewedTitle, hiddenNotice,
    exactTitle) {
  // Check the entire title before formatting. Legacy announcements can exceed
  // the editors' 120-character limit. Do not fall back to their description.
  const comparable = title.normalize("NFKC").replace(/\p{Cf}/gu, "");
  const contact = /@|https?:\/\/|www\.|\p{Nd}(?:[\s()+./\p{Pd}]*\p{Nd}){6}/iu;
  if (reviewedTitle !== title || title.length > 240 ||
      contact.test(comparable)) {
    return hiddenNotice ? "تنويه من إدارة المسجد." :
      "افتح التطبيق للاطلاع على التفاصيل.";
  }
  return exactTitle ? title : title.replace(/\s+/gu, " ");
}

function messageFor(kind, data, token, reviewedTitle, hiddenNotice = false) {
  const config = kinds[kind];
  const recording = kind === "announcements" && data.kind === "recordedLesson";
  const news = kind === "announcements" && !recording;
  let title = config.title;
  if (recording) title = "درس مسجّل جديد";
  if (hiddenNotice) {
    title = recording ? "تنويه عن درس مسجّل" : "تذكير:";
  }
  if (kind === "activities" && data.kind === "trip") title = "رحلة جديدة";
  return {
    token,
    notification: {
      title,
      body: publicNotificationBody(news ? data.title : data.title.trim(),
          reviewedTitle, hiddenNotice, news),
    },
    data: {type: "new_public_item", section: config.section,
      kind: recording ? "recordedLesson" : kind},
    android: {priority: "high"}, apns: {payload: {aps: {sound: "default"}}},
  };
}

// Possession of the installation secret authorizes changes only to that
// installation. The caller cannot set an owner UID or claim a bound token.
async function syncInstallation(db, req) {
  const {deviceKey, token, bindPublisher} = req.data || {};
  if (typeof deviceKey !== "string" || !/^[a-f0-9]{64}$/.test(deviceKey) ||
      (bindPublisher !== true && token !== null && (typeof token !== "string" ||
      !/^\S{20,4096}$/.test(token)))) {
    throw new HttpsError("invalid-argument", "Invalid installation.");
  }
  const id = digest("publication:" + deviceKey);
  const ref = db.collection(installations).doc(id);
  const owners = db.collection(tokenOwners);
  const ownerUid = req.auth?.uid ?? null;
  await db.runTransaction(async (tx) => {
    if (ownerUid && (token || bindPublisher === true)) {
      const profile = await tx.get(db.collection("users").doc(ownerUid));
      if (req.auth.token?.admin !== true || profile.get("role") !== "admin") {
        throw new HttpsError("permission-denied", "Inactive administrator.");
      }
    }
    const current = await tx.get(ref);
    if (bindPublisher === true) {
      if (!ownerUid) throw new HttpsError("unauthenticated", "Login required.");
      if (current.exists && current.get("ownerUid") !== ownerUid) {
        tx.update(ref, {ownerUid, ownerSince: Date.now()});
      }
      return;
    }
    const nextId = token ? digest(token) : null;
    const next = nextId ? await tx.get(owners.doc(nextId)) : null;
    if (next?.exists && next.get("installation") !== id) {
      throw new HttpsError("failed-precondition", "Token already bound.");
    }
    if (token && !current.exists) {
      const ip = req.rawRequest?.ip || req.rawRequest?.socket?.remoteAddress ||
        (process.env.FUNCTIONS_EMULATOR === "true" ? "emulator" : null);
      if (typeof ip !== "string" || !ip) {
        throw new HttpsError("unavailable", "Cannot verify request origin.");
      }
      const hour = Math.floor(Date.now() / 3600000);
      const limit = db.collection("security_public_enrollment_limits")
          .doc(digest("public-ip:" + ip));
      const before = await tx.get(limit);
      const count = before.get("hour") === hour ? before.get("count") : 0;
      if (count >= 240) {
        throw new HttpsError("resource-exhausted", "Too many installations.");
      }
      tx.set(limit, {hour, count: count + 1});
    }
    const old = current.get("tokenId");
    if (old && old !== nextId) tx.delete(owners.doc(old));
    if (token) {
      tx.set(owners.doc(nextId), {installation: id});
      tx.set(ref, {ownerUid, token, tokenId: nextId, touched: Date.now(),
        ownerSince: current.get("ownerUid") === ownerUid ?
          current.get("ownerSince") ?? Date.now() : Date.now(),
        enrolled: current.get("enrolled") ?? Date.now()});
    } else if (current.exists) {
      tx.delete(ref);
    }
  });
  return {synced: true};
}

const invalidCodes = new Set(["messaging/registration-token-not-registered",
  "messaging/invalid-registration-token"]);
const transientCodes = new Set(["messaging/server-unavailable",
  "messaging/internal-error", "messaging/quota-exceeded"]);

async function deliver(db, ledger, device, kind, itemId, publisher, cutoff,
    reviewedTitle, hiddenPublishedAt) {
  const receipt = ledger.collection("recipients")
      .doc(digest(ledger.id + ":" + device.id));
  const content = db.collection(kind).doc(itemId);
  const claim = await db.runTransaction(async (tx) => {
    const [prior, current, published] = await Promise.all([
      tx.get(receipt), tx.get(device.ref), tx.get(content)]);
    let item = published;
    if (hiddenPublishedAt && !published.exists) {
      item = await tx.get(db.collection("hidden_announcements").doc(itemId));
    }
    if (prior.get("state") === "dispatching") {
      if (prior.get("started") + 120000 > Date.now()) {
        throw new Error("Delivery in progress.");
      }
      tx.update(receipt, {state: "uncertain"});
      return null;
    }
    if (prior.exists && prior.get("state") !== "retry") return null;
    if (current.exists && current.get("touched") < Date.now() - freshnessMs) {
      tx.delete(db.collection(tokenOwners).doc(current.get("tokenId")));
      tx.delete(device.ref);
      return null;
    }
    if (!current.exists || !current.get("token") ||
        current.get("ownerUid") === undefined ||
        !Number.isFinite(current.get("ownerSince")) ||
        !Number.isFinite(current.get("enrolled")) ||
        !Number.isFinite(current.get("touched")) ||
        current.get("ownerUid") === publisher ||
        current.get("enrolled") > cutoff ||
        current.get("ownerSince") > cutoff ||
        !publiclyVisible(kind, item.data()) ||
        (!hiddenPublishedAt && item.get("restoredFromHidden") === true) ||
        (hiddenPublishedAt && (item.get("createdBy") !== publisher ||
        !hiddenPublishedAt.isEqual(item.get("publishedAt"))))) return null;
    const attempts = (prior.get("attempts") || 0) + 1;
    tx.set(receipt, {state: "dispatching", attempts, started: Date.now()});
    const token = current.get("token");
    const currentReview = item.get("pushTitleReviewed") === true ?
      reviewedTitle : null;
    return {token, attempts,
      message: messageFor(kind, item.data(), token, currentReview,
          !!hiddenPublishedAt)};
  });
  if (!claim) return;
  let errorCode;
  try {
    await getMessaging().send(claim.message);
  } catch (error) {
    errorCode = error.code || "unknown";
  }
  if (!errorCode) {
    await receipt.update({state: "sent"});
    return;
  }
  if (invalidCodes.has(errorCode)) {
    await db.runTransaction(async (tx) => {
      const current = await tx.get(device.ref);
      if (current.get("token") === claim.token) {
        tx.delete(db.collection(tokenOwners).doc(current.get("tokenId")));
        tx.delete(device.ref);
      }
      tx.update(receipt, {state: "invalid"});
    });
    return;
  }
  const retry = transientCodes.has(errorCode) && claim.attempts < 3;
  await receipt.update({state: retry ? "retry" : "failed", errorCode});
  if (retry) throw new Error("Temporary publication delivery failure.");
}

async function handleWrite(db, kind, event, hiddenPublishedAt = null) {
  const after = hiddenPublishedAt ? event.data : event.data?.after;
  const next = after?.data();
  const previous = hiddenPublishedAt ? null : event.data?.before.data();
  if ((kind === "announcements" &&
      (previous || next?.sendNotification === false)) ||
      !publiclyVisible(kind, next) || next.restoredFromHidden ||
      publiclyVisible(kind, previous)) return;
  // Rules bind the announcement creator to request.auth.uid. Other content
  // writes are server-only and requireAdmin supplies the verified actor.
  const publisher = kind === "announcements" || !previous ?
    next.createdBy : next.updatedBy;
  if (typeof publisher !== "string" || !publisher) return;
  const itemId = event.params.itemId;
  const ledger = db.collection(DELIVERY_COLLECTION).doc(kind + "_" + itemId);
  const cutoff = after.updateTime.toMillis();
  const news = kind === "announcements" && next.kind !== "recordedLesson";
  const reviewedTitle = next.pushTitleReviewed === true ?
    (news ? next.title : next.title.trim()) : null;
  // A different publication or a completed legacy topic ledger never replays.
  const active = await db.runTransaction(async (tx) => {
    const old = await tx.get(ledger);
    if (hiddenPublishedAt && old.get("state") === "hidden-requested" &&
        hiddenPublishedAt.isEqual(old.get("requestedAt"))) {
      tx.set(ledger, {eventId: event.id, state: "paging", cursor: null});
      return true;
    }
    if (hiddenPublishedAt && !old.exists) return false;
    if (old.exists) {
      return old.get("eventId") === event.id &&
      old.get("state") === "paging";
    }
    // A delayed publication event must not recreate a deleted program ledger.
    if ((kind === "courses" || kind === "activities") &&
        !(await tx.get(db.collection(kind).doc(itemId))).exists) return false;
    tx.create(ledger, {eventId: event.id, state: "paging", cursor: null});
    return true;
  });
  if (!active) return;
  for (;;) {
    const entry = await ledger.get();
    if (entry.get("state") !== "paging") return;
    const cursor = entry.get("cursor");
    let query = db.collection(installations).orderBy(FieldPath.documentId());
    if (cursor) query = query.startAfter(cursor);
    const page = await query.limit(40).get();
    // Concurrent Eventarc retries must not advance a cursor past a receipt
    // that another invocation is still delivering.
    for (let offset = 0; offset < page.docs.length; offset += 8) {
      const results = await Promise.allSettled(page.docs.slice(offset,
          offset + 8).map((device) => deliver(db, ledger, device, kind, itemId,
          publisher, cutoff, reviewedTitle, hiddenPublishedAt)));
      const failure = results.find((r) => r.status === "rejected");
      if (failure) throw failure.reason;
    }
    await db.runTransaction(async (tx) => {
      const latest = await tx.get(ledger);
      if (latest.get("cursor") !== cursor) return;
      if (page.docs.length < 40) tx.update(ledger, {state: "complete"});
      else tx.update(ledger, {cursor: page.docs.at(-1).id});
    });
  }
}

function makePublicNotificationFunctions({db}) {
  const output = {syncPublicInstallation: onCall({region: "us-central1"},
      (req) => syncInstallation(db, req))};
  output.notifyHiddenAnnouncement = onDocumentCreated({
    document: "hidden_announcements/{itemId}", region: "us-central1",
    maxInstances: 5, retry: true,
  }, (event) => {
    const publishedAt = event.data?.get("publishedAt");
    // The original private create and its opt-in receipt share a server time.
    if (typeof publishedAt?.isEqual !== "function") return;
    return handleWrite(db, "announcements", event, publishedAt);
  });
  for (const [kind, config] of Object.entries(kinds)) {
    output[config.functionName] = onDocumentWritten({
      document: `${kind}/{itemId}`,
      region: "us-central1",
      maxInstances: 5, retry: true,
    }, (event) => handleWrite(db, kind, event));
  }
  return output;
}

module.exports = {makePublicNotificationFunctions, publiclyVisible, messageFor};
