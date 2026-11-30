"use strict";

/* eslint-disable require-jsdoc, valid-jsdoc */

// Course registration is available without Firebase Authentication.
// Only server code can write courses and registrations; admins are checked
// against BOTH Firebase custom claims and the admin profile in index.js.
const crypto = require("node:crypto");
const {onCall, HttpsError} = require("firebase-functions/v2/https");
const {onDocumentDeleted} = require("firebase-functions/v2/firestore");
const {getStorage} = require("firebase-admin/storage");
const {planHide, retireImages, canCancelHide, markDetached} =
    require("./course_image_visibility");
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

const hash = (value) => crypto.createHash("sha256")
    .update(value).digest("hex");
const keyPattern = /^[a-f0-9]{64}$/;
const tokenPattern = /^.{20,4096}$/s;

/** Validate a required user-entered text field. */
function limitedText(value, field, max, min = 1) {
  if (typeof value !== "string") {
    throw new HttpsError("invalid-argument", `${field} is required.`);
  }
  const text = value.trim();
  if (text.length < min || text.length > max) {
    throw new HttpsError("invalid-argument", `Invalid ${field}.`);
  }
  return text;
}

/** Validate and hash the installation credential. */
function validDeviceKey(value) {
  if (typeof value !== "string" || !keyPattern.test(value)) {
    throw new HttpsError("invalid-argument",
        "Invalid device registration key.");
  }
  return hash(`course-device\0${value}`);
}

/** Validate the optional FCM registration token. */
function validToken(value) {
  if (value === null || value === undefined || value === "") return null;
  if (typeof value !== "string" || !tokenPattern.test(value)) {
    throw new HttpsError("invalid-argument", "Invalid notification token.");
  }
  return value;
}

/** Normalize a submitted contact phone number. */
function normalizePhone(value) {
  if (typeof value !== "string" || value.length > 32 ||
      !/^[+\d\s()-]+$/.test(value)) {
    throw new HttpsError("invalid-argument", "Invalid phone number.");
  }
  let digits = value.replace(/\D/g, "");
  // Standardize common Israeli local/international spellings.
  if (digits.startsWith("00972")) digits = digits.substring(2);
  if (digits.startsWith("9720")) digits = `972${digits.substring(4)}`;
  if (digits.startsWith("0") && digits.length === 10) {
    digits = `972${digits.substring(1)}`;
  }
  if (digits.length < 8 || digits.length > 15) {
    throw new HttpsError("invalid-argument", "Invalid phone number.");
  }
  return digits;
}

/** Validate a server-generated course document ID. */
function requireCourseId(value) {
  if (typeof value !== "string" || !/^[a-zA-Z0-9]{10,40}$/.test(value)) {
    throw new HttpsError("invalid-argument", "Invalid course ID.");
  }
  return value;
}

/** Older registrations can have a Firestore auto-ID. */
function requireRegistrationId(value, decision) {
  const legacy = decision === "remove" && /^[a-zA-Z0-9]{20}$/.test(value);
  if (typeof value !== "string" || (!/^[a-f0-9]{64}$/.test(value) && !legacy)) {
    throw new HttpsError("invalid-argument", "Invalid registration ID.");
  }
  return value;
}

// The rate limiter does not store raw IP addresses, phone numbers, or tokens.
// A shared mosque Wi-Fi may have many users, hence the fairly generous limit.
/** Limit public enrollment submissions per hour. */
async function rateLimitPublicRegistration(db, request, deviceKeyHash) {
  const ip = request.rawRequest?.ip;
  if (typeof ip !== "string" || ip.length < 2) {
    throw new HttpsError("unavailable", "Unable to verify request origin.");
  }
  const now = Date.now();
  const hourlyWindow = Math.floor(now / 3600000);
  const limits = [
    {id: hash(`course-ip\0${ip}\0${hourlyWindow}`), max: 60},
    {id: hash(`course-device-limit\0${deviceKeyHash}\0${hourlyWindow}`),
      max: installationAllowance.course},
  ];
  const refs = limits.map((item) => db.collection(
      "security_course_registration_limits").doc(item.id));
  await db.runTransaction(async (tx) => {
    const snapshots = await Promise.all(refs.map((ref) => tx.get(ref)));
    for (let i = 0; i < refs.length; i++) {
      const count = Number(snapshots[i].get("count")) || 0;
      if (count >= limits[i].max) {
        throw new HttpsError("resource-exhausted", "Too many registrations.");
      }
    }
    for (let i = 0; i < refs.length; i++) {
      tx.set(refs[i], {
        count: (Number(snapshots[i].get("count")) || 0) + 1,
        expiresAt: Timestamp.fromMillis((hourlyWindow + 2) * 3600000),
      });
    }
  });
}

