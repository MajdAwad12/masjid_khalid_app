"use strict";
/* eslint-disable require-jsdoc */
const crypto = require("node:crypto");
const {onCall, HttpsError} = require("firebase-functions/v2/https");
const {onDocumentCreated, onDocumentDeleted} =
    require("firebase-functions/v2/firestore");
const {getStorage} = require("firebase-admin/storage");
const {FieldValue} = require("firebase-admin/firestore");

const jobs = "security_announcement_cover_hides";
const storageOrigin = "https://firebasestorage.googleapis.com";
const blocked = () => new HttpsError("failed-precondition",
    "The announcement cover could not be safely retired.");

function owned(id, path) {
  const prefix = "announcements/" + id + "/images/";
  if (typeof path !== "string" || !path.startsWith(prefix)) return false;
  const leaf = path.slice(prefix.length);
  return !!leaf && leaf !== "." && leaf !== ".." &&
    !/[/\\\p{Cc}]/u.test(leaf);
}

// Resolve references without fetching a supplied URL. Both fields, when
// present, must independently identify the same object in our default bucket.
function publishedCover(id, data, bucket) {
  const stored = data.imagePath ?? "";
  const value = data.imageUrl ?? "";
  if (stored !== "" && !owned(id, stored)) throw blocked();
  if (value === "") return stored;
  const base = storageOrigin + "/v0/b/" + bucket + "/o/";
  if (typeof value !== "string" || !value.startsWith(base)) throw blocked();
  try {
    const url = new URL(value);
    const encoded = value.slice(base.length).split("?")[0];
    const path = decodeURIComponent(encoded);
    if (!owned(id, path) || (stored && stored !== path) ||
        encodeURIComponent(path) !== encoded || url.hash ||
        url.searchParams.get("alt") !== "media" ||
        url.searchParams.getAll("alt").length !== 1 ||
        url.searchParams.getAll("token").length > 1 ||
        [...url.searchParams.keys()].some(
            (k) => k !== "alt" && k !== "token")) {
      throw blocked();
    }
    return path;
  } catch {
    throw blocked();
  }
}

function replacementPath(id, rotation) {
  const hash = crypto.createHash("sha256").update(rotation).digest("hex");
  return "announcements/" + id + "/images/" + hash;
}

async function metadata(file) {
  try {
    const [result] = await file.getMetadata();
    return result;
  } catch (err) {
    if (Number(err.code) === 404) return null;
    throw err;
  }
}

