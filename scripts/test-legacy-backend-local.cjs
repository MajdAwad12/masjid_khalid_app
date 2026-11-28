"use strict";

// Run against a disposable emulator loaded from the pre-upgrade commit.
const assert = require("node:assert/strict");
const {randomUUID, randomBytes} = require("node:crypto");
const {createRequire} = require("node:module");
const path = require("node:path");
const fx = createRequire(path.resolve(__dirname, "../functions/package.json"));
const project = "demo-masjid-legacy";
assert.equal(process.env.GCLOUD_PROJECT, project);
for (const variable of ["FIRESTORE_EMULATOR_HOST", "FIREBASE_AUTH_EMULATOR_HOST", "FIREBASE_EMULATOR_HUB"]) {
  assert.match(process.env[variable] || "", /^(127\.0\.0\.1|localhost):\d+$/);
}
const {initializeApp, deleteApp} = fx("firebase-admin/app");
const {getFirestore} = fx("firebase-admin/firestore");
const {getAuth} = fx("firebase-admin/auth");

async function main() {
  const hub = "http://" + process.env.FIREBASE_EMULATOR_HUB;
  const services = await (await fetch(hub + "/emulators")).json();
  assert.ok(services.functions && services.firestore && services.auth);
  // The old public sender uses an FCM topic. Exercise only HTTP functions.
  const disabled = await fetch(hub + "/functions/disableBackgroundTriggers", {method: "PUT"});
  assert.deepEqual(await disabled.json(), {enabled: false});
  const app = initializeApp({projectId: project});
  const db = getFirestore(app);
  const auth = getAuth(app);
  try {
    const password = randomUUID();
    const email = randomUUID() + "@example.invalid";
    const {uid} = await auth.createUser({email, password});
    await auth.setCustomUserClaims(uid, {admin: true});
    await db.doc("users/" + uid).set({role: "admin"});
    const authUrl = "http://" + process.env.FIREBASE_AUTH_EMULATOR_HOST;
    const firestoreUrl = "http://" + process.env.FIRESTORE_EMULATOR_HOST;
    const fsUrl = firestoreUrl + "/v1/projects/" + project + "/databases/(default)/documents";
    const functionsUrl = "http://127.0.0.1:" + services.functions.port + "/" + project + "/us-central1/";
    const post = (url, body, token) => fetch(url, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        ...(token ? {Authorization: "Bearer " + token} : {}),
      },
      body: JSON.stringify(body),
    });
    const signIn = await post(authUrl + "/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo", {
      email, password, returnSecureToken: true,
    });
    assert.equal(signIn.status, 200);
    const {idToken} = await signIn.json();
    const call = (name, data) => post(functionsUrl + name, {data}, idToken);
    const query = (collectionId, token) => post(fsUrl + ":runQuery", {
      structuredQuery: {
        from: [{collectionId}],
        orderBy: [{field: {fieldPath: "publishedAt"}, direction: "DESCENDING"}],
      },
    }, token);
    const news = db.collection("announcements").doc();
    await news.set({title: "عنوان قديم", publishedAt: new Date()});
    for (const token of [undefined, idToken]) {
      const result = await query("announcements", token);
      assert.equal(result.status, 200);
      assert.ok((await result.json()).some((row) => row.document?.name.endsWith("/" + news.id)));
    }
    assert.equal((await query("hidden_announcements", idToken)).status, 403);
    const headers = {"Content-Type": "application/json", Authorization: "Bearer " + idToken};
    const support = await fetch(fsUrl + "/app_settings/support", {headers});
    assert.equal(support.status, 403);
    for (const name of ["syncPublicInstallation", "setAnnouncementHidden"]) {
      assert.equal((await call(name, {})).status, 404);
    }
    console.log("PASS legacy ordered feed for guest/admin; private/support reads denied; new callables absent");

    const announcementUrl = fsUrl + "/announcements/" + db.collection("announcements").doc().id;
    const fields = {
      title: {stringValue: "عنوان"},
      description: {stringValue: ""},
      createdBy: {stringValue: uid},
      publishedAt: {timestampValue: new Date().toISOString()},
    };
    const editNews = () => fetch(announcementUrl, {
      method: "PATCH", headers, body: JSON.stringify({fields}),
    });
    assert.equal((await editNews()).status, 200);
    fields.title.stringValue = "عنوان محدث";
    assert.equal((await editNews()).status, 200);
    assert.equal((await fetch(announcementUrl, {method: "DELETE", headers})).status, 200);
    if (process.env.MASJID_LEGACY_FIXTURE === "7a0f6a3") {
      for (const collection of ["course_counts", "activity_counts"]) {
        assert.equal((await query(collection, idToken)).status, 403);
      }
      for (const name of ["manageCourseRegistration", "manageActivityRegistration"]) {
        assert.equal((await call(name, {})).status, 404);
      }
    }
    console.log("PASS legacy administrator announcement create/edit/delete");

    const program = {title: "اختبار", registrationMode: "approval", isOpen: true, isVisible: true};
    const course = await call("saveCourse", program);
    assert.equal(course.status, 200);
    const {result: {courseId}} = await course.json();
    const activityId = db.collection("activities").doc().id;
    assert.equal((await call("saveActivity", {...program, activityId, kind: "activity"})).status, 200);
    assert.equal((await call("saveHomework", {title: "اختبار", homeworkId: db.collection("homework").doc().id, isVisible: true})).status, 200);
    for (const [kind, parent] of [["Course", courseId], ["Activity", activityId]]) {
      const field = kind.toLowerCase() + "Id";
      const endpoint = "decide" + kind + "Registration";
      const manual = await call("adminAdd" + kind + "Participant", {
        [field]: parent, fullName: "اختبار يدوي", phone: "",
      });
      assert.equal(manual.status, 200);
      const reg = db.collection(kind.toLowerCase() + "_registrations").doc(randomBytes(32).toString("hex"));
      await reg.set({[field]: parent, status: "pending", deviceVerified: false});
      const args = {[field]: parent, registrationId: reg.id};
      const invalid = await call(endpoint, {...args, decision: "remove"});
      assert.equal((await invalid.json()).error.status, "INVALID_ARGUMENT");
      for (const decision of ["accepted", "rejected"]) {
        assert.equal((await call(endpoint, {...args, decision})).status, 200);
        assert.equal((await reg.get()).get("status"), decision);
      }
      const missing = await call(endpoint, {
        ...args, registrationId: randomBytes(32).toString("hex"), decision: "accepted",
      });
      assert.equal(missing.status, 404);
      assert.equal((await missing.json()).error.message, "Registration not found.");
    }
    console.log("PASS legacy course/activity/homework saves; both rosters accept/reject; invalid removal and actual missing-record errors distinguished");
  } finally {
    await deleteApp(app);
  }
}
main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
