"use strict";
/* eslint-disable require-jsdoc */
const crypto = require("node:crypto");
const {HttpsError} = require("firebase-functions/v2/https");

const blocked = () => new HttpsError("failed-precondition",
    "Cannot safely retire the course image.");

async function metadata(file) {
  try {
    return (await file.getMetadata())[0];
  } catch (err) {
    if (Number(err.code) === 404) return null;
    throw err;
  }
}

async function checkDirectory(bucket, id, allowed, requireAll = false) {
  const [files, next] = await bucket.getFiles({
    prefix: "courses/" + id + "/images/", versions: true,
    autoPaginate: false, maxResults: allowed.length + 1,
  });
  const names = files.map((f) => f.name);
  if (next || new Set(names).size !== names.length ||
      (requireAll && names.length !== allowed.length) ||
      names.some((name) => !allowed.includes(name))) throw blocked();
}

function owned(id, path) {
  return new RegExp("^courses/" + id +
      "/images/[a-f0-9]{32}\\.(jpg|png|webp)$").test(path);
}

// The app normally deletes detached files. Mark the generation while it is
// still attached so a future hide can retire it if client cleanup is lost.
async function markDetached(bucket, id, path) {
  if (!owned(id, path)) throw blocked();
  const file = bucket.file(path);
  const meta = await metadata(file);
  if (meta) {
    await file.setMetadata({metadata: {...meta.metadata,
      detachedCourseGeneration: String(meta.generation)}},
    {ifGenerationMatch: meta.generation,
      ifMetagenerationMatch: meta.metageneration});
  }
}

// Pin every source before changing Storage. Client uploads are fenced by
// the existing per-course Storage write guard until the transaction finishes.
async function planHide(bucket, id, current, selected) {
  const [files] = await bucket.getFiles({
    prefix: "courses/" + id + "/images/", versions: true,
  });
  const names = files.map((f) => f.name);
  if (new Set(names).size !== names.length ||
      [current, selected].some((path) => path && !names.includes(path))) {
    throw blocked();
  }
  const sources = [];
  for (const file of files) {
    const path = file.name;
    const meta = file.metadata;
    if (!owned(id, path) || !meta.generation || !meta.md5Hash) throw blocked();
    const generation = String(meta.generation);
    if (path !== current && path !== selected &&
        meta.metadata?.detachedCourseGeneration !== generation) {
      throw blocked(); // Preserve another editor's uncommitted upload.
    }
    sources.push({path, generation, md5: meta.md5Hash});
  }
  const nonce = crypto.randomBytes(16).toString("hex");
  const target = selected ? selected.replace(/[a-f0-9]{32}(?=\.)/, nonce) : "";
  return {sources, selected, target, nonce};
}

// All Storage work is replayable after an interrupted Firestore commit.
// Never publish the destination path or inherit the source's bearer tokens.
async function retireImages(bucket, id, job) {
  const {sources, selected, target, nonce} = job;
  const allowed = sources.map((s) => s.path);
  if (target) allowed.push(target);
  await checkDirectory(bucket, id, allowed);
  if (target) {
    const source = sources.find((s) => s.path === selected);
    const destination = bucket.file(target);
    let copy = await metadata(destination);
    if (!copy) {
      const original = bucket.file(source.path,
          {generation: source.generation});
      const meta = await metadata(original);
      if (String(meta?.generation) !== source.generation) throw blocked();
      const [bytes] = await original.download();
      if (crypto.createHash("md5").update(bytes).digest("base64") !==
          source.md5) throw blocked();
      try {
        await destination.save(bytes, {resumable: false,
          preconditionOpts: {ifGenerationMatch: 0},
          metadata: {contentType: meta.contentType,
            cacheControl: "private, no-store",
            metadata: {courseImageRotation: nonce}},
        });
      } catch (err) {
        if (Number(err.code) !== 412) throw err;
      }
      copy = await metadata(destination);
    }
    if (copy?.md5Hash !== source.md5 ||
        copy.metadata?.courseImageRotation !== nonce) throw blocked();
  }
  for (const {path, generation} of sources) {
    const live = await metadata(bucket.file(path));
    if (live && String(live.generation) !== generation) throw blocked();
    await bucket.file(path, {generation}).delete({ifGenerationMatch: generation,
      ignoreNotFound: true});
    if (await metadata(bucket.file(path))) throw blocked();
  }
  await checkDirectory(bucket, id, target ? [target] : [], true);
}

async function canCancelHide(bucket, job) {
  // With a selected image the first Storage mutation creates the backup.
  // Its absence also permits repair of an upload lost before the fence.
  if (job.target) return !await metadata(bucket.file(job.target));
  for (const {path, generation} of job.sources) {
    const live = await metadata(bucket.file(path));
    if (String(live?.generation) !== generation) return false;
  }
  return true;
}

module.exports = {planHide, retireImages, canCancelHide, markDetached};
