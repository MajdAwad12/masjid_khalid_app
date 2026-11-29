"use strict";
/* eslint-disable require-jsdoc */
const crypto = require("node:crypto");
const {HttpsError} = require("firebase-functions/v2/https");
const {onDocumentCreated, onDocumentUpdated} =
    require("firebase-functions/v2/firestore");
const {FieldPath, FieldValue} = require("firebase-admin/firestore");
const {getMessaging} = require("firebase-admin/messaging");

const {changeSeats} = require("./registration_capacity");
const counted = ["pending", "accepted", "rejected"];
const finalStates = ["accepted", "rejected", "withdrawn"];
const pageSize = 50;
const digest = (value) => crypto.createHash("sha256").update(value)
    .digest("hex");

function newDecision() {
  return {notificationState: "ready", notificationAttempts: 0,
    notificationAttemptId: null};
}

function canNotify(doc) {
  return doc.exists && Boolean(doc.get("deviceKeyHash")) &&
    finalStates.includes(doc.get("status")) &&
    (doc.get("status") !== "withdrawn" || doc.get("removed") === true ||
    Boolean(doc.get("inboxKeyHash"))) &&
    (doc.get("decidedBy") !== "automatic" ||
    doc.get("notifyAutomatic") === true);
}

function registrationNotification(doc) {
  const status = doc.get("status");
  if (status === "accepted" || status === "rejected") {
    const program = {
      course_registrations: "دورة",
      activity_registrations: "رحلة أو نشاط",
    }[doc.ref.parent.id];
    if (!program) throw new Error("Unknown registration collection.");
    const decision = status === "accepted" ? "قبول" : "رفض";
    return {title: decision + " طلب التسجيل",
      body: `تم ${decision} طلب تسجيلك في ${program}.`};
  }
  return {title: "تحديث بشأن التسجيل",
    body: "افتح التطبيق للاطلاع على التحديث."};
}

// Reserve a specific decision before contacting FCM. An ambiguous hand-off
// must not be replayed: status remains available through verified lookup.
async function deliverDecision(db, ref) {
  const claim = await db.runTransaction(async (tx) => {
    const doc = await tx.get(ref);
    if (!canNotify(doc)) return null;
    const state = doc.get("notificationState");
    if (state === "sent") return {sent: true};
    if (state === "sending") {
      // Also covers in-flight decisions written by the previous version.
      const since = doc.get("notificationStartedMs") || 0;
      if (Date.now() - since > 120000) {
        tx.update(ref, {notificationState: "uncertain"});
      }
      return null;
    }
    if (state === "reserved" &&
        Date.now() - doc.get("notificationStartedMs") < 120000) return null;
    if (!["reserved", "ready", "failed", "no-token", "not-sent"]
        .includes(state)) {
      return null;
    }
    const token = doc.get("fcmToken");
    if (!token) {
      if (state !== "no-token") tx.update(ref, {notificationState: "no-token"});
      return null;
    }
    const attempts = doc.get("notificationAttempts") || 0;
    if (attempts >= 3) {
      if (state === "reserved") tx.update(ref, {notificationState: "failed"});
      return null;
    }
    const attemptId = crypto.randomUUID();
    tx.update(ref, {notificationAttemptId: attemptId,
      notificationAttempts: attempts + 1, notificationState: "reserved",
      notificationStartedMs: Date.now()});
    return {attemptId, token};
  });
  if (!claim || claim.sent) return Boolean(claim?.sent);
  const notification = await db.runTransaction(async (tx) => {
    const doc = await tx.get(ref);
    if (!doc.exists || doc.get("notificationState") !== "reserved" ||
        doc.get("notificationAttemptId") !== claim.attemptId) return false;
    if (!canNotify(doc) ||
        doc.get("fcmToken") !== claim.token) {
      tx.update(ref, {notificationState: "ready"});
      return false;
    }
    tx.update(ref, {notificationState: "sending"});
    return registrationNotification(doc);
  });
  if (!notification) return false;
  let state = "sent";
  let invalid = false;
  try {
    await getMessaging().send({token: claim.token, notification,
      data: {type: "registration_update"},
      android: {priority: "high"}, apns: {payload: {aps: {sound: "default"}}},
    });
  } catch (error) {
    invalid = ["messaging/registration-token-not-registered",
      "messaging/invalid-registration-token"].includes(error.code);
    if (invalid) state = "no-token";
    else if (["messaging/server-unavailable", "messaging/quota-exceeded"]
        .includes(error.code)) state = "failed";
    else state = "uncertain";
  }
  await db.runTransaction(async (tx) => {
    const doc = await tx.get(ref);
    if (!doc.exists || doc.get("notificationAttemptId") !== claim.attemptId) {
      return;
    }
    const fields = {notificationState: state};
    if (state === "sent") fields.notifiedAt = FieldValue.serverTimestamp();
    if (invalid) {
      fields.invalidTokenHash = digest(claim.token);
      if (doc.get("fcmToken") === claim.token) {
        fields.fcmToken = null;
      } else if (doc.get("fcmToken")) {
        // A newer destination arrived while FCM rejected the old one.
        Object.assign(fields, newDecision());
      }
    }
    tx.update(ref, fields);
  });
  return state === "sent";
}

