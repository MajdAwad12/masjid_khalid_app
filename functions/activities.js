"use strict";
/* eslint-disable require-jsdoc, valid-jsdoc */

// Activities and excursions. Public users have no Firebase Auth account;
// only its own registrations are accessible with the installation secret.
const crypto = require("node:crypto");
const {onCall, HttpsError} = require("firebase-functions/v2/https");
const {onDocumentDeleted} = require("firebase-functions/v2/firestore");
const {getStorage} = require("firebase-admin/storage");
const {cleanupDeletedProgram} = require("./deletion_cleanup");
const {FieldValue, Timestamp} = require("firebase-admin/firestore");
const {applyParticipantDecision, inboxPage, inboxKeyHash, syncPage,
  deliverDecision, recoverDecisionUpdates,
  recoverDecisionCreates, removalWorker} =
    require("./registration_privacy");
const {registrationForName, countsRef, changeSeats, initialRegistration,
  installationAllowance, checkCapacityChange} =
    require("./registration_capacity");
const logger = require("firebase-functions/logger");
const hash = (text) => crypto.createHash("sha256").update(text).digest("hex");
const requireId = (v) => {
  if (typeof v !== "string" || !/^[a-zA-Z0-9]{10,40}$/.test(v)) {
    throw new HttpsError("invalid-argument", "Invalid activity ID.");
  }
  return v;
};
const requireRegId = (v, decision) => {
  const legacy = decision === "remove" && /^[a-zA-Z0-9]{20}$/.test(v);
  if (typeof v !== "string" || (!/^[a-f0-9]{64}$/.test(v) && !legacy)) {
    throw new HttpsError("invalid-argument", "Invalid registration ID.");
  }
  return v;
};
const textField = (value, name, max, min = 0) => {
  if (value == null && min === 0) return "";
  if (typeof value !== "string" || value.trim().length < min ||
      value.trim().length > max) {
    throw new HttpsError("invalid-argument", `Invalid ${name}.`);
  }
  return value.trim();
};
const dateField = (value) => {
  if (value == null) return null;
  if (!Number.isSafeInteger(value) || value < Date.UTC(2020, 0, 1) ||
      value > Date.UTC(2100, 0, 1)) {
    throw new HttpsError("invalid-argument", "Invalid date.");
  }
  return Timestamp.fromMillis(value);
};
const deviceHash = (key) => {
  if (typeof key !== "string" || !/^[a-f0-9]{64}$/.test(key)) {
    throw new HttpsError("invalid-argument", "Invalid installation key.");
  }
  return hash(`activity-installation\0${key}`);
};
const tokenField = (v) => {
  if (v == null || v === "") return null;
  if (typeof v !== "string" || v.length < 20 || v.length > 4096) {
    throw new HttpsError("invalid-argument", "Invalid FCM token.");
  }
  return v;
};
const normalizedPhone = (v) => {
  if (typeof v !== "string" || !/^[+\d\s()-]{8,32}$/.test(v)) {
    throw new HttpsError("invalid-argument", "Invalid phone.");
  }
  let p = v.replace(/\D/g, "");
  if (p.startsWith("00972")) p = p.slice(2);
  if (p.startsWith("9720")) p = `972${p.slice(4)}`;
  if (p.startsWith("0") && p.length === 10) p = `972${p.slice(1)}`;
  if (p.length < 8 || p.length > 15) {
    throw new HttpsError("invalid-argument", "Invalid phone.");
  }
  return p;
};
const parseActivity = (d, id) => {
  const title = textField(d.title, "title", 100, 1);
  if (!["activity", "trip"].includes(d.kind)) {
    throw new HttpsError("invalid-argument", "Invalid activity kind.");
  }
  const capacity = d.capacity == null || d.capacity === "" ? null : d.capacity;
  if (capacity !== null && (!Number.isInteger(capacity) ||
      capacity < 1 || capacity > 2000)) {
    throw new HttpsError("invalid-argument", "Invalid capacity.");
  }
  if (!["automatic", "approval"].includes(d.registrationMode) ||
      typeof d.isOpen !== "boolean" || typeof d.isVisible !== "boolean") {
    throw new HttpsError("invalid-argument", "Invalid settings.");
  }
  const departureAt = dateField(d.departureAtMs);
  const returnAt = dateField(d.returnAtMs);
  if (departureAt && returnAt && returnAt.toMillis() < departureAt.toMillis()) {
    throw new HttpsError("invalid-argument", "Return is before departure.");
  }
  const imagePath = textField(d.imagePath, "imagePath", 240);
  if (imagePath !== "" && !new RegExp(
      `^activities/${id}/images/[a-zA-Z0-9_-]{8,90}\\.(jpg|png|webp)$`)
      .test(imagePath)) {
    throw new HttpsError("invalid-argument", "Invalid image path.");
  }
  return {
    title, kind: d.kind,
    pushTitleReviewed: d.reviewedPushTitle === title,
    description: textField(d.description, "description", 6000),
    organizer: textField(d.organizer, "organizer", 100),
    location: textField(d.location, "location", 160),
    departureAt, returnAt,
    capacity, imagePath,
    registrationMode: d.registrationMode,
    isOpen: d.isOpen,
    isVisible: d.isVisible,
  };
};