function makeAnnouncementVisibility({db, requireAdmin}) {
  const publicRef = (id) => db.collection("announcements").doc(id);
  const hiddenRef = (id) => db.collection("hidden_announcements").doc(id);
  const jobRef = (id) => db.collection(jobs).doc(id);
  const bucket = () => getStorage().bucket();

  async function deleteUnreferencedCover(id, path, cutoff) {
    await db.runTransaction(async (tx) => {
      const [published, hidden, job] = await tx.getAll(
          publicRef(id), hiddenRef(id), jobRef(id));
      if (job.exists) return;
      if ([published, hidden].some((doc) => doc.exists &&
        publishedCover(id, doc.data(), bucket().name) === path)) return;
      const file = bucket().file(path);
      const meta = await metadata(file);
      // A delayed delete event must not remove a newer upload at this path.
      if (meta && Date.parse(meta.timeCreated) <= cutoff) {
        await file.delete({ifGenerationMatch: meta.generation,
          ignoreNotFound: true});
      }
    });
  }

  // Old clients could leave earlier covers behind after a failed cleanup.
  // Their bearer URLs are independent of the current Firestore fields.
  async function checkImageDirectory(id, allowed, requireAll = false) {
    const [files, next] = await bucket().getFiles({
      prefix: "announcements/" + id + "/images/",
      autoPaginate: false, versions: true, maxResults: allowed.length + 1,
    });
    const names = files.map((file) => file.name);
    if (next || new Set(names).size !== names.length ||
        names.some((name) => !allowed.includes(name)) ||
        (requireAll && names.length !== allowed.length)) {
      throw blocked();
    }
  }

  async function move(tx, from, to, data) {
    const receipt = db.collection("security_public_notification_deliveries")
        .doc("announcements_" + from.id);
    // News moves cannot publish on their own. Leave the ledger available
    // for an original creation event that hasn't reached the trigger yet.
    if (data.kind === "recordedLesson" && !(await tx.get(receipt)).exists) {
      tx.create(receipt, {state: "suppressed"});
    }
    tx.create(to, data);
    tx.delete(from);
  }

  // Every Storage side effect is repeatable if the Firestore commit fails.
  // The durable private job pins the source generation and the backup identity.
  async function finishHide(id, rotation) {
    await db.runTransaction(async (tx) => {
      const [job, current, hidden] = await tx.getAll(jobRef(id),
          publicRef(id), hiddenRef(id));
      if (!job.exists || job.get("rotation") !== rotation) return;
      if (typeof rotation !== "string" || !rotation) throw blocked();
      const {path, generation, md5} = job.data();
      if (!current.exists || hidden.exists ||
          publishedCover(id, current.data(), bucket().name) !== path) {
        throw blocked();
      }
      const source = bucket().file(path);
      const next = replacementPath(id, rotation);
      const target = bucket().file(next);
      const original = await metadata(source);
      let backup = await metadata(target);
      try {
        await checkImageDirectory(id, [path, next]);
      } catch (error) {
        if (error.code !== "failed-precondition" || !original || backup) {
          throw error;
        }
        tx.delete(job.ref); // No Storage change to resume.
        return;
      }
      if (original && String(original.generation) !== generation) {
        // A concurrent replacement won before the job locked client writes.
        // Preserve both objects for review if a backup already exists.
        if (backup) throw blocked();
        tx.delete(job.ref);
        return;
      }
      if (!backup) {
        if (!original) {
          tx.delete(job.ref); // Leave the public record editable for repair.
          return;
        }
        const [bytes] = await source.download();
        if (crypto.createHash("md5").update(bytes).digest("base64") !== md5) {
          throw blocked();
        }
        try {
          await target.save(bytes, {resumable: false,
            preconditionOpts: {ifGenerationMatch: 0}, metadata: {
              contentType: original.contentType,
              cacheControl: "private, no-store",
              metadata: {masjidCoverRotation: rotation},
            }});
        } catch (err) {
          if (Number(err.code) !== 412) throw err;
        }
        backup = await metadata(target);
      }
      if (backup?.md5Hash !== md5 ||
          backup.metadata?.masjidCoverRotation !== rotation) {
        if (!original) throw blocked();
        tx.delete(job.ref); // Keep the source and the unrecognized object.
        return;
      }
      if (original) {
        await bucket().file(path, {generation}).delete({
          ifGenerationMatch: generation, ignoreNotFound: true,
        });
      }
      if (await metadata(source)) throw blocked();
      await checkImageDirectory(id, [next], true);
      await move(tx, current.ref, hidden.ref,
          {...current.data(), imagePath: next, imageUrl: ""});
      tx.delete(job.ref);
    });
  }

  const cleanup = (collection) => onDocumentDeleted({
    document: collection + "/{announcementId}", region: "me-west1",
    retry: true, maxInstances: 3,
  }, async (event) => {
    const id = event.params.announcementId;
    if (!event.data) return;
    try {
      const path = publishedCover(id, event.data.data(), bucket().name);
      if (path) {
        await deleteUnreferencedCover(id, path,
            event.data.updateTime.toMillis());
      }
    } catch (error) {
      // Leave ambiguous legacy references intact rather than retrying forever.
      if (error.code !== "failed-precondition") throw error;
    }
  });

  return {
    createHiddenAnnouncement: onCall({region: "us-central1"}, async (req) => {
      const uid = await requireAdmin(req);
      const {id, title, description, isImportant, imagePath, recordingUrl,
        sendNotification, reviewedPushTitle} = req.data || {};
      if (typeof id !== "string" || !/^[a-zA-Z0-9]{20}$/.test(id) ||
          typeof title !== "string" || !title.trim() || title.length > 120 ||
          typeof description !== "string" || description.length > 2000 ||
          typeof isImportant !== "boolean" ||
          (recordingUrl !== undefined &&
          typeof sendNotification !== "boolean") ||
          (imagePath !== "" && !owned(id, imagePath))) {
        throw new HttpsError("invalid-argument", "Invalid announcement.");
      }
      if (recordingUrl !== undefined) {
        let url;
        try {
          if (typeof recordingUrl === "string" && recordingUrl.length <= 2048) {
            url = new URL(recordingUrl);
          }
        } catch {
          throw new HttpsError("invalid-argument", "Invalid recording.");
        }
        if (url?.protocol !== "https:" || url.username || url.password) {
          throw new HttpsError("invalid-argument", "Invalid recording.");
        }
      }
      const notify = !recordingUrl || sendNotification;
      const hidden = hiddenRef(id);
      const receipt = db.collection("security_public_notification_deliveries")
          .doc("announcements_" + id);
      await db.runTransaction(async (tx) => {
        const snapshots = await tx.getAll(publicRef(id), hidden,
            jobRef(id), receipt);
        if (snapshots.some((s) => s.exists)) {
          throw new HttpsError("already-exists", "Announcement already saved.");
        }
        tx.create(hidden, {title: title.trim(), description, isImportant,
          imagePath, imageUrl: "", createdBy: uid,
          publishedAt: FieldValue.serverTimestamp(),
          pushTitleReviewed: reviewedPushTitle === title.trim(),
          ...(recordingUrl ? {kind: "recordedLesson", recordingUrl} : {})});
        tx.create(receipt, {
          state: notify ? "hidden-requested" : "suppressed",
          ...(notify ? {requestedAt: FieldValue.serverTimestamp()} : {}),
        });
      });
      return {id};
    }),
    cleanupUnreferencedAnnouncementCover: onCall({region: "us-central1"},
        async (req) => {
          await requireAdmin(req);
          const {id, path} = req.data || {};
          if (typeof id !== "string" || !id || id.includes("/") ||
              Buffer.byteLength(id) > 1500 || !owned(id, path)) {
            throw new HttpsError("invalid-argument", "Invalid cover path.");
          }
          await deleteUnreferencedCover(id, path, Date.now());
          return {};
        }),
    setAnnouncementHidden: onCall({region: "us-central1"}, async (req) => {
      await requireAdmin(req);
      const {id, hidden} = req.data || {};
      if (typeof id !== "string" || !id || id.includes("/") ||
          id.length > 1500 || typeof hidden !== "boolean") {
        throw new HttpsError("invalid-argument", "Invalid announcement.");
      }
      const from = hidden ? publicRef(id) : hiddenRef(id);
      const to = hidden ? hiddenRef(id) : publicRef(id);
      const rotation = await db.runTransaction(async (tx) => {
        const [source, target, job] = await tx.getAll(from, to, jobRef(id));
        if (job.exists) {
          if (!hidden || !source.exists || target.exists) throw blocked();
          const rotation = job.get("rotation");
          if (typeof rotation !== "string" || !rotation) throw blocked();
          return rotation;
        }
        if (!source.exists && target.exists) {
          if (hidden) {
            const data = target.data();
            const path = publishedCover(id, data, bucket().name);
            if (data.coverRotation) throw blocked();
            await checkImageDirectory(id, path ? [path] : []);
            if (path) {
              const meta = await metadata(bucket().file(path));
              const marker = meta?.metadata?.masjidCoverRotation;
              if (data.imageUrl || !marker ||
                  path !== replacementPath(id, marker)) {
                throw blocked();
              }
            }
          }
          return;
        }
        if (!source.exists || target.exists) throw blocked();
        const data = source.data();
        if (hidden) {
          const path = publishedCover(id, data, bucket().name);
          await checkImageDirectory(id, path ? [path] : []);
          if (path) {
            const meta = await metadata(bucket().file(path));
            if (!meta?.generation || !meta.md5Hash) throw blocked();
            const rotation = crypto.randomUUID();
            tx.create(job.ref, {path, generation: String(meta.generation),
              md5: meta.md5Hash, rotation});
            return rotation;
          }
        } else {
          if (data.coverRotation) {
            throw new HttpsError("failed-precondition", "Cannot restore.");
          }
          if (!data.imageUrl && owned(id, data.imagePath)) {
            data.imageUrl = storageOrigin + "/v0/b/" + bucket().name + "/o/" +
              encodeURIComponent(data.imagePath) + "?alt=media";
          }
          data.restoredFromHidden = true;
        }
        await move(tx, from, to, data);
      });
      if (rotation) {
        await finishHide(id, rotation);
        const result = await to.get();
        if (result.get("imagePath") !== replacementPath(id, rotation)) {
          throw blocked();
        }
      }
      return {hidden};
    }),
    finishHiddenAnnouncementCover: onDocumentCreated({
      document: jobs + "/{announcementId}", region: "me-west1", retry: true,
    }, (event) => finishHide(event.params.announcementId,
        event.data.get("rotation"))),
    cleanupDeletedAnnouncementImage: cleanup("announcements"),
    cleanupDeletedHiddenAnnouncementImage: cleanup("hidden_announcements"),
  };
}

module.exports = {makeAnnouncementVisibility};
