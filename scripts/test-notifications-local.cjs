'use strict';
// No Firebase credentials or real network calls. Runs against in-memory mocks.
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const path = require('node:path');
const Module = require('node:module');
const root = path.join(__dirname, '..', 'functions');
const originalLoad = Module._load;
const delivered = [];
let failNext = null;
let duringSend = null;
class HttpsError extends Error {constructor(code, message){super(message);this.code=code;}}
class Timestamp {constructor(ms){this.ms=ms;}toMillis(){return this.ms;}isEqual(other){return other?.ms===this.ms;}static fromMillis(ms){return new Timestamp(ms);}}
const mocks = {
  'firebase-functions/v2/https': {onCall:(opts,handle)=>({opts,handle}),HttpsError},
  'firebase-functions/v2/firestore': {
    onDocumentCreated:(opts,handle)=>({opts,handle}),
    onDocumentUpdated:(opts,handle)=>({opts,handle}),
    onDocumentDeleted:(opts,handle)=>({opts,handle}),
    onDocumentWritten:(opts,handle)=>({opts,handle}),
  },
  'firebase-admin/firestore': {FieldPath:{documentId:()=>'__name__'},FieldValue:{serverTimestamp:()=>({time:'now'})},Timestamp},
  'firebase-admin/messaging': {getMessaging:()=>({send:async(msg)=>{
    if(duringSend){const action=duringSend;duringSend=null;await action();}
    if(failNext){const err=new Error('simulated transport');err.code=failNext;failNext=null;throw err;}
    delivered.push(msg);return `fake-message-${delivered.length}`;
  }})},
  './deletion_cleanup': {cleanupDeletedProgram:async()=>0},
  'firebase-admin/storage': {getStorage:()=>({bucket:()=>({})})},
  'firebase-functions/logger': {info:()=>{},error:()=>{},warn:()=>{}},
};
Module._load=function(name,parent,isMain){if(mocks[name])return mocks[name];return originalLoad.apply(this,arguments);};
const courses = require(path.join(root,'courses.js'));
const activities = require(path.join(root,'activities.js'));
const homework = require(path.join(root,'homework.js'));
const publicPush = require(path.join(root,'public_notifications.js'));
Module._load=originalLoad;

class Database {
  constructor(){this.tables = new Map();}
  table(name){if(!this.tables.has(name))this.tables.set(name,new Map());return this.tables.get(name);}
  ref(name,id){return {id, name, parent:{id:name.split('/').at(-1)}, firestore:this, db:this, collection:child=>this.collection(name+"/"+id+"/"+child), get:async()=>this.snapshot(name,id), delete:async()=>this.table(name).delete(id), update:async(data)=>{Object.assign(this.table(name).get(id),data);}};}
  snapshot(name,id){const value=this.table(name).get(id);return {
    exists:value!==undefined,id,ref:this.ref(name,id),get:(key)=>value?.[key],
    data:()=>value?{...value}:undefined,
  };}
  collection(name){
    const filters=[];
    let cursor='', size=Infinity;
    const query={
      doc:id=>this.ref(name,id),
      where(field,op,value){assert.equal(op,'==');filters.push([field,value]);return query;},
      select(){return query;},
      orderBy(){return query;},
      startAfter(id){cursor=id;return query;},
      limit(n){size=n;return query;},
      get:async()=>({docs:[...this.table(name)].sort(([a],[b])=>a.localeCompare(b))
        .filter(([id,row])=>id>cursor&&filters.every(([f,v])=>row[f]===v))
        .slice(0,size).map(([id])=>this.snapshot(name,id))}),
    };
    return query;
  }
  batch(){const actions=[];return {update:(ref,values)=>actions.push([ref,values]),
    commit:async()=>{for(const [ref,values] of actions)Object.assign(this.table(ref.name).get(ref.id),values);}};}
  async runTransaction(fn){const tx={
    get:async(ref)=>ref.name ? this.snapshot(ref.name,ref.id) : ref.get(),
    update:(ref,values)=>Object.assign(this.table(ref.name).get(ref.id),values),
    delete:ref=>this.table(ref.name).delete(ref.id),
    set:(ref,values)=>this.table(ref.name).set(ref.id,{...values}),
    create:(ref,values)=>this.table(ref.name).set(ref.id,{...values}),
  };return fn(tx);}
}