async function rateLimit(db, req, credentialHash) {
  const ip = req.rawRequest?.ip;
  if (typeof ip !== "string" || ip.length < 2) {
    throw new HttpsError("unavailable", "Cannot verify request source.");
  }
  const hour = Math.floor(Date.now() / 3600000);
  const rules = [
    {id: hash(`act-ip\0${ip}\0${hour}`), max: 60},
    {id: hash(`act-device\0${credentialHash}\0${hour}`),
      max: installationAllowance.activity},
  ];
  const refs = rules.map((rule) => db.collection(
      "security_activity_limits").doc(rule.id));
  await db.runTransaction(async (tx) => {
    const docs = await Promise.all(refs.map((ref) => tx.get(ref)));
    for (let i = 0; i < rules.length; i++) {
      if ((Number(docs[i].get("count")) || 0) >= rules[i].max) {
        throw new HttpsError("resource-exhausted", "Too many attempts.");
      }
    }
    refs.forEach((ref, i) => tx.set(ref, {
      count: (Number(docs[i].get("count")) || 0) + 1,
      expiresAt: Timestamp.fromMillis((hour + 2) * 3600000),
    }));
  });
}

function makeActivityFunctions({db, requireAdmin}) {
  const activities = db.collection("activities");
  const retired = db.collection("security_deleted_activities");
  const registrations = db.collection("activity_registrations");
  return {
    notifyActivityParticipantRemoval: removalWorker(db, "activity"),
    notifyAutomaticActivityDecision: recoverDecisionCreates(db,
        "activity_registrations"),
    recoverActivityDecisionDelivery: recoverDecisionUpdates(db,
        "activity_registrations"),
    saveActivity: onCall({region: "us-central1", maxInstances: 10},
        async (req) => {
          const uid = await requireAdmin(req);
          const id = requireId(req.data?.activityId);
          const item = parseActivity(req.data || {}, id);
          const ref = activities.doc(id);
          await db.runTransaction(async (tx) => {
            const existing = await tx.get(ref);
            if (!existing.exists && (await tx.get(retired.doc(id))).exists) {
              throw new HttpsError("not-found", "Activity not found.");
            }
            if (existing.exists) {
              await checkCapacityChange(tx, existing, item.capacity);
              tx.update(ref, {...item, updatedBy: uid,
                updatedAt: FieldValue.serverTimestamp()});
            } else {
              tx.create(ref, {...item, registrationNameVersion: 1,
                isFull: false,
                createdBy: uid,
                createdAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp()});
            }
          });
          return {activityId: id};
        }),
    // Deleting the parent document makes enrollment impossible immediately.
    // The deletion trigger below cleans up the separately stored registrations
    // and the image after the card disappears from users' screens.
    deleteActivity: onCall({region: "us-central1", maxInstances: 10},
        async (req) => {
          await requireAdmin(req);
          const id = requireId(req.data?.activityId);
          const ref = activities.doc(id);
          await db.runTransaction(async (tx) => {
            const activity = await tx.get(ref);
            if (!activity.exists) {
              throw new HttpsError("not-found", "Activity not found.");
            }
            // A stale editor must never recreate an ID while cleanup retries.
            tx.set(retired.doc(id), {deleted: true});
            tx.delete(countsRef(db, "activity", ref.id));
            tx.delete(ref);
          });
          return {deleted: true};
        }),

    // Idempotent and retryable even if registration cleanup or Storage fails.
    cleanupDeletedActivityAssets: onDocumentDeleted({
      document: "activities/{activityId}",
      region: "me-west1",
      retry: true,
      maxInstances: 3,
    }, async (event) => {
      const id = requireId(event.params.activityId);
      // Also fence older deletion events that predate the callable's marker.
      // Do not remove a live activity if an old event arrives out of order.
      const canClean = await db.runTransaction(async (tx) => {
        if ((await tx.get(activities.doc(id))).exists) return false;
        tx.set(retired.doc(id), {deleted: true});
        return true;
      });
      if (!canClean) return;
      const removed = await cleanupDeletedProgram(db, getStorage().bucket(),
          "activity", id);
      logger.info("Deleted activity assets", {activityId: id, removed});
    }),

    registerForActivity: onCall({region: "us-central1", maxInstances: 10},
        async (req) => {
          const d = req.data || {};
          const id = requireId(d.activityId);
          const fullName = textField(d.fullName, "fullName", 80, 3);
          const phone = normalizedPhone(d.phone);
          const hashKey = deviceHash(d.deviceKey);
          const inboxHash = inboxKeyHash(d.inboxKey);
          const fcmToken = tokenField(d.fcmToken);
          await rateLimit(db, req, hashKey);
          const actRef = activities.doc(id);
          return db.runTransaction(async (tx) => {
            const act = await tx.get(actRef);
            if (!act.exists || act.get("isVisible") !== true ||
                act.get("isOpen") !== true ||
                (act.get("departureAt") instanceof Timestamp &&
                  act.get("departureAt").toMillis() <= Date.now())) {
              throw new HttpsError(
                  "failed-precondition", "Registration closed.");
            }
            const {ref, exists} = await registrationForName(
                tx, act, registrations, "activityId", fullName);
            if (exists) return {status: "submitted"};
            const status = act.get("registrationMode") === "automatic" ?
              "accepted" : "pending";
            if (!await changeSeats(tx, act, null, status,
                {device: hashKey, publicSubmission: true})) {
              return {status: "submitted"};
            }
            tx.create(ref, {activityId: id,
              activityTitle: act.get("title") || "", fullName, phone,
              deviceKeyHash: hashKey, fcmToken,
              inboxKeyHash: inboxHash,
              ...initialRegistration(status), source: "public",
              createdAt: FieldValue.serverTimestamp(),
            });
            return {status: "submitted"};
          });
        }),
    adminAddActivityParticipant: onCall({region: "us-central1",
      maxInstances: 10}, async (req) => {
      const uid = await requireAdmin(req);
      const id = requireId(req.data?.activityId);
      const name = textField(req.data?.fullName, "fullName", 80, 1);
      const phone = req.data?.phone ? normalizedPhone(req.data.phone) : null;
      const actRef = activities.doc(id);
      await db.runTransaction(async (tx) => {
        const act = await tx.get(actRef);
        if (!act.exists) throw new HttpsError("not-found", "Activity missing.");
        const {ref: regRef, exists} = await registrationForName(
            tx, act, registrations, "activityId", name);
        if (exists) throw new HttpsError("already-exists", "Already enrolled.");
        await changeSeats(tx, act, null, "accepted");
        tx.create(regRef, {activityId: id,
          activityTitle: act.get("title") || "", fullName: name,
          phone, status: "accepted", source: "admin",
          deviceKeyHash: null, fcmToken: null,
          notificationState: "no-token", decidedBy: uid,
          decidedAt: FieldValue.serverTimestamp(),
          createdAt: FieldValue.serverTimestamp()});
      });
      return {notified: false};
    }),

    decideActivityRegistration: onCall({region: "us-central1",
      maxInstances: 10}, async (req) => {
      const uid = await requireAdmin(req);
      const id = requireId(req.data?.activityId);
      const status = req.data?.decision;
      const regId = requireRegId(req.data?.registrationId, status);
      if (!["accepted", "rejected", "remove"].includes(status)) {
        throw new HttpsError("invalid-argument", "Invalid decision.");
      }
      const actRef = activities.doc(id);
      const regRef = registrations.doc(regId);
      const result = await db.runTransaction(async (tx) => {
        const [act, reg] = await Promise.all([tx.get(actRef), tx.get(regRef)]);
        if (act.exists && !reg.exists && status === "remove") {
          return {changed: false};
        }
        if (!act.exists || !reg.exists || reg.get("activityId") !== id) {
          throw new HttpsError("not-found", "Registration not found.");
        }
        const changed = await applyParticipantDecision(tx, act, reg,
            status, uid, req.data?.expectedStatus);
        return {changed};
      });
      const notified = result.changed && status !== "remove" &&
        await deliverDecision(db, regRef);
      return {changed: result.changed, notified};
    }),
    myActivityRegistrations: onCall({region: "us-central1", maxInstances: 10},
        async (req) => {
          const keyHash = deviceHash(req.data?.deviceKey);
          const snapshot = await inboxPage(db, "activity_registrations",
              keyHash, req.data?.cursor, req.data?.inboxKey);
          const ids = [...new Set(snapshot.docs.map((x) => x.get("activityId"))
              .filter((id) => typeof id === "string"))];
          const titles = new Map();
          await Promise.all(ids.map(async (id) => {
            const doc = await activities.doc(id).get();
            if (doc.exists) titles.set(id, doc.get("title") || "");
          }));
          return {
            // Earlier secure clients need this flag to display these rows.
            needsLegacyVerification: false,
            nextCursor: snapshot.nextCursor,
            registrations: snapshot.docs.filter((doc) =>
              titles.has(doc.get("activityId"))).map((doc) => ({
              installationAccess: true,
              activityId: doc.get("activityId"),
              activityTitle: titles.get(doc.get("activityId")) ||
              doc.get("activityTitle") || "",
              fullName: doc.get("fullName") || "",
              status: doc.get("status"), removed: doc.get("removed") === true,
            }))};
        }),
    syncActivityDeviceToken: onCall({region: "us-central1", maxInstances: 10,
      timeoutSeconds: 300},
    async (req) => {
      const keyHash = deviceHash(req.data?.deviceKey);
      const token = tokenField(req.data?.fcmToken);
      if (!token) {
        throw new HttpsError("invalid-argument", "Token missing.");
      }
      return syncPage(db, "activity_registrations", keyHash, token);
    }),
  };
}
module.exports = {makeActivityFunctions};

