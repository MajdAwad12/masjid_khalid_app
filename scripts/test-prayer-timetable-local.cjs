'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {createRequire} = require('node:module');
const fx = createRequire(path.resolve(__dirname, '../functions/package.json'));
const project = 'demo-masjid-timetable';
const host = process.env.FIREBASE_STORAGE_EMULATOR_HOST;
assert.equal(process.env.GCLOUD_PROJECT, project);
assert.match(host || '', /^127\.0\.0\.1:\d+$/);
assert.match(process.env.FIREBASE_AUTH_EMULATOR_HOST || '', /^127\.0\.0\.1:\d+$/);

async function main() {
  const bucketName = project + '.appspot.com';
  const app = fx('firebase-admin/app').initializeApp({projectId: project, storageBucket: bucketName});
  const bucket = fx('firebase-admin/storage').getStorage(app).bucket();
  const csv = fs.readFileSync(path.resolve(__dirname, '../prayer_times_from_photos_MM-DD.csv'));
  const object = 'prayer-times/timetable.csv';
  const neighbor = 'prayer-times/private.csv';
  const base = 'http://' + host + '/v0/b/' + bucketName + '/o';
  const url = name => base + '/' + encodeURIComponent(name);
  const authResponse = await fetch('http://' + process.env.FIREBASE_AUTH_EMULATOR_HOST +
    '/identitytoolkit.googleapis.com/v1/accounts:signUp?key=emulator', {
    method: 'POST', headers: {'Content-Type':'application/json'}, body: '{"returnSecureToken":true}',
  });
  assert.equal(authResponse.status, 200);
  const {idToken} = await authResponse.json();
  assert.ok(idToken);
  try {
    await bucket.file(object).save(csv, {resumable:false, metadata:{contentType:'text/csv'}});
    await bucket.file(neighbor).save('private test fixture', {resumable:false});
    const generation = (await (await fetch(url(object))).json()).generation;
    assert.ok(generation);
    const read = await fetch(url(object) + '?alt=media');
    assert.equal(read.status, 200);
    assert.deepEqual(Buffer.from(await read.arrayBuffer()), csv);
    for (const headers of [{}, {Authorization:'Firebase ' + idToken}]) {
      assert.equal((await fetch(url(neighbor) + '?alt=media', {headers})).status, 403);
      assert.equal((await fetch(base + '?prefix=prayer-times%2F', {headers})).status, 403);
      for (const name of [object, 'prayer-times/new.csv']) {
        assert.equal((await fetch(base + '?name=' + encodeURIComponent(name), {
          method:'POST', headers:{...headers, 'Content-Type':'text/csv'}, body:csv,
        })).status, 403);
      }
      assert.equal((await fetch(url(object), {method:'DELETE', headers})).status, 403);
    }
    assert.equal((await (await fetch(url(object))).json()).generation, generation);
    console.log('PASS exact timetable and metadata readable; sibling reads, list and client writes denied.');
  } finally {
    await Promise.all([object, neighbor].map(name => bucket.file(name).delete({ignoreNotFound:true})));
    await fx('firebase-admin/app').deleteApp(app);
  }
}
main().catch(error => {console.error(error); process.exitCode = 1;});