async function testDecisionRecovery(kind){
  const db = new Database();
  const deviceKey='a'.repeat(64);
  const token='FCM_TOKEN_'+'T'.repeat(40);
  const oldToken='OLD_TOKEN_'+'X'.repeat(40);
  const hash=(s)=>crypto.createHash('sha256').update(s).digest('hex');
  const isCourse=kind==='course';
  const accepted={title:'قبول طلب التسجيل',body:isCourse?
    'تم قبول طلب تسجيلك في دورة.':'تم قبول طلب تسجيلك في رحلة أو نشاط.'};
  const rejected={title:'رفض طلب التسجيل',body:isCourse?
    'تم رفض طلب تسجيلك في دورة.':'تم رفض طلب تسجيلك في رحلة أو نشاط.'};
  const collection=isCourse?'course_registrations':'activity_registrations';
  const itemId=isCourse?'courseId':'activityId';
  const secret=hash(isCourse?`course-device\0${deviceKey}`:`activity-installation\0${deviceKey}`);
  const id='b'.repeat(64);
  db.table(collection).set(id,{[itemId]:'C12345678901',deviceKeyHash:secret,inboxKeyHash:hash("registration-inbox-v1\0"+deviceKey),
    status:'accepted',decidedBy:'admin',notificationState:'no-token',fcmToken:null,
    fullName:'Test Participant',activityTitle:'Trip',courseTitle:'Course'});
  const make=isCourse?courses.makeCourseFunctions:activities.makeActivityFunctions;
  const functions=make({db,requireAdmin:async()=> 'admin'});
  const fn=isCourse?functions.syncCourseDeviceToken: functions.syncActivityDeviceToken;
  const data=isCourse?{deviceKey,fcmToken:token}:{deviceKey,fcmToken:token};
  let result=await fn.handle({data});
  assert.deepEqual(result,{synced:true});
  assert.equal(db.snapshot(collection,id).get('notificationState'),'sent');
  assert.deepEqual(delivered.at(-1).data,{type:'registration_update'});
  assert.deepEqual(delivered.at(-1).notification,accepted);
  assert.equal(delivered.at(-1).token,token);
  const before=delivered.length;
  result=await fn.handle({data});
  assert.deepEqual(result,{synced:true});
  assert.equal(delivered.length,before,`${kind} repeated sync must not resend`);

  // A transient FCM error is retried on the next successful token sync.
  Object.assign(db.table(collection).get(id),{status:'rejected',decidedBy:'admin',
    notificationState:'failed',fcmToken:oldToken});
  failNext='messaging/server-unavailable';
  result=await fn.handle({data});
  assert.deepEqual(result,{synced:true});
  assert.equal(db.snapshot(collection,id).get('notificationState'),'failed');
  result=await fn.handle({data});
  assert.deepEqual(result,{synced:true});
  assert.deepEqual(delivered.at(-1).data,{type:'registration_update'});
  assert.deepEqual(delivered.at(-1).notification,rejected);

  const row=db.table(collection).get(id);
  Object.assign(row,{notificationState:'ready',notificationAttempts:0});
  const hidden=delivered.length;
  await fn.handle({data});
  assert.equal(delivered.length,hidden+1);
  Object.assign(row,{notificationState:'ready',notificationAttempts:0});
  failNext='messaging/registration-token-not-registered';
  await fn.handle({data});
  assert.equal(row.fcmToken,null);
  await fn.handle({data});
  assert.equal(row.fcmToken,null,'invalidated token must stay cleared');
  await fn.handle({data:{deviceKey,fcmToken:oldToken}});
  assert.equal(row.notificationState,'sent');
  Object.assign(row,{notificationState:'reserved',notificationStartedMs:1,notificationAttempts:1});
  await fn.handle({data:{deviceKey,fcmToken:oldToken}});
  assert.equal(row.notificationState,'sent','expired pre-dispatch reservation recovers');
  Object.assign(row,{notificationState:'sending',notificationStartedMs:1});
  const uncertain=delivered.length;
  await fn.handle({data});
  assert.equal(row.notificationState,'uncertain');
  assert.equal(delivered.length,uncertain);
  Object.assign(row,{notificationState:'ready',notificationAttempts:0});
  for(let i=0;i<4;i++){
    failNext='messaging/server-unavailable';
    await fn.handle({data});
  }
  failNext=null;
  assert.equal(row.notificationAttempts,3);
  assert.equal(delivered.length,uncertain);
  Object.assign(row,{notificationState:'ready',notificationAttempts:0,fcmToken:oldToken});
  const worker=isCourse?functions.recoverCourseDecisionDelivery:functions.recoverActivityDecisionDelivery;
  const event={data:{after:db.snapshot(collection,id)}};
  const beforeWorker=delivered.length;
  await worker.handle(event);
  await worker.handle(event);
  assert.equal(delivered.length,beforeWorker+1,'interrupted callable and replay share one completed decision');
  // Historical automatic decisions are never replayed on upgrade.
  Object.assign(db.table(collection).get(id),{notificationState:'no-token',
    decidedBy:'automatic'});
  const noExtra=delivered.length;
  result=await fn.handle({data});
  assert.deepEqual(result,{synced:true});
  assert.equal(delivered.length,noExtra);
  const created=isCourse?functions.notifyAutomaticCourseDecision:functions.notifyAutomaticActivityDecision;
  Object.assign(row,{notifyAutomatic:true,status:"accepted",notificationState:"ready",notificationAttempts:0});
  await created.handle({data:db.snapshot(collection,id)});
  await created.handle({data:db.snapshot(collection,id)});
  assert.equal(delivered.length,noExtra+1);
  assert.deepEqual(delivered.at(-1).notification,accepted);
  assert.equal(delivered.at(-1).token,oldToken,'previously invalid token stays suppressed');
  assert.deepEqual(delivered.at(-1).data,{type:"registration_update"});
  const rotated="ROTATED_TOKEN_"+"R".repeat(40);
  Object.assign(row,{notificationState:"ready",notificationAttempts:0});
  duringSend=()=>fn.handle({data:{deviceKey,fcmToken:rotated}});
  failNext="messaging/invalid-registration-token";
  await fn.handle({data:{deviceKey,fcmToken:oldToken}});
  assert.equal(row.fcmToken,rotated);
  assert.equal(row.notificationState,"ready","rotation survives in-flight invalidation");
  await worker.handle(event);
  await worker.handle(event);
  assert.equal(delivered.at(-1).token,rotated);
  assert.equal(delivered.length,noExtra+2);
  for (const from of ['pending','accepted']) {
    Object.assign(row,{status:'withdrawn',removed:true,removedFrom:from,notificationState:'ready',notificationAttempts:0});
    await worker.handle(event);
    assert.equal(delivered.at(-1).notification.body,'افتح التطبيق للاطلاع على التحديث.');
    assert.equal(delivered.at(-1).data.type,'registration_update');
  }
  // Exercise the real decision callable through both reversals and replay.
  const programId=row[itemId];
  const parents=isCourse?'courses':'activities';
  db.table(parents).set(programId,{capacity:10});
  db.table(kind+'_counts').set(programId,{pendingCount:1,acceptedCount:0,rejectedCount:0});
  Object.assign(row,{status:'pending',removed:false,phone:'0501234567'});
  const decide=isCourse?functions.decideCourseRegistration:functions.decideActivityRegistration;
  const decideFrom=(expectedStatus,decision)=>decide.handle({data:{
    [itemId]:programId,registrationId:id,expectedStatus,decision}});
  for(const [from,to,expected] of [['pending','accepted',accepted],['accepted','rejected',rejected],
    ['rejected','accepted',accepted]]){
    const start=delivered.length;
    await decideFrom(from,to);
    assert.equal(row.status,to);
    assert.deepEqual(delivered.at(-1).notification,expected);
    assert.deepEqual(delivered.at(-1).data,{type:'registration_update'});
    await decideFrom(to,to);
    await worker.handle({data:{after:db.snapshot(collection,id)}});
    await assert.rejects(decideFrom(from,to),/Registration changed/);
    assert.equal(delivered.length,start+1);
  }
  // A reversal after reservation invalidates the older attempt before send.
  const transact=db.runTransaction.bind(db);
  let reverseOnReservation=true;
  db.runTransaction=async callback=>{
    const result=await transact(callback);
    if(reverseOnReservation && result?.attemptId){
      reverseOnReservation=false;
      await decideFrom('rejected','accepted');
    }
    return result;
  };
  const beforeSuperseded=delivered.length;
  await decideFrom('accepted','rejected');
  assert.equal(row.status,'accepted');
  assert.equal(delivered.length,beforeSuperseded+1);
  assert.deepEqual(delivered.at(-1).notification,accepted);
  db.runTransaction=transact;

  // A late failure from FCM for an earlier decision cannot invalidate the
  // destination or overwrite the newer decision's successful receipt.
  duringSend=async()=>{
    await decideFrom('rejected','accepted');
    failNext='messaging/invalid-registration-token';
  };
  const beforeLateFailure=delivered.length;
  await decideFrom('accepted','rejected');
  await worker.handle({data:{after:db.snapshot(collection,id)}});
  assert.equal(row.notificationState,'sent');
  assert.equal(row.fcmToken,rotated);
  assert.equal(delivered.length,beforeLateFailure+1);
  assert.deepEqual(delivered.at(-1).notification,accepted);
  for(const programKind of isCourse ? ['course'] : ['trip','activity']) {
    const regId = crypto.randomBytes(32).toString('hex');
    const program = db.table(parents).get(programId);
    program.kind=programKind;
    const before=delivered.length;
    db.table(collection).set(regId,{...row,fullName:'Removed '+programKind,status:'accepted'});
    db.table(kind+'_counts').set(programId,{pendingCount:0,acceptedCount:1,rejectedCount:0});
    const command={data:{[itemId]:programId,registrationId:regId,decision:'remove',expectedStatus:'accepted'}};
    const job={data:db.snapshot(collection,regId)};
    await decide.handle(command);
    await decide.handle(command);
    assert.equal(db.table(collection).has(regId),false);
    const outbox=kind+'_counts/'+programId+'/removals';
    assert.equal(db.snapshot(outbox,regId).get('fullName'),undefined);
    const removal=functions[isCourse?'notifyCourseParticipantRemoval':'notifyActivityParticipantRemoval'];
    failNext='messaging/server-unavailable';
    await assert.rejects(removal.handle(job),/pending/);
    await removal.handle(job);
    await removal.handle(job);
    assert.equal(delivered.length,before+1);
    assert.equal(delivered.at(-1).token,rotated);
    const labels={course:'الدورة',trip:'الرحلة',activity:'النشاط'};
    assert.deepEqual(delivered.at(-1).notification,{title:'تحديث بشأن التسجيل',body:'لقد تم إخراجك من '+labels[programKind]+'.'});
    assert.equal(db.table(outbox).has(regId),false);
  }
  console.log(`PASS ${kind}: Arabic decisions, both reversals, registration and automatic delivery, rotation, bounded retries and deduplication`);
}

