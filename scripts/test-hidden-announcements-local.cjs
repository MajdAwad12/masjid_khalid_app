'use strict';

// firebase emulators:exec --project demo-masjid-hidden --only auth,firestore,storage "node scripts/test-hidden-announcements-local.cjs"
const assert = require('node:assert/strict');
const path = require('node:path');
const Module = require('node:module');
const project = 'demo-masjid-hidden';
assert.equal(process.env.GCLOUD_PROJECT, project);
for (const key of ['FIREBASE_AUTH_EMULATOR_HOST', 'FIRESTORE_EMULATOR_HOST', 'FIREBASE_STORAGE_EMULATOR_HOST']) {
  assert.match(process.env[key] || '', /^127\.0\.0\.1:\d+$/, key);
}
const bucketName = project + '.appspot.com';
process.env.FIREBASE_CONFIG = JSON.stringify({projectId: project, storageBucket: bucketName});
const fx = Module.createRequire(path.resolve(__dirname, '../functions/package.json'));
const messages = [];
const original = Module._load;
Module._load = function(name, ...args) {
  if (name === 'firebase-admin/messaging') return {getMessaging: () => ({
    send: async message => { messages.push(message); return 'local-fcm'; },
  })};
  return original.call(this, name, ...args);
};
const handlers = fx('./index');
Module._load = original;
const db = fx('firebase-admin/firestore').getFirestore();
const auth = fx('firebase-admin/auth').getAuth();
const bucket = fx('firebase-admin/storage').getStorage().bucket();
const docs = 'http://' + process.env.FIRESTORE_EMULATOR_HOST +
  '/v1/projects/' + project + '/databases/(default)/documents/';
const objects = 'http://' + process.env.FIREBASE_STORAGE_EMULATOR_HOST + '/v0/b/' + bucketName + '/o/';

async function run() {
  const user = await auth.createUser({});
  await auth.setCustomUserClaims(user.uid, {admin: true});
  await db.doc('users/' + user.uid).set({role: 'admin'});
  const staff = {uid: user.uid, token: {admin: true}};
  await db.doc('security_public_installations/test').set({
    token: 'emulator-only', ownerUid: null, enrolled: 1, ownerSince: 1, touched: Date.now(),
  });
  for (const notify of [true, false]) {
    const hidden = db.collection('hidden_announcements').doc();
    const id = hidden.id;
    const visible = db.doc('announcements/' + id);
    const cover = 'announcements/' + id + '/images/test.png';
    await bucket.file(cover).save(Buffer.from('fixture'), {metadata: {contentType: 'image/png'}});
    const data = {id, title:'مجلس التجويد', description:'private description', imagePath:cover,
      reviewedPushTitle:'مجلس التجويد', sendNotification:notify, isImportant:false};
    const create = (actor, values = data) => handlers.createHiddenAnnouncement.run({auth:actor, data:values});
    const move = hide => handlers.setAnnouncementHidden.run({auth:staff, data:{id,hidden:hide}});
    await assert.rejects(create(undefined), {code:'unauthenticated'});
    await assert.rejects(create({uid:user.uid,token:{}}), {code:'permission-denied'});
    await assert.rejects(create(staff,{...data,imagePath:'other/path'}), {code:'invalid-argument'});
    await create(staff);
    await assert.rejects(create(staff), {code:'already-exists'});
    const before = await visible.get();
    const snap = await hidden.get();
    assert.equal(before.exists, false);
    assert.equal(snap.get('createdBy'), user.uid);
    assert.equal(snap.get('imageUrl'), '');
    assert.equal((await fetch(docs + hidden.path)).status, 403);
    assert.equal((await fetch(docs + visible.path)).status, 404);
    const media = objects + encodeURIComponent(cover) + '?alt=media';
    assert.ok([401,403].includes((await fetch(media)).status));
    await hidden.update({description:'edited in private'});
    const event = {id:'hidden-' + id, params:{itemId:id}, data:snap};
    const start = messages.length;
    await handlers.notifyHiddenAnnouncement.run(event);
    await handlers.notifyHiddenAnnouncement.run(event);
    assert.equal(messages.length, start + Number(notify));
    if (notify) {
      assert.deepEqual(messages[start].notification, {title:'تنويه من المسجد',body:data.title});
      assert.deepEqual(messages[start].data, {type:'new_public_item',section:'1',kind:'announcements'});
    }
    await move(false);
    const after = await visible.get();
    assert.equal(after.get('description'), 'edited in private');
    assert.equal((await fetch(docs + visible.path)).status, 200);
    assert.equal((await fetch(media)).status, 200);
    await handlers.notifyNewAnnouncement.run({id:'show-' + id,params:{itemId:id},data:{before,after}});
    await move(true);
    await handlers.notifyHiddenAnnouncement.run({id:'hide-' + id,params:{itemId:id},data:await hidden.get()});
    assert.equal(messages.length, start + Number(notify));
    assert.equal((await fetch(docs + visible.path)).status, 404);
    assert.notEqual((await fetch(media)).status, 200);
    console.log('PASS private create, edit, cover access, notice, replay, reveal and hide; notify =', notify);
  }
}
run().catch(err => { console.error(err); process.exitCode = 1; })
  .finally(() => fx('firebase-admin/app').deleteApp(fx('firebase-admin/app').getApp()));