// The durable decision update also wakes a worker if the callable exited
// before handing the message to FCM. Every retry reads the current row.
async function recover(db, after) {
  if (!after || !canNotify(after) || !after.get("fcmToken") ||
        !["ready", "reserved", "failed"].includes(
            after.get("notificationState"))) return;
  await deliverDecision(db, after.ref);
  const current = await after.ref.get();
  if (!current.exists || !current.get("fcmToken") ||
        !canNotify(current)) return;
  const state = current.get("notificationState");
  if ((["ready", "reserved", "failed"].includes(state) &&
        (current.get("notificationAttempts") || 0) < 3) ||
        state === "sending") {
    // Eventarc backs off. Expired post-dispatch attempts become uncertain.
    throw new Error("Registration delivery pending.");
  }
}

function workerOptions(collection) {
  return {document: collection + "/{registrationId}", region: "me-west1",
    retry: true, maxInstances: 3};
}

function recoverDecisionUpdates(db, collection) {
  return onDocumentUpdated(workerOptions(collection),
      (event) => recover(db, event.data?.after));
}

function recoverDecisionCreates(db, collection) {
  return onDocumentCreated(workerOptions(collection),
      (event) => recover(db, event.data));
}

function inboxKeyHash(key) {
  if (typeof key !== "string" || !/^[a-f0-9]{64}$/.test(key)) {
    throw new HttpsError("invalid-argument", "Invalid inbox credential.");
  }
  return digest("registration-inbox-v1\0" + key);
}

async function inboxPage(db, collection, keyHash, cursor, key) {
  let query = db.collection(collection)
      .where("deviceKeyHash", "==", keyHash)
      .where("inboxKeyHash", "==", inboxKeyHash(key))
      .orderBy(FieldPath.documentId());
  if (cursor != null) {
    if (typeof cursor !== "string" || !/^[a-f0-9]{64}$/.test(cursor)) {
      throw new HttpsError("invalid-argument", "Invalid page cursor.");
    }
    query = query.startAfter(cursor);
  }
  const {docs} = await query.limit(pageSize).get();
  return {docs, nextCursor: docs.length === pageSize ? docs.at(-1).id : null};
}

async function syncPage(db, collection, keyHash, token) {
  const sync = async (doc) => {
    await db.runTransaction(async (tx) => {
      const fresh = await tx.get(doc.ref);
      if (!fresh.exists || fresh.get("deviceKeyHash") !== keyHash ||
          fresh.get("invalidTokenHash") === digest(token)) return;
      if (fresh.get("fcmToken") === token) return;
      const fields = {fcmToken: token};
      if (["failed", "no-token"].includes(fresh.get("notificationState"))) {
        Object.assign(fields, newDecision());
      }
      tx.update(doc.ref, fields);
    });
    if (canNotify(doc) && doc.get("notificationState") !== "sent") {
      await deliverDecision(db, doc.ref);
    }
  };
  const query = db.collection(collection).where("deviceKeyHash", "==", keyHash)
      .orderBy(FieldPath.documentId()).limit(pageSize);
  let cursor = null;
  for (;;) {
    const page = await (cursor ? query.startAfter(cursor) : query).get();
    for (let offset = 0; offset < page.docs.length; offset += 5) {
      await Promise.all(page.docs.slice(offset, offset + 5).map(sync));
    }
    if (page.docs.length < pageSize) break;
    cursor = page.docs.at(-1).id;
  }
  return {synced: true};
}

// "withdrawn" is understood by installed clients and occupies no seat.
async function applyParticipantDecision(tx, program, row, decision, uid,
    expectedStatus) {
  const old = row.get("status");
  const removing = decision === "remove";
  if (row.get("removed") === true) {
    if (removing) return false;
    throw new HttpsError("failed-precondition", "Registration removed.");
  }
  if (expectedStatus !== undefined && old !== expectedStatus) {
    throw new HttpsError("failed-precondition", "Registration changed.");
  }
  if (!counted.includes(old)) {
    throw new HttpsError("failed-precondition", "Invalid state.");
  }
  if (!removing && old === decision) return false;
  const next = removing ? "withdrawn" : decision;
  await changeSeats(tx, program, old, next,
      {device: row.get("deviceKeyHash")});
  tx.update(row.ref, {status: next, removed: removing,
    ...(removing ? {removedFrom: old} : {}), decidedBy: uid, updatedBy: uid,
    decidedAt: FieldValue.serverTimestamp(), ...newDecision()});
  return true;
}

module.exports = {applyParticipantDecision, inboxPage, inboxKeyHash,
  syncPage, newDecision, deliverDecision,
  recoverDecisionUpdates, recoverDecisionCreates};