/** An empty field is genuinely optional, but nonempty values are limited. */
function optionalText(value, field, max) {
  if (value == null || value === "") return "";
  if (typeof value !== "string") {
    throw new HttpsError("invalid-argument", `Invalid ${field}.`);
  }
  const text = value.trim();
  if (text.length > max) {
    throw new HttpsError("invalid-argument", `Invalid ${field}.`);
  }
  return text;
}

/** Validate a course edited by an administrator. */
function parseCourse(data) {
  const title = limitedText(data.title, "title", 90, 1);
  const description = optionalText(data.description, "description", 1200);
  const teacher = optionalText(data.teacher, "teacher", 80);
  const location = optionalText(data.location, "location", 120);
  const capacity = data.capacity == null || data.capacity === "" ? null :
    data.capacity;
  if (capacity !== null && (!Number.isInteger(capacity) ||
      capacity < 1 || capacity > 1000)) {
    throw new HttpsError("invalid-argument", "Invalid capacity.");
  }
  const ms = data.startAtMs == null || data.startAtMs === "" ? null :
    data.startAtMs;
  if (ms !== null && (!Number.isSafeInteger(ms) ||
      ms < Date.UTC(2020, 0, 1) || ms > Date.UTC(2100, 0, 1))) {
    throw new HttpsError("invalid-argument", "Invalid start date.");
  }
  if (!["automatic", "approval"].includes(data.registrationMode)) {
    throw new HttpsError("invalid-argument", "Invalid registration mode.");
  }
  if (typeof data.isOpen !== "boolean") {
    throw new HttpsError("invalid-argument", "Invalid course status.");
  }
  // Older installed clients may omit visibility: preserve it on edits.
  if (data.isVisible !== undefined &&
      typeof data.isVisible !== "boolean") {
    throw new HttpsError("invalid-argument", "Invalid visibility.");
  }
  return {
    title, description, teacher, location,
    pushTitleReviewed: data.reviewedPushTitle === title,
    capacity,
    startAt: ms === null ? null : Timestamp.fromMillis(ms),
    registrationMode: data.registrationMode,
    isOpen: data.isOpen,
    ...(data.isVisible === undefined ? {} : {isVisible: data.isVisible}),
  };
}

async function requireImage(path) {
  if (!(await getStorage().bucket().file(path).exists())[0]) {
    throw new HttpsError("failed-precondition", "Image not found.");
  }
}