async function testPublisherSaves() {
  const db = new Database();
  const deps = {db, requireAdmin: async () => 'publisher'};
  const id = 'publication12345';
  const title = 'حلقة التجويد';
  const program = {registrationMode:'approval', isOpen:true, isVisible:true};
  db.table('courses').set(id, {isVisible:false,capacity:null,isFull:false});
  for (const [collection, save, data] of [
    ['courses', courses.makeCourseFunctions(deps).saveCourse, {...program, courseId:id}],
    ['activities', activities.makeActivityFunctions(deps).saveActivity, {...program, activityId:id, kind:'trip'}],
    ['homework', homework.makeHomeworkFunctions(deps).saveHomework, {homeworkId:id, isVisible:true}],
  ]) {
    for (const review of [{reviewedPushTitle:title}, {}, {reviewedPushTitle:'عنوان سابق'}]) {
      await save.handle({data:{...data, title, ...review}});
      assert.equal(db.snapshot(collection,id).get('pushTitleReviewed'), review.reviewedPushTitle===title);
    }
  }
  console.log('PASS publisher saves bind review to the exact title and clear it on unreviewed or legacy edits');
}

async function testPublic(){
  const db = new Database();
  const fns = publicPush.makePublicNotificationFunctions({db});
  const keys = Array.from({length:8},()=>crypto.randomBytes(32).toString('hex'));
  const tokens = keys.map(key=>'device:'+key);
  const sync = (i,uid,token=tokens[i],extra={}) => fns.syncPublicInstallation.handle({
    rawRequest:{ip:"127.0.0.1"}, auth:uid ? {uid,token:{admin:true}} : null, data:{deviceKey:keys[i],token,...extra}
  });
  for (const uid of ['A','B','C']) db.table('users').set(uid,{role:'admin'});
  await sync(0,'A'); await sync(1,null); await sync(2,'B'); await sync(3,'C');
  await sync(4,null, tokens[4], {ownerUid:'A'});
  await sync(5,null); await sync(5,null,null);
  await assert.rejects(sync(6,null,tokens[0]));
  await assert.rejects(sync(6,'deactivated'));
  await assert.rejects(sync(6,null,''));
  let sequence=0;
  function event(kind, record, previous, id='post'+(++sequence)) {
    db.table(kind).set(id,record);
    return {id:'event'+sequence,params:{itemId:id},data:{
      before:{data:()=>previous},after:{data:()=>record,updateTime:new Timestamp(Date.now())}
    }};
  }
  await fns.syncPublicInstallation.handle({auth:{uid:'A',token:{admin:true}},
    data:{deviceKey:keys[1],bindPublisher:true}});
  await assert.rejects(fns.syncPublicInstallation.handle({data:{deviceKey:keys[0],bindPublisher:true}}));
  await assert.rejects(sync(5,null,tokens[0]));
  const published={title:'مراجعة سورة الكهف',isVisible:true,createdBy:'A'};
  for (const mode of ['reviewed','unreviewed','contact','changed','restored','silent','deleted']) {
    const publishedAt=new Timestamp(Date.now());
    const record={...published,publishedAt,pushTitleReviewed:mode!=='unreviewed',
      description:'private description',recordingUrl:'private link'};
    if(mode==='reviewed') record.title='تذكير بموعد  لقاء الجمعة';
    if(mode==='contact') record.title='اتصل على ٠٥٠١٢٣٤٥٦٧';
    const e=event('hidden_announcements',record);
    const id=e.params.itemId;
    Object.assign(e.data.after,{exists:true,createTime:publishedAt,get:key=>record[key]});
    const receipts=db.table('security_public_notification_deliveries');
    receipts.set('announcements_'+id,{state:mode==='silent'?'suppressed':'hidden-requested',requestedAt:publishedAt});
    if(mode==='changed') db.table('hidden_announcements').set(id,{...record,title:'تعديل خاص'});
    if(mode==='restored'||mode==='deleted') db.table('hidden_announcements').delete(id);
    if(mode==='restored') db.table('announcements').set(id,{...record,restoredFromHidden:true});
    const start=delivered.length;
    const createdEvent={...e,data:e.data.after};
    if(mode==='reviewed') {
      failNext='messaging/server-unavailable';
      await assert.rejects(fns.notifyHiddenAnnouncement.handle(createdEvent), /Temporary publication delivery failure/);
    }
    await fns.notifyHiddenAnnouncement.handle(createdEvent);
    await fns.notifyHiddenAnnouncement.handle(createdEvent);
    await fns.notifyNewAnnouncement.handle(event('announcements',{...record,restoredFromHidden:true},null,id));
    const sends=delivered.slice(start);
    assert.deepEqual(sends.map(m=>m.token).sort(), ['silent','deleted'].includes(mode)?[]:[tokens[2],tokens[3],tokens[4]].sort(),mode);
    for (const message of sends) {
      assert.deepEqual(message.notification,{title:'إعلان جديد من المسجد:',
        body:['reviewed','restored'].includes(mode)?record.title:'افتح التطبيق للاطلاع على التفاصيل.'});
      assert.deepEqual(message.data,{type:'new_public_item',section:'1',kind:'announcements'});
    }
  }
  const beforeSilent=delivered.length;
  await fns.notifyNewAnnouncement.handle(event('announcements',{...published,kind:'recordedLesson',sendNotification:false}));
  assert.equal(delivered.length,beforeSilent);
  for (const [kind, trigger] of [['courses', 'notifyNewCourse'], ['activities', 'notifyNewActivity']]) {
    const delayed=event(kind,published);
    db.table(kind).delete(delayed.params.itemId);
    await fns[trigger].handle(delayed);
    assert.ok(!db.table('security_public_notification_deliveries').has(kind+'_'+delayed.params.itemId));
  }
  for(const [name,kind,subtype,heading,section] of [
    ['notifyNewAnnouncement','announcements',null,'إعلان جديد من المسجد:','1'],
    ['notifyNewAnnouncement','announcements','recordedLesson','درس مسجّل جديد','1'],
    ['notifyNewCourse','courses',null,'📚 دورة جديدة في المسجد','2'],
    ['notifyNewActivity','activities','activity','نشاط جديد في المسجد','3'],
    ['notifyNewActivity','activities','trip','رحلة جديدة','3'],
    ['notifyNewHomework','homework',null,'✏️ وظيفة بيتية جديدة','4'],
  ]){
    const record={...published,kind:subtype,pushTitleReviewed:true,fullName:'اسم مشارك خاص',phone:'0501234567',
      recordingUrl:'https://example.invalid/private',description:'وصف خاص'};
    const news=kind==='announcements' && !subtype;
    if(news) record.title='محاضرة  يوم الجمعة';
    const fn=fns[name], e=event(kind,record);
    const start=delivered.length;
    if(news) {
      failNext='messaging/server-unavailable';
      await assert.rejects(fn.handle(e), /Temporary publication delivery failure/);
    }
    await fn.handle(e); await fn.handle(e);
    const sends=delivered.slice(start);
    assert.deepEqual(sends.map(m=>m.token).sort(),[tokens[2],tokens[3],tokens[4]].sort());
    for (const m of sends) {
      assert.deepEqual(m.notification,{title:heading,body:record.title});
      assert.deepEqual(m.data,{type:'new_public_item',section,
        kind:subtype==='recordedLesson'?'recordedLesson':kind});
      assert.deepEqual(m.apns,{payload:{aps:{sound:'default'}}});
      assert.deepEqual(m.android,{priority:'high'});
    }
    await fn.handle(event(kind,{...published,title:'edited'},published,e.params.itemId));
    assert.equal(delivered.length,start+3);
  }
  for (const title of ['اتصل على ٠٥٠-١٢٣-٤٥٦٧','البريد test@example.invalid',
    'مراجعة https://example.invalid/participant','أ'.repeat(5000)]) {
    const start=delivered.length;
    await fns.notifyNewAnnouncement.handle(event('announcements',{...published,title,pushTitleReviewed:true}));
    assert.equal(delivered.length,start+3);
    assert.ok(delivered.slice(start).every(m=>m.notification.body==='افتح التطبيق للاطلاع على التفاصيل.'));
  }
  const unreviewed=event('announcements',{...published,title:'اسم شخص خاص'});
  const renamed=event('courses',{...published,pushTitleReviewed:true});
  db.table('courses').set(renamed.params.itemId,{...published,title:'اسم شخص خاص',pushTitleReviewed:true});
  const withheld=delivered.length;
  await fns.notifyNewAnnouncement.handle(unreviewed);
  await fns.notifyNewCourse.handle(renamed);
  assert.equal(delivered.length,withheld+6);
  assert.ok(delivered.slice(withheld).every(m=>m.notification.body==='افتح التطبيق للاطلاع على التفاصيل.'));
  await sync(1,null); // signed-out shared device becomes eligible again
  const rotated='rotation:'+keys[2];
  await sync(2,'B',rotated);
  const start=delivered.length;
  const publishedDraft=event('courses',{...published,updatedBy:'B'},{isVisible:false});
  failNext='messaging/server-unavailable';
  await assert.rejects(fns.notifyNewCourse.handle(publishedDraft));
  await fns.notifyNewCourse.handle(publishedDraft);
  await fns.notifyNewCourse.handle(publishedDraft);
  assert.deepEqual(delivered.slice(start).map(m=>m.token).sort(),
    [tokens[0],tokens[1],tokens[3],tokens[4]].sort());
  for (const [kind, name, legacy] of [
    ['announcements','notifyNewAnnouncement',{expiresAt:new Timestamp(1)}],
    ['activities','notifyNewActivity',{hideAt:new Timestamp(1)}],
    ['courses','notifyNewCourse',{startAt:new Timestamp(1)}],
  ]) {
    const before = delivered.length;
    await fns[name].handle(event(kind,{...published,...legacy}));
    assert.ok(delivered.length > before,kind+' remains published with a past date');
  }
  const unchanged=delivered.length;
  await fns.notifyNewActivity.handle(event('activities',published,
    {...published,hideAt:new Timestamp(1)}));
  await fns.notifyNewActivity.handle(event('activities',
    {...published,isVisible:false,hideAt:new Timestamp(1)}));
  await fns.notifyNewHomework.handle(event('homework',{...published,isVisible:false}));
  await fns.notifyNewAnnouncement.handle(event('announcements',{...published,restoredFromHidden:true}));
  await fns.notifyNewAnnouncement.handle(event('announcements',{title:'unknown actor'}));
  await fns.notifyNewAnnouncement.handle(event('announcements',published,{...published,expiresAt:new Timestamp(1)}));
  const delayed=event('announcements',published);
  db.table('announcements').delete(delayed.params.itemId);
  await fns.notifyNewAnnouncement.handle(delayed);
  assert.equal(delivered.length,unchanged);
  const beforeInvalid=db.table('security_public_installations').size;
  failNext='messaging/registration-token-not-registered';
  await fns.notifyNewAnnouncement.handle(event('announcements',published));
  assert.equal(db.table('security_public_installations').size,beforeInvalid-1);
  const table=db.table('security_public_installations');
  const hash=key=>crypto.createHash('sha256').update('publication:'+key).digest('hex');
  await sync(6,null);
  table.get(hash(keys[6])).touched=0;
  await sync(7,null);
  delete table.get(hash(keys[7])).ownerUid;
  const late=event('announcements',published);
  for(let i=0;i<45;i++){
    const deviceKey=crypto.randomBytes(32).toString('hex');
    await fns.syncPublicInstallation.handle({rawRequest:{ip:'127.0.0.1'},data:{deviceKey,token:'page:'+deviceKey}});
    table.get(hash(deviceKey)).enrolled=late.data.after.updateTime.toMillis()+100;
  }
  const checkpoint=delivered.length;
  await fns.notifyNewAnnouncement.handle(late);
  assert.ok(delivered.slice(checkpoint).every(msg=>!msg.token.startsWith('page:') && ![tokens[6],tokens[7]].includes(msg.token)));
  assert.ok(!table.has(hash(keys[6])));
  const freshPage=event('announcements',published);
  freshPage.data.after.updateTime=new Timestamp(Date.now()+500);
  const beforePages=delivered.length;
  await fns.notifyNewAnnouncement.handle(freshPage);
  await fns.notifyNewAnnouncement.handle(freshPage);
  assert.equal(delivered.slice(beforePages).filter(msg=>msg.token.startsWith('page:')).length,45);
  console.log('PASS five publication types: anonymous and other admins, two publisher devices, auth changes, rotation, invalidation, retry, draft/edit/restore suppression, legacy expiry ignored');
}
(async()=>{await testDecisionRecovery('course');await testDecisionRecovery('activity');await testPublisherSaves();await testPublic();
  console.log('PASS: all notification logic mocks (no real Firebase or device delivery).');
})().catch(e=>{console.error(e);process.exitCode=1;});
