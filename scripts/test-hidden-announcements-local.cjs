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
let transientToken;
const original = Module._load;
Module._load = function(name, ...args) {
  if (name === 'firebase-admin/messaging') return {getMessaging: () => ({
    send: async message => {
      if (message.token === transientToken) {
        transientToken = undefined;
        throw Object.assign(new Error('temporary'), {code:'messaging/server-unavailable'});
      }
      messages.push(message);
      return 'local-fcm';
    },
  })};
  return original.call(this, name, ...args);
};
const handlers = fx('./index');
Module._load = original;
const {getFirestore, FieldValue} = fx('firebase-admin/firestore');
const db = getFirestore();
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
  const publicNews = db.collection('announcements').doc();
  const beforeCreate = await publicNews.get();
  await publicNews.set({
    title: 'محاضرة  يوم الجمعة', description: 'private description', isImportant: false,
    imageUrl: '', imagePath: '', pushTitleReviewed: true,
    createdBy: user.uid, publishedAt: FieldValue.serverTimestamp(),
  });
  const published = await publicNews.get();
  const createEvent = {id: 'publish-' + publicNews.id, params: {itemId: publicNews.id},
    data: {before: beforeCreate, after: published}};
  await handlers.notifyNewAnnouncement.run(createEvent);
  await handlers.notifyNewAnnouncement.run(createEvent);
  await publicNews.update({description: 'edited'});
  await handlers.notifyNewAnnouncement.run({...createEvent, id: 'edit-' + publicNews.id,
    data: {before: published, after: await publicNews.get()}});
  assert.equal((await fetch(docs + publicNews.path)).status, 200);
  assert.equal(messages.length, 1);
  assert.deepEqual(messages[0].notification, {
    title: 'إعلان جديد من المسجد:', body: published.get('title'),
  });
  assert.deepEqual(messages[0].data, {type: 'new_public_item', section: '1', kind: 'announcements'});
  console.log('PASS visible creation sends the exact saved title once across replay and edit');

  for (const [notify, reviewed] of [[true, false], [true, true], [false, false]]) {
    const hidden = db.collection('hidden_announcements').doc();
    const id = hidden.id;
    const visible = db.doc('announcements/' + id);
    const cover = 'announcements/' + id + '/images/test.png';
    await bucket.file(cover).save(Buffer.from('fixture'), {metadata: {contentType: 'image/png'}});
    const title = 'مجلس  التجويد';
    const data = {id, title, description:'private description', imagePath:cover,
      ...(reviewed ? {reviewedPushTitle:title} : {}), sendNotification:notify, isImportant:false};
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
    assert.equal(messages.length, start + 1);
    assert.deepEqual(messages[start].notification, {
      title:'إعلان جديد من المسجد:',body:reviewed ? data.title : 'افتح التطبيق للاطلاع على التفاصيل.',
    });
    assert.deepEqual(messages[start].data, {type:'new_public_item',section:'1',kind:'announcements'});
    await move(false);
    const after = await visible.get();
    assert.equal(after.get('description'), 'edited in private');
    assert.equal((await fetch(docs + visible.path)).status, 200);
    assert.equal((await fetch(media)).status, 200);
    await handlers.notifyNewAnnouncement.run({id:'show-' + id,params:{itemId:id},data:{before,after}});
    await move(true);
    await handlers.notifyHiddenAnnouncement.run({id:'hide-' + id,params:{itemId:id},data:await hidden.get()});
    assert.equal(messages.length, start + 1);
    assert.equal((await fetch(docs + visible.path)).status, 404);
    assert.notEqual((await fetch(media)).status, 200);
    console.log('PASS private create, edit, cover access, notice, replay, reveal and hide', {notify, reviewed});
  }
  // Move a freshly created public item before Firebase delivers either event.
  const late = db.collection('announcements').doc();
  const absent = await late.get();
  await late.set({...published.data(), publishedAt:FieldValue.serverTimestamp()});
  const atCreation = await late.get();
  await handlers.setAnnouncementHidden.run({auth:staff,data:{id:late.id,hidden:true}});
  const hiddenCopy = await db.doc('hidden_announcements/'+late.id).get();
  const start = messages.length;
  const delayed = {id:'original',params:{itemId:late.id},data:{before:absent,after:atCreation}};
  await Promise.all([handlers.notifyNewAnnouncement.run(delayed),
    handlers.notifyHiddenAnnouncement.run({id:'move',params:{itemId:late.id},data:hiddenCopy})]);
  await handlers.notifyNewAnnouncement.run(delayed);
  assert.equal(messages.length, start+1);
  assert.deepEqual(messages[start].notification,
    {title:'إعلان جديد من المسجد:',body:atCreation.get('title')});
  assert.equal((await fetch(docs+hiddenCopy.ref.path)).status,403);

  const installs=db.collection('security_public_installations');
  const device=(await installs.doc('test').get()).data();
  await installs.doc('second').set({...device,token:'second-device'});
  await installs.doc('publisher').set({...device,ownerUid:user.uid,token:'publisher'});
  const request={requestId:'a'.repeat(32),description:'  لقاء  مساء اليوم\nفي المسجد  '};
  const send=(actor,data=request)=>handlers.sendPublicReminder.run({auth:actor,data});
  const collections=async()=>(await db.listCollections()).map(c=>c.id).sort();
  const content=async()=>Promise.all(['announcements','hidden_announcements'].map(async name=>
    (await db.collection(name).get()).docs.map(d=>[d.id,d.data()])));
  const beforeContent=await content(), beforeCollections=await collections();
  const beforeSend=messages.length;
  await assert.rejects(send(null),{code:'unauthenticated'});
  await assert.rejects(send({uid:user.uid,token:{}}),{code:'permission-denied'});
  await db.doc('users/'+user.uid).update({role:'user'});
  await assert.rejects(send(staff),{code:'permission-denied'});
  await db.doc('users/'+user.uid).update({role:'admin'});
  for(const description of [' \n ','ع'.repeat(1800),'اتصل على ٠٥٠١٢٣٤٥٦٧']) {
    await assert.rejects(send(staff,{...request,description}),{code:'invalid-argument'});
  }
  assert.equal(messages.length,beforeSend);
  transientToken='second-device';
  assert.deepEqual(await send(staff),{sent:2,unsuccessful:0});
  assert.deepEqual(await send(staff),{sent:2,unsuccessful:0});
  await assert.rejects(send(staff,{...request,description:'نص مختلف'}),{code:'failed-precondition'});
  const reminders=messages.slice(beforeSend);
  assert.deepEqual(reminders.map(m=>m.token).sort(),['emulator-only','second-device']);
  for(const m of reminders) {
    assert.deepEqual(m.notification,{title:'تذكير:',body:request.description});
    assert.deepEqual(m.data,{type:'public_reminder'});
  }
  assert.deepEqual(await collections(),beforeCollections);
  assert.deepEqual(await content(),beforeContent);
  const ledger=(await db.collection('security_public_notification_deliveries').get()).docs
    .filter(d=>d.id.startsWith('reminder_'));
  assert.equal(ledger.length,1);
  assert.deepEqual(Object.keys(ledger[0].data()).sort(),['cursor','cutoff','fingerprint','state']);
  for(const recipient of (await ledger[0].ref.collection('recipients').get()).docs) {
    assert.deepEqual(Object.keys(recipient.data()).sort(),['attempts','started','state']);
  }
  console.log('PASS reminder authorization, validation, exact payload, exclusion, retry and replay; content lists unchanged and receipts contain no text');
  await require('./test-registration-privacy-local.cjs').testRemovalDelivery({db,handlers,staff,messages});
}
run().catch(err => { console.error(err); process.exitCode = 1; })
  .finally(() => fx('firebase-admin/app').deleteApp(fx('firebase-admin/app').getApp()));