/** Bind all course Cloud Functions to the existing admin checker and DB. */
function makeCourseFunctions({db, requireAdmin}) {
  return {
    // Idempotent one-time upgrade: existing courses remain public by default.
    // Administrator-only, invoked when the admin first opens the courses tab.
    notifyCourseParticipantRemoval: removalWorker(db, "course"),
    notifyAutomaticCourseDecision: recoverDecisionCreates(db,
        "course_registrations"),
    recoverCourseDecisionDelivery: recoverDecisionUpdates(db,
        "course_registrations"),
    initializeCourseVisibility: onCall({region: "us-central1",
      maxInstances: 2, timeoutSeconds: 120}, async (request) => {
      await requireAdmin(request);
      const migrationRef = db.collection("security_course_migrations")
          .doc("visibility_v1");
      const state = await migrationRef.get();
      if (state.get("completed") === true) {
        return {updated: 0, alreadyComplete: true};
      }
      let after = null;
      let updated = 0;
      let hasMore = true;
      while (hasMore) {
        let query = db.collection("courses").orderBy("__name__").limit(150);
        if (after !== null) query = query.startAfter(after);
        const page = await query.get();
        if (page.empty) break;
        // Re-read inside a transaction so an admin's simultaneous visibility
        // change cannot be overwritten by the legacy migration.
        const changed = await db.runTransaction(async (tx) => {
          const snapshots = await Promise.all(page.docs.map(
              (doc) => tx.get(doc.ref)));
          let count = 0;
          for (const doc of snapshots) {
            if (doc.exists && typeof doc.get("isVisible") !== "boolean") {
              tx.update(doc.ref, {isVisible: true});
              count++;
            }
          }
          return count;
        });
        updated += changed;
        after = page.docs[page.docs.length - 1];
        hasMore = page.size === 150;
      }
      await migrationRef.set({completed: true,
        completedAt: FieldValue.serverTimestamp(), updated});
      return {updated, alreadyComplete: false};
    }),

    // Course writes are all validated and authorized server-side.
    saveCourse: onCall({region: "us-central1", maxInstances: 10},
        async (request) => {
          const adminUid = await requireAdmin(request);
          const data = request.data || {};
          const validated = parseCourse(data);
          const courseId = data.courseId == null ? null :
            requireCourseId(data.courseId);
          const {imagePath, expectedImagePath} = data;
          const createWithImage = data.createWithImage === true;
          if (imagePath !== undefined) {
            const owned = new RegExp(
                `^courses/${courseId}/images/[a-f0-9]{32}\\.(jpg|png|webp)$`);
            if (!courseId || typeof imagePath !== "string" ||
                typeof expectedImagePath !== "string" ||
                (imagePath !== "" && !owned.test(imagePath))) {
              throw new HttpsError("invalid-argument", "Invalid course image.");
            }
            validated.imagePath = imagePath;
          }
          if (createWithImage && (!imagePath || expectedImagePath !== "")) {
            throw new HttpsError("invalid-argument", "Missing course image.");
          }
          const ref = courseId ? db.collection("courses").doc(courseId) :
            db.collection("courses").doc();
          const fence = db.collection("security_deleted_courses").doc(ref.id);
          const receipt = hash(JSON.stringify([adminUid, expectedImagePath,
            validated]));
          const save = async (tx, reservation) => {
            const snap = await tx.get(ref);
            // Only the original editor may replay an acknowledged creation.
            if (createWithImage && snap.exists && (snap.get("createdBy") !==
                adminUid || snap.get("imagePath") !== imagePath)) {
              throw new HttpsError("already-exists", "Course ID already used.");
            }
            if (courseId && !snap.exists && (!createWithImage ||
                (await tx.get(fence)).exists)) {
              throw new HttpsError("not-found", "Course not found.");
            }
            if (snap.exists) {
              const currentImage = snap.get("imagePath") || "";
              const completed = snap.get("isVisible") === false &&
                snap.get("imageHideReceipt") === receipt;
              const pending = typeof snap.get("imageHidePending") === "string";
              if (completed && imagePath !== undefined) return;
              if (reservation && !pending) {
                if (completed && currentImage === reservation.target) return;
                throw new HttpsError("aborted", "Course hide was superseded.");
              }
              const fields = {...validated};
              if (imagePath !== undefined && currentImage !== imagePath &&
                  currentImage !== expectedImagePath) {
                throw new HttpsError("aborted", "Course image changed.");
              }
              if (pending) {
                const job = (await tx.get(fence)).data();
                if (!job?.nonce) {
                  throw new HttpsError("internal", "Missing image checkpoint.");
                }
                if (reservation && job.nonce !== reservation.nonce) {
                  throw new HttpsError("aborted", "Course hide superseded.");
                }
                const conflicts = validated.isVisible !== false ||
                  (imagePath ?? currentImage) !== job.selected;
                if (conflicts && await canCancelHide(getStorage().bucket(),
                    job)) {
                  tx.delete(fence);
                  tx.update(ref, {imageHidePending: FieldValue.delete()});
                  return {cancelled: true};
                }
                // Once retirement starts, a competing edit can finish the
                // original save, but must reload before applying its changes.
                const edits = conflicts ? job.edits : validated;
                const finishReceipt = conflicts ? job.receipt : receipt;
                let rejected;
                try {
                  await checkCapacityChange(tx, snap, edits.capacity);
                } catch (error) {
                  if (error.code !== "failed-precondition") throw error;
                  if (await canCancelHide(getStorage().bucket(), job)) {
                    tx.delete(fence);
                    tx.update(ref, {imageHidePending: FieldValue.delete()});
                    return {error};
                  }
                  // Seats changed after an interrupted Storage operation.
                  // Finish privacy retirement and preserve all form fields.
                  rejected = error;
                }
                await retireImages(getStorage().bucket(), ref.id, job);
                tx.update(ref, {...(rejected ? {} : edits), isVisible: false,
                  imagePath: job.target, imageHidePending: FieldValue.delete(),
                  imageHideReceipt: rejected ? FieldValue.delete() :
                    finishReceipt,
                  updatedBy: conflicts ? job.adminUid : adminUid,
                  updatedAt: FieldValue.serverTimestamp()});
                tx.delete(fence);
                if (rejected) return {error: rejected};
                if (conflicts) {
                  return {error: new HttpsError("aborted",
                      "The earlier hide completed. Reload the course.")};
                }
                return;
              } else if (snap.get("isVisible") !== false &&
                  validated.isVisible === false) {
                const job = await planHide(getStorage().bucket(), ref.id,
                    currentImage, imagePath ?? currentImage);
                if (job.sources.length) {
                  tx.create(fence, {...job, edits: validated, adminUid,
                    receipt});
                  tx.update(ref, {imageHidePending: job.selected});
                  return job;
                }
                await checkCapacityChange(tx, snap, validated.capacity);
              } else {
                if (imagePath) await requireImage(imagePath);
                await checkCapacityChange(tx, snap, validated.capacity);
                if (snap.get("isVisible") !== false && currentImage &&
                    imagePath !== undefined && imagePath !== currentImage) {
                  await markDetached(getStorage().bucket(), ref.id,
                      currentImage);
                }
                if (snap.get("imageHideReceipt") &&
                    (validated.isVisible === true || imagePath !== undefined)) {
                  fields.imageHideReceipt = FieldValue.delete();
                }
              }
              tx.update(ref, {...fields, updatedBy: adminUid,
                updatedAt: FieldValue.serverTimestamp()});
            } else {
              if (imagePath) await requireImage(imagePath);
              tx.create(ref, {...validated, registrationNameVersion: 1,
                isFull: false,
                isVisible: validated.isVisible ?? true,
                createdAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
                createdBy: adminUid, updatedBy: adminUid});
            }
          };
          let next = await db.runTransaction((tx) => save(tx));
          if (next?.cancelled) next = await db.runTransaction((tx) => save(tx));
          if (next?.cancelled) {
            throw new HttpsError("aborted", "Concurrent course image edits.");
          }
          if (next && !next.error) {
            next = await db.runTransaction((tx) => save(tx, next));
          }
          if (next?.error) throw next.error;
          return {courseId: ref.id,
            ...(imagePath === undefined ? {} : {imagePath})};
        }),

    // Only admins may permanently remove a course. A transaction ensures
    // concurrent enrollment requests cannot create new registrations after
    // deletion. A retryable Firestore trigger removes existing registrations.
    deleteCourse: onCall({region: "us-central1", maxInstances: 10},
        async (request) => {
          await requireAdmin(request);
          const courseId = requireCourseId(request.data?.courseId);
          const ref = db.collection("courses").doc(courseId);
          await db.runTransaction(async (tx) => {
            const course = await tx.get(ref);
            if (!course.exists) {
              throw new HttpsError("not-found", "Course not found.");
            }
            // Fence preallocated upload IDs while asynchronous cleanup runs.
            tx.set(db.collection("security_deleted_courses").doc(courseId),
                {deleted: true});
            tx.delete(countsRef(db, "course", ref.id));
            tx.delete(ref);
          });
          return {deleted: true};
        }),

    // Retried automatically if Firestore cleanup fails midway. No client is
    // allowed to delete registration documents directly.
    cleanupDeletedCourseRegistrations: onDocumentDeleted({
      document: "courses/{courseId}",
      region: "me-west1",
      retry: true,
      maxInstances: 3,
    }, async (event) => {
      const courseId = requireCourseId(event.params.courseId);
      const removed = await cleanupDeletedProgram(db, getStorage().bucket(),
          "course", courseId);
      logger.info("Deleted course registrations", {courseId, removed});
    }),

    registerForCourse: onCall({region: "us-central1", maxInstances: 10},
        async (request) => {
          const data = request.data || {};
          const courseId = requireCourseId(data.courseId);
          const fullName = limitedText(data.fullName, "fullName", 80, 3);
          const phone = normalizePhone(data.phone);
          const deviceKeyHash = validDeviceKey(data.deviceKey);
          const inboxHash = inboxKeyHash(data.inboxKey);
          const fcmToken = validToken(data.fcmToken);
          await rateLimitPublicRegistration(db, request, deviceKeyHash);
          const courseRef = db.collection("courses").doc(courseId);
          const roster = db.collection("course_registrations");
          const result = await db.runTransaction(async (tx) => {
            const course = await tx.get(courseRef);
            if (!course.exists || course.get("isOpen") !== true ||
                course.get("isVisible") !== true) {
              throw new HttpsError("failed-precondition",
                  "Course is unavailable for registration.");
            }
            const startAt = course.get("startAt");
            if (startAt instanceof Timestamp &&
                startAt.toMillis() <= Date.now()) {
              throw new HttpsError("failed-precondition",
                  "Course registration has closed.");
            }
            const {ref: registrationRef, exists} = await registrationForName(
                tx, course, roster, "courseId", fullName);
            if (exists) return {status: "submitted"};
            const status = course.get("registrationMode") === "automatic" ?
              "accepted" : "pending";
            if (!await changeSeats(tx, course, null, status,
                {device: deviceKeyHash, publicSubmission: true})) {
              return {status: "submitted"};
            }
            tx.create(registrationRef, {
              courseId, courseTitle: course.get("title") || "",
              fullName, phone, deviceKeyHash, fcmToken,
              inboxKeyHash: inboxHash,
              ...initialRegistration(status), removed: false,
              createdAt: FieldValue.serverTimestamp(),
            });
            return {status: "submitted"};
          });
          return result;
        }),

    adminAddCourseParticipant: onCall({region: "us-central1",
      maxInstances: 10}, async (request) => {
      const adminUid = await requireAdmin(request);
      const data = request.data || {};
      const courseId = requireCourseId(data.courseId);
      const fullName = limitedText(data.fullName, "fullName", 80, 1);
      const phone = data.phone == null || data.phone === "" ||
          (typeof data.phone === "string" && data.phone.trim() === "") ?
        null : normalizePhone(data.phone);
      const roster = db.collection("course_registrations");
      const courseRef = db.collection("courses").doc(courseId);
      const registrationId = await db.runTransaction(async (tx) => {
        const course = await tx.get(courseRef);
        if (!course.exists) {
          throw new HttpsError("not-found", "Course not found.");
        }
        const {ref: regRef, exists} = await registrationForName(
            tx, course, roster, "courseId", fullName);
        if (exists) throw new HttpsError("already-exists", "Already enrolled.");
        await changeSeats(tx, course, null, "accepted");
        tx.create(regRef, {
          courseId, courseTitle: course.get("title") || "",
          fullName, phone,
          deviceKeyHash: null, fcmToken: null,
          source: "admin", status: "accepted", removed: false,
          notificationState: "no-token",
          createdAt: FieldValue.serverTimestamp(),
          decidedAt: FieldValue.serverTimestamp(),
          decidedBy: adminUid,
        });
        return regRef.id;
      });
      return {registrationId, notified: false};
    }),

    // The installation key authorizes updating the notification destination.
    syncCourseDeviceToken: onCall({region: "us-central1", maxInstances: 10,
      timeoutSeconds: 300},
    async (request) => {
      const deviceKeyHash = validDeviceKey(request.data?.deviceKey);
      const fcmToken = validToken(request.data?.fcmToken);
      if (!fcmToken) {
        throw new HttpsError("invalid-argument", "Token required.");
      }
      return syncPage(db, "course_registrations", deviceKeyHash,
          fcmToken);
    }),

    // Only the installation with both keys can read its names and statuses.
    // Phone numbers and FCM credentials are NEVER returned publicly.
    myCourseRegistrations: onCall({region: "us-central1", maxInstances: 10},
        async (request) => {
          const deviceKeyHash = validDeviceKey(request.data?.deviceKey);
          const snapshots = await inboxPage(db, "course_registrations",
              deviceKeyHash, request.data?.cursor, request.data?.inboxKey);
          const courseIds = [...new Set(snapshots.docs
              .map((item) => item.get("courseId"))
              .filter((id) => typeof id === "string" &&
                  /^[a-zA-Z0-9]{10,40}$/.test(id)))];
          const currentTitles = new Map();
          await Promise.all(courseIds.map(async (courseId) => {
            const course = await db.collection("courses").doc(courseId).get();
            if (course.exists) {
              currentTitles.set(courseId, course.get("title") || "");
            }
          }));
          return {
            // Earlier secure clients need this flag to display these rows.
            needsLegacyVerification: false,
            nextCursor: snapshots.nextCursor,
            registrations: snapshots.docs.filter((item) =>
              currentTitles.has(item.get("courseId"))).map((item) => ({
              installationAccess: true,
              courseId: item.get("courseId"),
              courseTitle: currentTitles.get(item.get("courseId")) ||
              item.get("courseTitle") || "",
              fullName: item.get("fullName") || "",
              status: item.get("status"), removed: item.get("removed") === true,
              registrationId: item.id,
            }))};
        }),

    // Admin can correct a prior decision, including accepted -> rejected.
    // All transitions update counters and notify the registering device.
    decideCourseRegistration: onCall({region: "us-central1",
      maxInstances: 10}, async (request) => {
      const adminUid = await requireAdmin(request);
      const data = request.data || {};
      const courseId = requireCourseId(data.courseId);
      const registrationId = requireRegistrationId(data.registrationId,
          data.decision);
      if (!["accepted", "rejected", "remove"].includes(data.decision)) {
        throw new HttpsError("invalid-argument", "Invalid decision.");
      }
      const regRef = db.collection("course_registrations")
          .doc(registrationId);
      const courseRef = db.collection("courses").doc(courseId);
      const decision = await db.runTransaction(async (tx) => {
        const [registration, course] = await Promise.all([
          tx.get(regRef), tx.get(courseRef),
        ]);
        if (course.exists && !registration.exists &&
            data.decision === "remove") {
          return {changed: false};
        }
        if (!registration.exists || registration.get("courseId") !==
            courseId || !course.exists) {
          throw new HttpsError("not-found", "Registration not found.");
        }
        const changed = await applyParticipantDecision(tx, course, registration,
            data.decision, adminUid, data.expectedStatus);
        return {changed};
      });
      const notified = decision.changed && data.decision !== "remove" &&
        await deliverDecision(db, regRef);
      return {notified, changed: decision.changed};
    }),

    // One-time/administrative reconciliation also repairs older courses
    // created before rejectedCount existed. It reads from the shared database.
    reconcileCourseCounts: onCall({region: "us-central1",
      maxInstances: 3}, async (request) => {
      await requireAdmin(request);
      const courseId = requireCourseId(request.data?.courseId);
      const courseRef = db.collection("courses").doc(courseId);
      return db.runTransaction(async (tx) => {
        const course = await tx.get(courseRef);
        if (!course.exists) {
          throw new HttpsError("not-found", "Course not found.");
        }
        const totals = await changeSeats(tx, course, null, null,
            {recount: true});
        return {...totals};
      });
    }),

  };
}

module.exports = {makeCourseFunctions};

