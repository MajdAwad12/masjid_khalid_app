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
  assert.ok((await upload(first)).ok);
  const create = {createWithImage: true, imagePath: first, expectedImagePath: ""};
  assert.equal((await save(create)).body.result?.imagePath, first);
  assert.equal((await save(create)).body.result?.courseId, course.id);
  assert.equal((await read(first)).status, 403);
  assert.ok((await read(first, auth)).ok);
  assert.equal((await save({isVisible: true})).status, 200);
  assert.equal((await course.get()).get("imagePath"), first);
  assert.ok((await read(first)).ok);
  assert.ok((await upload(next)).ok);
  assert.equal((await read(next)).status, 403);
  assert.equal((await remove(first)).status, 403);
  const replace = {isVisible: true, expectedImagePath: first, imagePath: next};
  assert.equal((await save(replace)).body.result?.imagePath, next);
  assert.equal((await read(first)).status, 403);
  assert.ok((await read(next)).ok);
  assert.equal((await save({...replace, imagePath: ""})).body.error?.status, "ABORTED");
  assert.equal((await save({...replace, imagePath: first.replace(course.id, "anotherCourse123")}))
      .body.error?.status, "INVALID_ARGUMENT");
  assert.ok((await remove(first)).ok);
  assert.equal((await save({imagePath: "", expectedImagePath: next})).body.result?.imagePath, "");
  assert.ok((await remove(next)).ok);
  assert.equal((await call("deleteCourse", {courseId: course.id}, token)).status, 200);
  assert.equal((await upload(first)).status, 403);
  console.log("PASS course image create, retry, visibility, legacy edits, replacement, removal and deletion");
};
