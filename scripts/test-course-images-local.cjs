"use strict";

const assert = require("node:assert/strict");

module.exports = async function testCourseImages({db, bucket, host, call, token}) {
  assert.match(host, /^(localhost|127\.0\.0\.1):\d+$/);
  assert.match(bucket.name, /^demo-/);
  const course = db.collection("courses").doc();
  const base = {courseId: course.id, title: "Image fixture", registrationMode: "approval",
    isOpen: true, isVisible: false};
  const prefix = "courses/" + course.id + "/images/";
  const first = prefix + "a".repeat(32) + ".png";
  const next = prefix + "b".repeat(32) + ".png";
  const api = "http://" + host + "/v0/b/" + bucket.name + "/o";
  const auth = {Authorization: "Firebase " + token};
  const upload = (path) => fetch(api + "?name=" + encodeURIComponent(path), {
    method: "POST", headers: {...auth, "Content-Type": "image/png"}, body: Buffer.from("image fixture"),
  });
  const read = (path, headers) => fetch(api + "/" + encodeURIComponent(path) + "?alt=media", {headers});
  const remove = (path) => fetch(api + "/" + encodeURIComponent(path), {method: "DELETE", headers: auth});
  const save = (fields) => call("saveCourse", {...base, ...fields}, token);
  async function downloadUrl(path) {
    const url = api + "/" + encodeURIComponent(path);
    const response = await fetch(url);
    assert.equal(response.status, 200);
    const bearer = (await response.json()).downloadTokens?.split(",")[0];
    assert.ok(bearer, "Storage must issue a real download token");
    const issued = url + "?alt=media&token=" + encodeURIComponent(bearer);
    const before = await fetch(issued);
    assert.equal(before.status, 200);
    assert.equal(await before.text(), "image fixture");
    return issued;
  }
  async function revoked(url) {
    assert.ok([401, 403, 404].includes((await fetch(url)).status));
  }
  assert.ok((await upload(first)).ok);
  const create = {createWithImage: true, imagePath: first, expectedImagePath: ""};
  assert.equal((await save(create)).body.result?.imagePath, first);
  assert.equal((await save(create)).body.result?.courseId, course.id);
  assert.equal((await read(first)).status, 403);
  assert.ok((await read(first, auth)).ok);
  assert.equal((await save({isVisible: true})).status, 200);
  assert.equal((await course.get()).get("imagePath"), first);
  assert.ok((await read(first)).ok);
  const firstUrl = await downloadUrl(first);
  assert.ok((await upload(next)).ok);
  assert.equal((await read(next)).status, 403);
  assert.equal((await remove(first)).status, 403);
  const replace = {isVisible: true, expectedImagePath: first, imagePath: next};
  assert.equal((await save(replace)).body.result?.imagePath, next);
  assert.equal((await read(first)).status, 403);
  assert.ok((await read(next)).ok);
  const publicUrl = await downloadUrl(next);
  assert.equal((await save({...replace, imagePath: ""})).body.error?.status, "ABORTED");
  assert.equal((await save({...replace, imagePath: first.replace(course.id, "anotherCourse123")}))
      .body.error?.status, "INVALID_ARGUMENT");
  // Another editor's staged upload cannot be mistaken for discarded media.
  const draft = prefix + "d".repeat(32) + ".png";
  assert.ok((await upload(draft)).ok);
  assert.equal((await save({})).body.error?.status, "FAILED_PRECONDITION");
  assert.equal((await course.get()).get("isVisible"), true);
  assert.equal((await fetch(publicUrl)).status, 200);
  assert.ok((await remove(draft)).ok);
  const roster = db.collection("course_registrations");
  const seats = [roster.doc(), roster.doc()];
  for (const seat of seats) await seat.set({courseId: course.id, status: "pending"});
  assert.equal((await save({capacity: 1})).body.error?.status, "FAILED_PRECONDITION");
  assert.equal((await course.get()).get("isVisible"), true);
  assert.equal((await db.collection("security_deleted_courses").doc(course.id).get()).exists, false);
  assert.equal((await fetch(publicUrl)).status, 200);
  for (const seat of seats) assert.equal((await seat.get()).get("status"), "pending");
  for (const result of await Promise.all([save({}), save({})])) {
    assert.equal(result.status, 200, JSON.stringify(result.body));
  }
  const hidden = (await course.get()).data();
  assert.equal(hidden.isVisible, false);
  assert.notEqual(hidden.imagePath, next);
  await revoked(publicUrl);
  await revoked(firstUrl); // The first replacement's client cleanup was lost.
  assert.equal((await read(hidden.imagePath)).status, 403);
  assert.equal(await (await read(hidden.imagePath, auth)).text(), "image fixture");
  assert.equal((await remove(hidden.imagePath)).status, 403);
  assert.equal((await save({isVisible: true})).status, 200);
  assert.equal(await (await read(hidden.imagePath)).text(), "image fixture");
  await revoked(publicUrl);

  const restoredUrl = await downloadUrl(hidden.imagePath);
  const replacement = prefix + "c".repeat(32) + ".png";
  assert.ok((await upload(replacement)).ok);
  const hideAndReplace = {imagePath: replacement, expectedImagePath: hidden.imagePath};
  assert.equal((await save(hideAndReplace)).body.result?.imagePath, replacement);
  assert.equal((await save({title: "Newer hidden title"})).status, 200);
  assert.equal((await save(hideAndReplace)).body.result?.imagePath, replacement);
  assert.equal((await course.get()).get("title"), "Newer hidden title");
  const replaced = (await course.get()).get("imagePath");
  assert.notEqual(replaced, replacement);
  await revoked(restoredUrl);
  assert.equal((await read(replaced)).status, 403);
  assert.equal(await (await read(replaced, auth)).text(), "image fixture");
  assert.ok((await upload(draft)).ok);
  assert.equal((await save({imagePath: draft, expectedImagePath: replaced})).body.result?.imagePath, draft);
  assert.ok((await remove(replaced)).ok);
  assert.equal((await read(draft)).status, 403);
  assert.equal(await (await read(draft, auth)).text(), "image fixture");
  assert.equal((await save({imagePath: "", expectedImagePath: draft})).body.result?.imagePath, "");
  assert.ok((await remove(draft)).ok);
  // Recreate the two crash boundaries with the same private checkpoint the
  // callable persists. Only the fixture uses Admin SDK access to inject faults.
  const interrupted = prefix + "e".repeat(32) + ".png";
  assert.ok((await upload(interrupted)).ok);
  assert.equal((await save({isVisible: true, imagePath: interrupted, expectedImagePath: ""})).status, 200);
  const interruptedUrl = await downloadUrl(interrupted);
  const {planHide} = require("../functions/course_image_visibility");
  const job = await planHide(bucket, course.id, interrupted, interrupted);
  const fence = db.collection("security_deleted_courses").doc(course.id);
  const batch = db.batch();
  batch.create(fence, {...job, edits: {title: "Recovered hide", capacity: null,
    isVisible: false}, adminUid: "fixture-admin", receipt: "fixture-receipt"});
  batch.update(course, {imageHidePending: job.selected});
  await batch.commit();
  assert.equal((await upload(draft)).status, 403);
  // Model a previously authorized upload finishing after reservation.
  await bucket.file(draft).save(Buffer.from("draft"), {resumable: false});
  assert.equal((await save({})).body.error?.status, "FAILED_PRECONDITION");
  assert.ok((await remove(draft)).ok);
  const backup = bucket.file(job.target);
  const copyOptions = {resumable: false, metadata: {contentType: "image/png",
    metadata: {courseImageRotation: job.nonce}}};
  await backup.save(Buffer.from("wrong bytes"), copyOptions);
  assert.equal((await remove(job.target)).status, 403);
  assert.equal((await save({})).body.error?.status, "FAILED_PRECONDITION");
  assert.equal((await course.get()).get("isVisible"), true);
  assert.equal((await fetch(interruptedUrl)).status, 200);
  await backup.delete();
  await backup.save(Buffer.from("image fixture"), copyOptions);
  await bucket.file(interrupted, {generation: job.sources[0].generation}).delete();
  assert.equal((await save({isVisible: true, title: "Conflicting edit"})).body.error?.status, "ABORTED");
  assert.equal((await course.get()).get("title"), "Recovered hide");
  assert.equal((await course.get()).get("isVisible"), false);
  assert.equal((await save({})).status, 200);
  assert.equal((await fence.get()).exists, false);
  assert.equal((await course.get()).get("imagePath"), job.target);
  assert.equal(await (await read(job.target, auth)).text(), "image fixture");
  await revoked(interruptedUrl);
  assert.equal((await save({isVisible: true})).status, 200);
  await revoked(interruptedUrl);
  const finalUrl = await downloadUrl(job.target);
  // Seats can be taken between a crashed retirement and its retry. Its
  // requested capacity must never replace the valid one or re-expose a URL.
  const retire = await planHide(bucket, course.id, job.target, "");
  const removeJob = db.batch();
  removeJob.create(fence, {...retire, edits: {isVisible: false, capacity: 1},
    adminUid: "fixture-admin", receipt: "remove-receipt"});
  removeJob.update(course, {imageHidePending: ""});
  await removeJob.commit();
  await bucket.file(job.target, {generation: retire.sources[0].generation}).delete();
  assert.equal((await save({capacity: 1, title: "Invalid edit", imagePath: "",
    expectedImagePath: job.target})).body.error?.status, "FAILED_PRECONDITION");
  assert.equal((await course.get()).get("isVisible"), false);
  assert.equal((await course.get()).get("imagePath"), "");
  assert.equal((await course.get()).get("capacity"), null);
  assert.notEqual((await course.get()).get("title"), "Invalid edit");
  await revoked(finalUrl);
  assert.equal((await call("deleteCourse", {courseId: course.id}, token)).status, 200);
  assert.equal((await upload(first)).status, 403);
  console.log("PASS course image token revocation, admin preview, restore, concurrent hides, retry, replacement, removal and deletion");
};
