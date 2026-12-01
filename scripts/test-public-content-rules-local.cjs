"use strict";

// Run via "firebase emulators:exec --only auth,firestore --project
// demo-masjid-rules" so both hosts and the demo project are explicit.
const assert = require("node:assert/strict");
const {randomUUID} = require("node:crypto");
const {createRequire} = require("node:module");
const path = require("node:path");
const fxRequire = createRequire(path.resolve(__dirname, "../functions/package.json"));
const {initializeApp, deleteApp} = fxRequire("firebase-admin/app");
const {getAuth} = fxRequire("firebase-admin/auth");
const {getFirestore} = fxRequire("firebase-admin/firestore");

const project = "demo-masjid-rules";
function localEmulator(name) {
  const host = process.env[name];
  assert.match(host || "", /^(127\.0\.0\.1|localhost):[0-9]+$/, name);
  return `http://${host}`;
}

async function main() {
  const base = localEmulator("FIRESTORE_EMULATOR_HOST") +
    `/v1/projects/${project}/databases/(default)/documents`;
  const authBase = localEmulator("FIREBASE_AUTH_EMULATOR_HOST");
  assert.equal(process.env.GCLOUD_PROJECT, project, "use the dedicated demo project");
  const app = initializeApp({projectId: project});
  const db = getFirestore(app);
  const auth = getAuth(app);
  const id = randomUUID();
  const published = `announcements/${id}`;
  const hidden = `hidden_announcements/${id}`;
  const hideJob = `security_announcement_cover_hides/${id}`;
  const support = "app_settings/support";
  const users = [];
  const password = randomUUID();
  async function identity(claim, role) {
    const email = `${randomUUID()}@example.test`;
    const {uid} = await auth.createUser({email, password});
    users.push(uid);
    await Promise.all([
      auth.setCustomUserClaims(uid, {admin: claim}),
      db.doc(`users/${uid}`).set({role}),
    ]);
    const resp = await fetch(authBase +
      "/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo", {
      method: "POST", headers: {"Content-Type": "application/json"},
      body: JSON.stringify({email, password, returnSecureToken: true}),
    });
    assert.equal(resp.status, 200, "sign into the Auth emulator");
    const {idToken} = await resp.json();
    assert.ok(idToken);
    return {uid, token: idToken};
  }
  function fields(data) {
    return Object.fromEntries(Object.entries(data).map(([key, value]) =>
      [key, typeof value === "boolean" ? {booleanValue: value} : {stringValue: value}]));
  }
  async function request(method, endpoint, token, body) {
    const headers = {"Content-Type": "application/json"};
    if (token) headers.Authorization = `Bearer ${token}`;
    return fetch(base + endpoint, {method, headers, body: JSON.stringify(body)});
  }
  function write(doc, data, token) {
    return request("PATCH", "/" + doc, token, {fields: fields(data)});
  }
  async function expect(action, expected, description) {
    const resp = await action;
    assert.equal(resp.status, expected, description + ": " +
      (resp.status !== expected ? await resp.text() : ""));
    return resp;
  }
  const no = (action, label) => expect(action, 403, label);
  const yes = (action, label) => expect(action, 200, label);
  const query = (collectionId, token) => request("POST", ":runQuery", token, {structuredQuery: {
    from: [{collectionId}], orderBy: [{field: {fieldPath: "publishedAt"}, direction: "DESCENDING"}],
  }});
  try {
    const admin = await identity(true, "admin");
    const member = await identity(false, "member");
    const profileOnly = await identity(false, "admin");
    const revoked = await identity(true, "disabled");
    const announcement = {title: "إعلان", createdBy: admin.uid, publishedAt: "legacy-sort-key"};
    const jobData = {state: "pending"};
    for (const token of [undefined, member.token, admin.token]) {
      await no(write(hideJob, jobData, token), "only the server can start a hide");
    }
    await db.doc(hideJob).set(jobData);
    for (const token of [undefined, member.token, admin.token]) {
      await no(request("GET", "/" + hideJob, token), "hide operation is private");
      await no(request("GET", "/security_announcement_cover_hides", token), "hide operations cannot be listed");
      await no(write(hideJob, {state: "complete"}, token), "client cannot modify hide operation");
      await no(request("DELETE", "/" + hideJob, token), "client cannot unlock an announcement");
    }
    await no(write(published, announcement, admin.token), "in-flight hide blocks public creation");
    await no(write(hidden, announcement, admin.token), "in-flight hide blocks hidden creation");
    await db.doc(hideJob).delete();
    await no(write(published, {...announcement, createdBy: "another-admin"}, admin.token),
      "publisher must match verified identity");
    await no(write(published, {...announcement, restoredFromHidden: true}, admin.token),
      "restoration marker is server-owned");
    await yes(write(published, announcement, admin.token), "publish without a description");
    await no(write(published, {...announcement, createdBy: "another-admin"}, admin.token),
      "cannot reassign an existing publication");
    await db.doc(hideJob).set(jobData);
    await no(write(published, {...announcement, title: "تعديل"}, admin.token), "hide blocks public update");
    await no(request("DELETE", "/" + published, admin.token), "hide blocks public delete");
    await yes(request("GET", "/" + published), "published announcement readable during pending hide");
    const before = await yes(query("announcements"), "legacy query while a hide is pending");
    assert.ok((await before.json()).some(row => row.document?.name.endsWith("/" + published)));
    await no(write(hidden, announcement, admin.token), "visibility moves are server-owned");
    const move = db.batch();
    move.set(db.doc(hidden), {...announcement, publishedAt: new Date()});
    move.delete(db.doc(published));
    await move.commit();
    await no(write(hidden, {...announcement, title: "تعديل"}, admin.token), "hide blocks hidden update");
    await no(request("DELETE", "/" + hidden, admin.token), "hide blocks hidden delete");
    await yes(request("GET", "/" + hidden, admin.token), "hidden item remains readable by administrator");
    await db.doc(hideJob).delete();
    const after = await yes(query("announcements"), "legacy query still works after hide");
    assert.equal((await after.json()).some(row => row.document?.name.endsWith("/" + published)), false);
    await expect(request("GET", "/" + published), 404, "hidden item absent at previous public path");
    for (const token of [undefined, profileOnly.token, revoked.token]) {
      await no(request("GET", "/" + hidden, token), "hidden get requires claim and active profile");
      await no(query("hidden_announcements", token), "hidden list is restricted");
      await no(write(hidden, announcement, token), "hidden editing restricted");
      await no(write(support, {name: "مكتب المسجد", phone: "+123456789"}, token),
        "contact write requires claim and active profile");
    }
    await yes(query("hidden_announcements", admin.token), "admin can list hidden announcements");
    await yes(write(hidden, {...announcement, title: "عنوان آخر"}, admin.token), "admin can edit hidden");
    await no(write(hidden, {...announcement, coverRotation: "fake"}, admin.token),
      "client cannot acquire a cover-rotation lock");
    await db.doc(hidden).update({coverRotation: true});
    await no(write(hidden, announcement, admin.token), "client cannot release a cover-rotation lock");
    await no(write(hidden, {...announcement, title: "تعديل", coverRotation: true}, admin.token),
      "hidden content is stable during cover rotation");
    await no(write(published, announcement, admin.token), "hidden item cannot be recreated publicly");
    const docName = `projects/${project}/databases/(default)/documents/`;
    await no(request("POST", ":commit", admin.token, {writes: [
      {delete: docName + hidden}, {update: {name: docName + published, fields: fields(announcement)}},
    ]}), "client batch cannot restore a hidden item");
    await yes(request("DELETE", "/" + hidden, admin.token), "admin can delete a hidden item");
    await yes(write(published, announcement, admin.token), "public create works after unlock");
    await yes(write(published, {...announcement, title: "تعديل"}, admin.token), "public update after unlock");
    await yes(request("DELETE", "/" + published, admin.token), "public delete after unlock");
    const valid = {name: "مكتب المسجد", phone: "+123456789"};
    for (const token of [undefined, member.token, admin.token]) {
      await expect(request("GET", "/" + support, token), 404, "missing support document is readable");
    }
    for (const phase of ["create", "update"]) {
      const contact = phase === "create" ? valid : {name: "مسؤول الدعم", phone: "0501112222"};
      for (const token of [undefined, member.token, profileOnly.token, revoked.token]) {
        await no(write(support, contact, token), "unauthorized contact " + phase);
      }
      for (const invalid of [{...valid, phone: false}, {...valid, name: " "}, {...valid, name: " اسم"},
        {...valid, name: "اسم "}, {...valid, name: "a".repeat(81)}, {...valid, phone: "12-34"},
        {name: false}, {...valid, extra: "no"}]) {
        await no(write(support, invalid, admin.token), "reject invalid contact " + phase);
      }
      await yes(write(support, contact, admin.token), "admin contact " + phase);
      for (const token of [undefined, member.token]) {
        const read = await yes(request("GET", "/" + support, token), "public read after " + phase);
        assert.deepEqual((await read.json()).fields, fields(contact));
      }
    }
    for (const current of [{name: valid.name}, {phone: valid.phone}, {}, {name: "", phone: ""}]) {
      await no(write(support, current), "guest cannot change optional contact");
      await yes(write(support, current, admin.token), "admin can save optional contact");
      const result = await yes(request("GET", "/" + support), "public sees only saved contact fields");
      assert.deepEqual((await result.json()).fields ?? {}, fields(current));
    }
    await no(request("GET", "/app_settings", admin.token), "settings cannot be enumerated");
    await no(request("DELETE", "/" + support, admin.token), "accidental delete is forbidden");
    await no(write("app_settings/other", valid, admin.token), "arbitrary config writes forbidden");
    console.log("Public contact, legacy announcement query, private visibility and verified admin checks passed.");
  } finally {
    await Promise.all([
      ...[support, published, hidden, hideJob, ...users.map(uid => "users/" + uid)].map(doc => db.doc(doc).delete()),
      ...users.map(uid => auth.deleteUser(uid)),
    ]);
    await deleteApp(app);
  }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
