'use strict';

// Called by the admin lifecycle suite after verifying all three local emulators.
const assert = require('node:assert/strict');
const {randomBytes, createHash} = require('node:crypto');

const {initializeAvailability, recountClosedProgram} = require('./recount-registration-seats.cjs');

async function testRegistrationPrivacy({db, call, token, apiRoot}) {
  assert.equal(new URL(apiRoot).hostname, '127.0.0.1');
  assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8080');
  const key = randomBytes(32).toString('hex');
  const other = randomBytes(32).toString('hex');
  const inbox = randomBytes(32).toString('hex');
  for (const [kind, parents] of [['Course','courses'],['Activity','activities']]) {
    const lower = kind.toLowerCase(), field = lower+'Id';
    const program = db.collection(parents).doc();
    const roster = db.collection(lower+'_registrations');
    const data = {[field]:program.id,fullName:'Synthetic Participant',
      phone:'0000000000',deviceKey:key,inboxKey:inbox};
    const submit = async input => {
      const name='registerFor'+kind;
      const response=await call(name,input);
      // The Windows emulator can forward HTTP over a named pipe, with no peer
      // IP. Verify that transport fails closed, then exercise the same real
      // callable handler against emulator Firestore with a loopback peer.
      if(response.status!==503 || !['Unable to verify request origin.',
        'Cannot verify request source.'].includes(response.body.error?.message)) return response;
      const factory=require('../functions/'+parents)['make'+kind+'Functions'];
      const handler=factory({db,requireAdmin:()=>assert.fail('public registration path')})[name];
      try {
        return {status:200,body:{result:await handler.run({data:input,rawRequest:{ip:'127.0.0.1'}})}};
      } catch(error) {
        if(!error.httpErrorCode) throw error;
        return {status:error.httpErrorCode.status,body:{error:{message:error.message}}};
      }
    };
    const lookup = async (deviceKey, inboxKey=inbox) => {
      const response = await call('my'+kind+'Registrations',{deviceKey,inboxKey});
      assert.equal(response.status,200);
      return response.body.result;
    };
    const inventory = db.collection(lower+'_counts').doc(program.id);
    const rosterForProgram = roster.where(field,'==',program.id);
    const rows = () => rosterForProgram.get();
    const counts = async (pending, accepted, rejected) => {
      assert.deepEqual((await inventory.get()).data(), {
        pendingCount:pending, acceptedCount:accepted, rejectedCount:rejected,
      });
    };
    const acceptedResponse = {status:200,body:{result:{status:'submitted'}}};
    const eraseAndRecount = async ref => {
      await program.update({isOpen:false});
      await ref.delete();
      await recountClosedProgram(db,lower,program.id);
      await program.update({isOpen:true});
    };
    const decide=(ref,decision,auth=token)=>call('decide'+kind+'Registration',
      {[field]:program.id,registrationId:ref.id,decision},auth);
    const fresh = () => randomBytes(32).toString('hex');
    const fixture = name => ({...data,fullName:name,deviceKey:fresh()});
    const initialFields={title:'',isOpen:true,registrationMode:'automatic',
      capacity:1,acceptedCount:1,pendingCount:0,rejectedCount:0};
    const sync=(deviceKey,fcmToken)=>call('sync'+kind+'DeviceToken',{deviceKey,fcmToken});
    await program.set(initialFields);
    try {
      if (kind === 'Activity') {
        // An old client can still send hideAtMs. Only the admin's visibility
        // switch controls the save, including edits to historical records.
        const payload = {activityId:program.id,title:'Manual visibility',kind:'trip',
          registrationMode:'approval',isOpen:true,isVisible:true,hideAtMs:1};
        assert.equal((await call('saveActivity',payload,token)).status,200);
        assert.equal((await program.get()).get('hideAt'),undefined);
        await program.update({hideAt:new Date(1)});
        for (const isVisible of [false,true]) {
          assert.equal((await call('saveActivity',{...payload,isVisible},token)).status,200);
          const saved = await program.get();
          assert.equal(saved.get('isVisible'),isVisible);
          assert.equal(saved.get('hideAt').toMillis(),1);
        }
        await program.set({...initialFields,hideAt:new Date(1)});
      }

      assert.ok((await submit(data)).status>=400,'missing visibility');
      await program.update({isVisible:false});
      assert.ok((await submit(data)).status>=400,'hidden program');
      await program.update({isVisible:true});
      assert.deepEqual(await submit(data),acceptedResponse);
      await counts(0,1,0);
      // A new identity and a replay receive precisely the same response, even full.
      assert.deepEqual(await submit({...data,deviceKey:other}),acceptedResponse);
      assert.deepEqual(await submit(fixture('Different Fixture')),acceptedResponse);
      const original=(await rows()).docs;
      assert.equal(original.length,1);
      const row=original[0].ref;
      assert.equal(original[0].get('status'),'accepted');
      assert.ok(original[0].get('inboxKeyHash'));
      const publicProgram=(await program.get()).data();
      assert.equal(publicProgram.isFull,true);
      assert.equal(publicProgram.isOpen,true);
      for(const name of ['pendingCount','acceptedCount','rejectedCount']) assert.ok(!(name in publicProgram));
      const mine=await lookup(key), foreign=await lookup(other);
      assert.equal(mine.registrations[0].status,'accepted');
      assert.deepEqual(foreign.registrations,[]);
      assert.ok(!('reference' in mine));
      assert.equal(mine.needsLegacyVerification,false);
      for(const path of [roster.id,roster.id+'/'+row.id,inventory.path,inventory.parent.id]) {
        assert.equal((await fetch(apiRoot+'/'+path)).status,403);
      }
      assert.equal((await fetch(apiRoot+'/'+inventory.path,{
        headers:{Authorization:'Bearer '+token}})).status,200,'verified staff can read live counts');
      for(const path of [row.path,inventory.path]){
        const response=await fetch(apiRoot+'/'+path,{method:'PATCH',
          headers:{'Content-Type':'application/json'},
          body:JSON.stringify({fields:{status:{stringValue:'accepted'}}})});
        assert.equal(response.status,403);
      }
      assert.equal((await call('manage'+kind+'Registration',{},token)).status,404);
      assert.equal((await call('my'+kind+'Registrations',{deviceKey:key})).status,400);
      assert.equal((await submit({...data,inboxKey:null})).status,400);
      await assert.rejects(recountClosedProgram(db,lower,program.id),/closed/);
      await program.update({isOpen:false});
      await row.delete();
      await recountClosedProgram(db,lower,program.id);
      await counts(0,0,0);
      await program.update({isOpen:true,registrationMode:'approval',title:'Updated program title'});
      assert.deepEqual(await submit(data),acceptedResponse);
      const assertInbox = async status => {
        const {registrations} = await lookup(key);
        assert.equal(registrations.length, 1);
        const [entry] = registrations;
        assert.equal(entry[lower+'Title'], 'Updated program title');
        assert.equal(entry.fullName, data.fullName);
        assert.equal(entry.status, status);
        for (const privateField of ['phone','deviceKeyHash','fcmToken']) {
          assert.ok(!(privateField in entry));
        }
        assert.deepEqual((await lookup(other)).registrations, []);
      };
      await assertInbox('pending');
      for (const status of ['accepted','rejected','accepted']) {
        assert.equal((await decide(row,status)).status,200);
        await assertInbox(status);
      }
      await eraseAndRecount(row);
      await counts(0,0,0);
      assert.deepEqual((await lookup(key)).registrations, []);

      const decideFrom = (ref,decision,expectedStatus) => call('decide'+kind+'Registration',{
        [field]:program.id,registrationId:ref.id,decision,expectedStatus
      },token);
      const manualArgs = {[field]:program.id,fullName:'Manual Participant',phone:''};
      const manualAdds = await Promise.all([1,2].map(() =>
        call('adminAdd'+kind+'Participant',manualArgs,token)));
      assert.deepEqual(manualAdds.map(r => r.status).sort(),[200,409]);
      const manual = (await rows()).docs[0];
      assert.equal(manual.get('status'),'accepted');
      assert.equal(manual.get('source'),'admin');
      // Accepted -> Rejected
      assert.equal(
        (await decideFrom(manual.ref, 'rejected', 'accepted')).status,
        200
      );
      assert.equal((await manual.ref.get()).get('status'), 'rejected');
      await counts(0, 0, 1);

      // Rejected -> Accepted
      assert.equal(
        (await decideFrom(manual.ref, 'accepted', 'rejected')).status,
        200
      );
      assert.equal((await manual.ref.get()).get('status'), 'accepted');
      await counts(0, 1, 0);
      await eraseAndRecount(manual.ref);
      await counts(0,0,0);

      // Concurrent distinct requests contend for the last seat. Retrying the
      // winner (including from another installation) must not change its owner.
      const contenders=['First Fixture','Second Fixture'].map(fixture);
      const race=await Promise.all(contenders.map(submit));
      race.forEach(result=>assert.deepEqual(result,acceptedResponse));
      await counts(1,0,0);
      let entries=(await rows()).docs;
      assert.equal(entries.length,1);
      const winner=entries[0].ref;
      assert.equal(entries[0].get('status'),'pending');
      const winnerKey=contenders.find(x=>x.fullName===entries[0].get('fullName')).deviceKey;
      assert.equal((await lookup(winnerKey)).registrations[0].status,'pending');
      assert.equal((await decide(winner,'accepted',null)).status,401);
      assert.equal((await decideFrom(winner,'accepted','pending')).status,200);
      assert.equal((await decideFrom(winner,'rejected','pending')).status,400);
      await counts(0,1,0);
      assert.equal((await decide(winner,'rejected')).status,200);
      await counts(0,0,1);
      assert.equal((await lookup(winnerKey)).registrations[0].status,'rejected');
      const replay=contenders.find(x=>x.deviceKey===winnerKey);
      assert.deepEqual(await submit({...replay,phone:'0500000001',deviceKey:fresh()}),acceptedResponse);
      assert.equal((await winner.get()).get('status'),'rejected');
      await counts(0,0,1);
      assert.equal((await call('adminAdd'+kind+'Participant',{
        [field]:program.id,fullName:replay.fullName,phone:'0500000002'
      },token)).status,409,'staff cannot reenroll a rejected name');
      const next=fixture('Family Participant');
      const twins=await Promise.all([submit(next),submit({...next,deviceKey:fresh()})]);
      twins.forEach(result=>assert.deepEqual(result,acceptedResponse));
      await counts(1,0,1);
      entries=(await rows()).docs;
      assert.equal(entries.length,2);
      const replacement=entries.find(doc=>doc.id!==winner.id).ref;
      assert.equal((await decide(winner,'accepted')).status,429,'full reaccept');
      const staffAdd=await call('adminAdd'+kind+'Participant',{
        [field]:program.id,fullName:'Staff Fixture'},token);
      assert.equal(staffAdd.status,429,'staff cannot overbook');
      await eraseAndRecount(replacement);
      await counts(0,0,1);
      assert.equal((await winner.get()).exists,true);
      assert.equal((await decide(winner,'accepted')).status,200);
      await counts(0,1,0);
      const removeApproved = () => decideFrom(winner,'remove','accepted');
      const removals=await Promise.all([removeApproved(),removeApproved()]);
      assert.equal(removals.filter(v=>v.body.result?.changed).length,1);
      assert.deepEqual((await lookup(winnerKey)).registrations,[]);
      assert.equal((await winner.get()).exists,false);
      assert.equal((await program.get()).get('isFull'),false);
      assert.equal((await call('adminAdd'+kind+'Participant',{
        [field]:program.id,fullName:replay.fullName},token)).status,409);
      await counts(0,0,0);
      assert.ok((await decide(winner,'accepted')).status>=400);

      for (const action of ['rejected','remove']) {
        const request=fixture('Pending '+action);
        assert.deepEqual(await submit(request),acceptedResponse);
        const pending=(await rows()).docs.find(doc=>doc.get('fullName')===request.fullName);
        assert.equal((await decideFrom(pending.ref,action,'pending')).body.result.changed,true);
        const result=await pending.ref.get();
        assert.equal(result.exists,action!=='remove');
        if(result.exists) assert.equal(result.get('status'),'rejected');
        await counts(0,0,action==='remove'?0:1);
        await eraseAndRecount(pending.ref);
        await counts(0,0,0);
      }
      const pendingFixture=fixture('Removal Fixture');
      assert.deepEqual(await submit(pendingFixture),acceptedResponse);
      const pending=(await rows()).docs.find(doc=>doc.get('status')==='pending');
      const transition=decision=>call('decide'+kind+'Registration',{
        [field]:program.id,registrationId:pending.id,decision,expectedStatus:'pending'
      },token);
      const concurrent=await Promise.all([transition('remove'),transition('accepted')]);
      assert.equal(concurrent.filter(v=>v.body.result?.changed).length,1);
      if ((await pending.ref.get()).get('status')==='accepted') {
        await counts(0,1,0);
        await decide(pending.ref,'remove');
      }
      await counts(0,0,0);
      await eraseAndRecount(pending.ref);
      await inventory.update({acceptedCount:7});
      await eraseAndRecount(winner);
      await counts(0,0,0);

      await program.update({capacity:null});
      const legacyName=roster.doc(fresh());
      await legacyName.set({[field]:program.id,fullName:'Legacy   Participant',status:'rejected'});
      assert.deepEqual(await submit(fixture('legacy participant')),acceptedResponse);
      assert.equal((await rows()).size,1,'legacy name matched regardless of phone');
      await legacyName.delete();
      await program.update({registrationNameVersion:1});
      await Promise.all([submit(fixture('نـور   أحمد')),submit({...fixture('نور أحمد'),phone:'0500000004'})]);
      assert.equal((await rows()).size,1,'concurrent canonical name has one row');
      const familyPhone=(await rows()).docs[0].get('phone');
      await submit({...fixture('Family Second'),phone:familyPhone});
      assert.equal((await rows()).size,2,'distinct names can share the same phone');
      const separate=db.collection(parents).doc();
      await separate.set({isOpen:true,isVisible:true,registrationMode:'approval',registrationNameVersion:1});
      await submit({...fixture('Family Second'),[field]:separate.id});
      assert.equal((await roster.where(field,'==',separate.id).get()).size,1,'same name on a different program');
      await separate.delete();
      await counts(2,0,0);
      for(const child of (await rows()).docs) await child.ref.delete();

      // Pre-upgrade occupied seats survive lazy initialization. Seed a previous
      // hour's requests to distinguish the active-seat cap from rate limiting.
      await inventory.delete();
      await program.update({capacity:null});
      const capKey=fresh(), allowance=kind==='Course'?8:10;
      const hash=createHash('sha256').update(
        (kind==='Course'?'course-device':'activity-installation')+'\0'+capKey).digest('hex');
      const seeds=[];
      const batch=db.batch();
      for(let i=0;i<allowance;i++){
        const ref=roster.doc(fresh());
        seeds.push(ref);
        batch.set(ref,{[field]:program.id,deviceKeyHash:hash,
          status:i%2?'accepted':'pending',createdAt:new Date(Date.now()-7200000)});
      }
      await batch.commit();
      const family={...data,deviceKey:capKey,fullName:'Current Fixture'};
      assert.deepEqual(await submit(family),acceptedResponse);
      assert.equal((await rows()).size,allowance,'prior-hour cap holds');
      await seeds[0].update({status:'withdrawn'});
      // A withdrawal recorded outside the callable wakes the counter worker.
      for(let i=0;i<240;i++){
        if((await inventory.get()).get('pendingCount')===allowance/2-1) break;
        await new Promise(resolve=>setTimeout(resolve,250));
      }
      await counts(allowance/2-1,allowance/2,0);
      assert.deepEqual(await submit(family),acceptedResponse);
      await counts(allowance/2,allowance/2,0);
      for (let i=2;i<allowance;i++) assert.deepEqual(await submit(family),acceptedResponse);
      assert.equal((await submit(family)).status,429,'hourly limit still applies');
      // No synthetic token may reach FCM: seed terminal sent state or pending.
      const pageBatch=db.batch();
      for(const ref of seeds) pageBatch.delete(ref);
      const pagedKey=fresh();
      const pageHash=createHash('sha256').update(
        (kind==='Course'?'course-device':'activity-installation')+'\0'+pagedKey).digest('hex');
      const inboxHash=createHash('sha256').update('registration-inbox-v1\0'+inbox).digest('hex');
      for(let i=0;i<106;i++)pageBatch.set(roster.doc(fresh()),
        {[field]:program.id,deviceKeyHash:pageHash,...(i<105?{inboxKeyHash:inboxHash}:{deviceVerified:true}),
          fullName:'Paged participant '+i,status:'accepted',decidedBy:'automatic',notificationState:'sent'});
      await pageBatch.commit();
      const testToken='local-only-token-for-already-completed-records';
      assert.deepEqual((await sync(pagedKey,testToken)).body.result,{synced:true});
      assert.deepEqual((await sync(fresh(),testToken)).body.result,{synced:true});
      const synced=await roster.where('deviceKeyHash','==',pageHash).get();
      assert.equal(synced.size,106);
      assert.ok(synced.docs.every(doc=>doc.get('fcmToken')===testToken));
      let cursor=null,listed=0;
      const seen = new Set();
      do {
        const response=await call('my'+kind+'Registrations',{deviceKey:pagedKey,inboxKey:inbox,cursor});
        assert.equal(response.status,200);
        listed+=response.body.result.registrations.length;
        for (const item of response.body.result.registrations) seen.add(item.fullName);
        cursor=response.body.result.nextCursor;
      } while(cursor);
      assert.equal(listed,105);
      assert.equal(seen.size,105);
      assert.ok(!seen.has('Paged participant 105'));
      const device = fresh(), proof = fresh(), foreignProof = fresh();
      const secureLookup = () => lookup(device,proof);
      const first = {...data,deviceKey:device,inboxKey:proof,fullName:'Secure First'};
      assert.equal((await submit({...first,inboxKey:'invalid'})).status,400);
      assert.deepEqual(await submit(first),acceptedResponse);
      assert.deepEqual(await submit(first),acceptedResponse);
      const firstPage = await secureLookup();
      assert.ok(!('reference' in firstPage));
      assert.equal(firstPage.registrations.length,1);
      const [entry] = firstPage.registrations;
      assert.equal(entry.fullName,first.fullName);
      assert.equal(entry[lower+'Title'],'Updated program title');
      assert.equal(entry.status,'pending');
      assert.ok(!('deviceVerified' in entry));
      assert.equal(entry.installationAccess,true);
      for (const privateField of ['phone','deviceKey','inboxKey','inboxKeyHash','deviceKeyHash','fcmToken']) {
        assert.ok(!(privateField in entry));
      }
      const secureDoc=(await rows()).docs.find(doc=>doc.get('fullName')===first.fullName);
      assert.equal(secureDoc.get('inboxKeyHash'),createHash('sha256')
        .update('registration-inbox-v1\0'+proof).digest('hex'));
      assert.ok(!JSON.stringify(secureDoc.data()).includes(proof));
      assert.equal((await fetch(apiRoot+'/'+secureDoc.ref.path)).status,403);
      await program.update({registrationMode:'automatic'});
      await submit({...first,fullName:'Secure Second'});
      const familyInbox = (await secureLookup()).registrations;
      assert.equal(familyInbox.length,2);
      assert.equal(familyInbox.find(item=>item.fullName==='Secure Second').status,'accepted');
      for(const status of ['accepted','rejected','accepted']) {
        assert.equal((await decide(secureDoc.ref,status)).status,200);
        assert.equal((await secureLookup()).registrations.find(item=>item.fullName===first.fullName).status,status);
      }
      assert.deepEqual(await submit({...first,deviceKey:other,inboxKey:foreignProof}),acceptedResponse);
      for(const [id,secret] of [[device,foreignProof],[other,proof],[other,foreignProof]]) {
        assert.deepEqual((await lookup(id,secret)).registrations,[]);
      }
      // Reconcile partial out-of-band changes without affecting another program.
      const closed = db.collection(parents).doc();
      const config = {[field]:closed.id,title:'Seat test',kind:'trip',isOpen:true,
        registrationMode:'approval',isVisible:true,capacity:3};
      await closed.set(config);
      const freshDevice=fresh();
      for(const fullName of ['One','Two','Three']) {
        assert.deepEqual(await submit({...data,[field]:closed.id,fullName,deviceKey:freshDevice}),acceptedResponse);
      }
      assert.equal((await call('save'+kind,{...config,capacity:2},token)).status,400);
      const children=(await roster.where(field,'==',closed.id).get()).docs;
      assert.equal(children.length,3);
      await closed.update({isOpen:false});
      await children[0].ref.update({status:'cancelled'});
      await children[1].ref.delete();
      const repaired=await recountClosedProgram(db,lower,closed.id);
      assert.deepEqual(repaired,{pendingCount:1,acceptedCount:0,rejectedCount:0});
      assert.deepEqual(await recountClosedProgram(db,lower,closed.id),repaired);
      assert.equal((await secureLookup()).registrations.length,2);
      await closed.delete();
      assert.deepEqual((await lookup(freshDevice)).registrations,[]);
      assert.equal((await secureLookup()).registrations.length,2);
      console.log('PASS '+kind+': immediate private inbox for multiple participants, decision reversals, restart credentials, no cross-device claim or duplicate transfer');
      console.log('PASS '+kind+': immediate pending/automatic seats, concurrent admission, duplicates, full, decisions, seat release, privacy, legacy records, active cap, rate limit and pagination');
    } finally {
      const items=await rows();
      const batch=db.batch();
      items.docs.forEach(doc=>batch.delete(doc.ref));
      batch.delete(inventory);
      batch.delete(program);
      await batch.commit();
    }
  }
}
// Run with real emulator transactions and an intercepted FCM sender.
async function testRemovalDelivery({db, handlers, staff, messages}) {
  assert.equal(process.env.GCLOUD_PROJECT, 'demo-masjid-hidden');
  for (const type of ['course','activity','trip']) {
    const course = type === 'course';
    const kind = course ? 'course' : 'activity';
    const cap = course ? 'Course' : 'Activity';
    const parent = db.collection(course ? 'courses' : 'activities').doc();
    const counter = db.collection(kind+'_counts').doc(parent.id);
    const roster = db.collection(kind+'_registrations');
    const row = type === 'activity' ? roster.doc(randomBytes(32).toString('hex')) : roster.doc();
    await parent.set({capacity:1,isOpen:false,isVisible:true,kind:type,acceptedCount:4});
    await row.set({[kind+'Id']:parent.id,fullName:'Synthetic participant',phone:'0000000000',
      status:'accepted',deviceKeyHash:'private-test-hash',fcmToken:'private-test-token'});
    await initializeAvailability(db);
    const initial=await parent.get();
    assert.equal(initial.get('isFull'),true);
    assert.equal(initial.get('acceptedCount'),undefined);
    assert.equal((await counter.get()).get('acceptedCount'),1);
    const request={data:{[kind+'Id']:parent.id,registrationId:row.id,
      decision:'remove',expectedStatus:'accepted'}};
    const fn=handlers['decide'+cap+'Registration'];
    await assert.rejects(fn.run(request),{code:'unauthenticated'});
    await assert.rejects(fn.run({...request,auth:{uid:staff.uid,token:{}}}),{code:'permission-denied'});
    const before=await row.get();
    const decisions=await Promise.all([1,2].map(()=>fn.run({...request,auth:staff})));
    assert.equal(decisions.filter(d=>d.changed).length,1);
    assert.equal((await row.get()).exists,false);
    assert.equal((await parent.get()).get('isFull'),false);
    assert.equal((await parent.get()).get('isOpen'),false);
    assert.equal((await counter.get()).get('acceptedCount'),0);
    const outbox=counter.collection('removals').doc(row.id);
    const endpoint='http://'+process.env.FIRESTORE_EMULATOR_HOST+'/v1/projects/'+
      process.env.GCLOUD_PROJECT+'/databases/(default)/documents/';
    assert.equal((await fetch(endpoint+outbox.path)).status,403);
    const start=messages.length;
    const worker=handlers['notify'+cap+'ParticipantRemoval'];
    await worker.run({data:before});
    await worker.run({data:before});
    assert.equal(messages.length,start+1);
    assert.equal(messages[start].token,'private-test-token');
    const label={course:'الدورة',activity:'النشاط',trip:'الرحلة'}[type];
    assert.deepEqual(messages[start].notification,{title:'تحديث بشأن التسجيل',body:'لقد تم إخراجك من '+label+'.'});
    assert.deepEqual(messages[start].data,{type:'registration_update'});
    assert.equal((await outbox.get()).exists,false);
    const guards=await counter.collection('blockedNames').get();
    assert.equal(guards.size,1);
    assert.deepEqual(guards.docs[0].data(),{blocked:true});
    await handlers['delete'+cap].run({auth:staff,data:{[kind+'Id']:parent.id}});
    const cleanup=course?'cleanupDeletedCourseRegistrations':'cleanupDeletedActivityAssets';
    await handlers[cleanup].run({params:{[kind+'Id']:parent.id},data:initial});
    assert.equal((await guards.docs[0].ref.get()).exists,false);
    assert.equal((await counter.get()).exists,false);
  }
  console.log('PASS existing-program backfill, course/activity/trip removal, private delivery, replay and cascade cleanup');
}
module.exports={testRegistrationPrivacy,testRemovalDelivery};
