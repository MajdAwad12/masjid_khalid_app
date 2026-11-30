"use strict";

// Local-only admin lifecycle integration test. SAFETY: aborts before writes
// unless Firebase Auth / Firestore / Functions emulators all respond on localhost.
// The public app has no registered user accounts.
const assert = require('node:assert/strict');
const path = require('node:path');
const {createRequire} = require('node:module');
const ROOT = path.resolve(__dirname, '..');
const requireFx = createRequire(path.join(ROOT, 'functions', 'package.json'));
const HOST = '127.0.0.1';
const PROJECT = process.env.GCLOUD_PROJECT || "masjid-khalid-app";
process.env.FIREBASE_AUTH_EMULATOR_HOST = `${HOST}:9099`;
process.env.FIRESTORE_EMULATOR_HOST = `${HOST}:8080`;
process.env.GCLOUD_PROJECT = PROJECT;
process.env.GOOGLE_CLOUD_PROJECT = PROJECT;
const {initializeApp} = requireFx('firebase-admin/app');
const {getAuth} = requireFx('firebase-admin/auth');
const {getFirestore, FieldValue} = requireFx('firebase-admin/firestore');
const BASE = `http://${HOST}:5001/${PROJECT}/us-central1`;
const AUTH_URL = `http://${HOST}:9099/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=emulator-key`;
const FIRESTORE_URL = `http://${HOST}:8080/v1/projects/${PROJECT}/databases/(default)/documents/users`;
const check = (ok, label) => { assert.ok(ok, label); console.log(`PASS: ${label}`); };
const json = async (resp) => resp.json().catch(() => ({}));
async function login(email, password) {
  const resp = await fetch(AUTH_URL, {
    method: 'POST', headers: {'Content-Type':'application/json'},
    body: JSON.stringify({email, password, returnSecureToken: true}),
  });
  const body = await json(resp);
  assert.ok(resp.ok && body.idToken, `Emulator login failed ${JSON.stringify(body)}`);
  return body.idToken;
}
async function call(name, data, token) {
  const headers = {'Content-Type':'application/json'};
  if (token) headers.Authorization = `Bearer ${token}`;
  const resp = await fetch(`${BASE}/${name}`, {
    method:'POST', headers, body:JSON.stringify({data}),
  });
  return {status:resp.status, body:await json(resp)};
}
async function listUsers(token) {
  const resp = await fetch(FIRESTORE_URL, {headers:{Authorization:`Bearer ${token}`}});
  return {status:resp.status, body:await json(resp)};
}
async function emulatorsReady() {
  const resp = await fetch(`http://${HOST}:4400/emulators`);
  assert.equal(resp.status, 200, 'Firebase local emulator hub missing');
  const available = await json(resp);
  for (const name of ['auth','functions','firestore']) check(Boolean(available[name]), `${name} emulator running`);
}
async function main() {
  await emulatorsReady();
  initializeApp({projectId:PROJECT});
  const auth=getAuth(), db=getFirestore();
  const stamp=`${Date.now()}_${Math.random().toString(36).slice(2,7)}`;
  const baseEmail=`qa_${stamp}@accounts.masjid-khalid.example`;
  const firstPass='LocalTestPassword#123';
  const created=[];
  try {
    const admin=await auth.createUser({email:baseEmail, password:firstPass});
    created.push(admin.uid);
    await auth.setCustomUserClaims(admin.uid,{admin:true});
    await db.collection('users').doc(admin.uid).set({
      username:`qa_${stamp}`.slice(0,20),role:'admin',
      createdAt:FieldValue.serverTimestamp(),
    });
    const token=await login(baseEmail,firstPass);
    check((await listUsers(token)).status===200,'active administrator may list users');
    if (process.argv.includes('--registrations-only')) {
      await require('./test-registration-privacy-local.cjs').testRegistrationPrivacy({
        db, call, token, apiRoot: `http://${HOST}:8080/v1/projects/${PROJECT}/databases/(default)/documents`,
      });
      return;
    }
    for (const [region, name] of [
      ['us-central1', 'deleteExpiredAnnouncements'],
      ['me-west1', 'autoHideActivities'],
    ]) {
      const url = 'http://' + HOST + ':5001/' + PROJECT + '/' + region + '/' + name;
      const response = await fetch(url, {method:'OPTIONS'});
      assert.equal(response.status,404,name + ' must be absent from Functions discovery');
    }
    const news = db.collection('announcements').doc();
    const hidden = db.collection('hidden_announcements').doc(news.id);
    const storageHost=process.env.FIREBASE_STORAGE_EMULATOR_HOST;
    if(storageHost) assert.match(storageHost,/^(localhost|127\.0\.0\.1):[0-9]+$/);
    let cover, objectUrl;
    const oldDownloadToken=require('node:crypto').randomUUID();
    try {
      await news.set({title:'عنوان فقط',createdBy:admin.uid,publishedAt:new Date()});
      const move=(value,auth=token)=>call('setAnnouncementHidden',{id:news.id,hidden:value},auth);
      assert.ok((await move(true,null)).status>=400);
      if(storageHost){
        const bucket=requireFx('firebase-admin/storage').getStorage().bucket(PROJECT+'.appspot.com');
        cover=bucket.file('announcements/'+news.id+'/images/fixture.png');
        await cover.save(Buffer.from('local image fixture'),{metadata:{contentType:'image/png',
          metadata:{firebaseStorageDownloadTokens:oldDownloadToken}}});
        objectUrl='http://'+storageHost+'/v0/b/'+bucket.name+'/o/'+encodeURIComponent(cover.name)+'?alt=media';
        await news.update({imagePath:cover.name,imageUrl:objectUrl.replace(
          'http://'+storageHost,'https://firebasestorage.googleapis.com')+'&token='+oldDownloadToken});
        assert.equal((await fetch(objectUrl+'&token='+oldDownloadToken)).status,200);
      }
      assert.equal((await move(true)).status,200);
      if(cover){
        assert.ok([401,403,404].includes((await fetch(objectUrl+'&token='+oldDownloadToken)).status),'old URL revoked');
        assert.equal((await cover.exists())[0],false);
        const path=(await hidden.get()).get('imagePath');
        assert.notEqual(path,cover.name);
        cover=cover.bucket.file(path);
        objectUrl='http://'+storageHost+'/v0/b/'+cover.bucket.name+'/o/'+encodeURIComponent(path)+'?alt=media';
        assert.ok([401,403].includes((await fetch(objectUrl)).status),'hidden cover access denied');
        assert.equal((await fetch(objectUrl,{headers:{Authorization:'Bearer '+token}})).status,200,
          'verified admin may view the private cover');
        const staleDelete=await fetch(objectUrl.split('?')[0],{
          method:'DELETE',headers:{Authorization:'Bearer '+token}
        });
        assert.equal(staleDelete.status,403,'stale client deletion preserves hidden cover');
        const [metadata]=await cover.getMetadata();
        assert.notEqual(metadata.metadata.firebaseStorageDownloadTokens,oldDownloadToken);
      }
      assert.equal((await news.get()).exists,false);
      assert.equal((await hidden.get()).get('title'),'عنوان فقط');
      await hidden.update({title:'عنوان معدل',expiresAt:new Date(1)});
      assert.equal((await move(false)).status,200);
      assert.equal((await news.get()).get('expiresAt').toMillis(),1);
      assert.equal((await news.get()).get('restoredFromHidden'),true);
      assert.equal((await news.get()).get('title'),'عنوان معدل');
      if(cover) {
        assert.equal((await fetch(objectUrl)).status,200);
        console.log('PASS: hidden cover URL revocation, Storage rules and restoration');
      }
      console.log('PASS: manual hide, edit and silent restoration preserve a past legacy timestamp');
    } finally {await Promise.all([news.delete(),hidden.delete()]);
      if(cover) await cover.delete({ignoreNotFound:true});
    }
    if (storageHost) {
      const bucket = requireFx('firebase-admin/storage').getStorage().bucket(PROJECT+'.appspot.com');
      await require('./test-announcement-covers-local.cjs').testAnnouncementCovers({
        db, bucket, host: storageHost, call, token, uid: admin.uid,
      });
    }
    const key = require('node:crypto').randomBytes(32).toString('hex');
    const deviceToken = 'local-only-'+key;
    const publicId = require('node:crypto').createHash('sha256').update('publication:'+key).digest('hex');
    const installation = db.collection('security_public_installations').doc(publicId);
    const sync = (data,auth)=>call('syncPublicInstallation',{deviceKey:key,...data},auth);
    try {
      check((await sync({token:deviceToken,ownerUid:admin.uid})).status===200,'guest enrolls without an account');
      assert.equal((await installation.get()).get('ownerUid'),null);
      check((await sync({bindPublisher:true},token)).status===200,'publisher binds existing device');
      assert.equal((await installation.get()).get('ownerUid'),admin.uid);
      await sync({token:deviceToken});
      assert.equal((await installation.get()).get('ownerUid'),null);
    } finally {await sync({token:null});}
    check(!(await installation.get()).exists,'opt-out removes public subscription');
    if (storageHost && PROJECT.startsWith('demo-')) {
      const bucket=requireFx('firebase-admin/storage').getStorage().bucket(PROJECT+'.appspot.com');
      await require('./test-course-images-local.cjs')({db, bucket, host: storageHost, call, token});
      const upload = path => fetch('http://'+storageHost+'/v0/b/'+bucket.name+
        '/o?name='+encodeURIComponent(path), {method:'POST', headers:{
          Authorization:'Firebase '+token,'Content-Type':'image/png'}, body:Buffer.from('test')});
      for(const [kind,collection] of [['course','courses'],['activity','activities']]) {
        const parent=db.collection(collection).doc(), id=parent.id;
        const other=db.collection(collection).doc();
        const roster=db.collection(kind+'_registrations');
        const row=roster.doc(), neighbor=roster.doc();
        const counts=db.collection(kind+'_counts').doc(id);
        const ledger=db.collection('security_public_notification_deliveries').doc(collection+'_'+id);
        const nested=[row.collection('audit').doc('entry'),parent.collection('old').doc('empty')
          .collection('nested').doc('entry'),counts.collection('old').doc('entry'),
          ledger.collection('recipients').doc('entry')];
        const prefix=collection+'/'+id+'/images/';
        const image=bucket.file(prefix+'original.png'), stale=bucket.file(prefix+'unreferenced.png');
        const keep=bucket.file(collection+'/'+other.id+'/images/original.png');
        await Promise.all([parent.set({test:true}),row.set({[kind+'Id']:id}),
          neighbor.set({[kind+'Id']:other.id}),...nested.map(ref=>ref.set({test:true})),
          ...[image,stale,keep].map(file=>file.save('fixture',{resumable:false}))]);
        const name=kind==='course'?'deleteCourse':'deleteActivity';
        assert.ok((await call(name,{[kind+'Id']:id})).status>=400);
        if(kind==='activity') assert.ok((await upload(prefix+'newimage.png')).ok);
        assert.equal((await call(name,{[kind+'Id']:id},token)).status,200);
        const deadline=Date.now()+90000;
        for (;;) {
          const docs=await db.getAll(parent,row,counts,ledger,...nested);
          const [files]=await bucket.getFiles({prefix});
          if(docs.every(snap=>!snap.exists)&&!files.length) break;
          assert.ok(Date.now()<deadline,'cascade completion: '+kind+' remaining docs '+
            docs.filter(d=>d.exists).map(d=>d.ref.path)+' images '+files.length);
          await new Promise(resolve=>setTimeout(resolve,400));
        }
        assert.ok((await neighbor.get()).exists && (await keep.exists())[0]);
        if(kind==='activity') {
          assert.equal((await upload(prefix+'lateimage.png')).status,403);
          assert.equal((await call('saveActivity',{activityId:id,title:'stale edit',kind:'trip',
            registrationMode:'approval',isOpen:true,isVisible:true},token)).status,404);
        }
        await neighbor.delete(); await keep.delete();
        console.log('PASS recursive '+kind+' cleanup, scoped images and neighboring data');
      }
    }
    await require('./test-registration-privacy-local.cjs').testRegistrationPrivacy({
      db, call, token, apiRoot: `http://${HOST}:8080/v1/projects/${PROJECT}/databases/(default)/documents`,
    });
    check((await call('createAdminAccount',{username:`a${stamp}`.slice(0,20),password:firstPass})).status>=400,
      'unauthenticated cannot create admin');
    const username=`q${stamp.replace(/[^a-z0-9_]/g,'')}`.slice(0,20);
    const createdResult=await call('createAdminAccount',{username,password:firstPass},token);
    check(createdResult.status===200 && createdResult.body.result?.success===true,'admin creates another admin');
    const uid=createdResult.body.result.uid;
    created.push(uid);
    const second=await auth.getUser(uid);
    check(second.customClaims?.admin===true,'new admin has custom claim');
    check((await db.collection('users').doc(uid).get()).data()?.role==='admin','new admin has role profile');
    const secondToken=await login(`${username}@accounts.masjid-khalid.example`,firstPass);
    check((await listUsers(secondToken)).status===200,'new admin can read users');
    const retiredRole=await call('changeUserRole',{targetUid:uid,role:'user'},token);
    check(retiredRole.status>=400,'retired public role management forbidden');
    const retiredReset=await call('resetUserPassword',{targetUid:uid,newPassword:'N3wPassword#123',identityVerified:true},token);
    check(retiredReset.status>=400,'retired public reset management forbidden');
    const deactivated=await call('deactivateAdminAccount',{targetUid:uid},token);
    check(deactivated.status===200 && deactivated.body.result?.success===true,'admin deactivates another admin');
    check((await auth.getUser(uid)).disabled===true,'deactivated admin is disabled in Auth');
    check((await db.collection('users').doc(uid).get()).data()?.role==='disabled','deactivated admin profile is disabled');
    check((await listUsers(secondToken)).status>=400,'stale token cannot list users after role revocation');
    check((await call('cleanupUnreferencedAnnouncementCover',
      {id:'fixture',path:'announcements/fixture/images/old.png'},secondToken)).status===403,
    'revoked administrator cannot request cover cleanup');
    for (const kind of ['Course','Activity']) {
      const stale = await call('decide'+kind+'Registration',{decision:'accepted'},secondToken);
      check(stale.status===403,'revoked staff cannot manage '+kind+' registrations');
    }
    check((await listUsers(token)).status===200,'remaining admin retains access');
    const recovery = db.collection('security_admin_recovery_emails').doc(admin.uid);
    const owner = db.collection('security_admin_recovery_email_owners').doc(stamp);
    await recovery.set({email: baseEmail});
    await owner.set({uid: admin.uid});
    const deviceRecord=db.collection('security_public_installations').doc(stamp);
    const tokenOwner=db.collection('security_public_token_owners').doc(stamp);
    await deviceRecord.set({ownerUid:admin.uid,tokenId:stamp});
    await tokenOwner.set({installation:stamp});
    const deletion = await call('deleteOwnAdminAccount', {}, token);
    check(deletion.status === 200, 'administrator requests their own erasure');
    check(!(await db.collection('users').doc(admin.uid).get()).exists, 'access removed immediately');
    for (let attempt = 0; attempt < 60 && (await owner.get()).exists; attempt++) {
      await new Promise(resolve => setTimeout(resolve, 500));
    }
    check(!(await owner.get()).exists && !(await recovery.get()).exists, 'recovery data erased');
    check(!(await deviceRecord.get()).exists && !(await tokenOwner.get()).exists,
      'administrator publication subscription and token mapping erased');
    await assert.rejects(auth.getUser(admin.uid), {code:'auth/user-not-found'});
    check((await auth.getUser(uid)).disabled, 'another account survives erasure');
    console.log('ALL CURRENT ADMIN EMULATOR TESTS PASSED');
  } finally {
    for (const uid of created) {
      await db.collection('users').doc(uid).delete().catch(()=>{});
      await auth.deleteUser(uid).catch(()=>{});
    }
    // Remove local admin-management lock if left behind by a failed test.
    await db.collection('security_admin_management').doc('disable_lock').delete().catch(()=>{});
    console.log('Local QA accounts cleaned up.');
  }
}
main().catch(err=>{console.error('LOCAL ADMIN EMULATOR TEST FAILED:',err);process.exitCode=1;});
