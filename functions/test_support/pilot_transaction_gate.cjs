// Intentionally not auto-discovered: run explicitly on a disposable demo emulator.
const assert = require("node:assert/strict");
const {test, after} = require("node:test");
const {randomUUID} = require("node:crypto");
if (!/^127\.0\.0\.1:\d{1,5}$/.test(process.env.FIRESTORE_EMULATOR_HOST ?? "") ||
    process.env.GCLOUD_PROJECT !== "demo-guardian" ||
    process.env.GOOGLE_APPLICATION_CREDENTIALS || process.env.FIREBASE_CONFIG) {
  throw new Error("Require explicit loopback-only demo-guardian emulator; no cloud config or credentials.");
}
const {initializeApp, deleteApp} = require("firebase-admin/app");
const {getFirestore, Timestamp} = require("firebase-admin/firestore");
const app = initializeApp({projectId:"demo-guardian"});
const {circle} = require("../circle");
const {reconcileNearbyOnce} = require("../nearby_reconcile");
const db = getFirestore(app);
const community = getFirestore(app,"community");
const stamp = Timestamp.fromMillis;
const actor = uid => ({uid,token:{email_verified:true}});
const call = (uid,data) => circle({auth:actor(uid),data:{expectedOwner:uid,...data}});
const fresh = () => ({id:randomUUID(),kind:"sos",startedAt:Date.now(),quiet:"any",minutes:15});
after(async()=>{await community.terminate(); await db.terminate(); await deleteApp(app);});

test("Circle precreate safe receipt survives late create, cross-owner and repeat closure",async()=>{
 const owner = randomUUID(), intruder=randomUUID(), intent=fresh();
 const closed=await call(owner,{...intent,action:"safe"});
 assert.equal(closed.state,"safe"); assert.equal(closed.terminal,true); assert.equal(closed.closureRecorded,true);
 const record=db.collection("circleRequests").doc(intent.id);
 const row=(await record.get()).data();
 assert.equal(row.owner,owner); assert.equal(row.closureOnly,true);
 assert.equal(row.audience,undefined); assert.equal(row.privateFix,undefined);
 assert.equal(row.nextPushAt,undefined);
 await assert.rejects(call(intruder,{...intent,action:"safe"}));
 await assert.rejects(call(intruder,{...intent,action:"create"}));
 assert.equal((await call(owner,{...intent,action:"create"})).state,"safe");
 assert.equal((await call(owner,{...intent,action:"cancel"})).state,"safe");
 assert.deepEqual((await record.get()).data(),row);
});

test("Circle missing timestamp and stale new create do not reserve a document",async()=>{
 const owner=randomUUID(), intent=fresh();
 await assert.rejects(call(owner,{...intent,action:"create",startedAt:undefined}));
 await assert.rejects(call(owner,{...intent,action:"create",startedAt:Date.now()-301000}));
 await assert.rejects(call(owner,{...intent,action:"safe",startedAt:Date.now()-7201000}));
 assert.equal((await db.collection("circleRequests").doc(intent.id).get()).exists,false);
});

test("Concurrent valid create and closure serialize to a terminal owner record",async()=>{
 const owner=randomUUID(), recipient=randomUUID(), primary=randomUUID(), intent=fresh();
 await db.collection("circlePairs").doc(primary).create({owner,recipient,expiresAt:stamp(Date.now()+3600000)});
 const [created,closed]=await Promise.all([call(owner,{...intent,primary,action:"create"}),call(owner,{...intent,action:"cancel"})]);
 assert.ok(["open","cancelled"].includes(created.state)); assert.equal(closed.state,"cancelled");
 const row=(await db.collection("circleRequests").doc(intent.id).get()).data();
 assert.equal(row.state,"cancelled"); assert.ok(row.nextPushAt==null); assert.equal(row.owner,owner);
 assert.equal((await call(owner,{...intent,primary,action:"create"})).state,"cancelled");
});

test("Reconciliation retires expired dispatch record and clears stale helper marker", async()=>{
 const owner=randomUUID(), helper=randomUUID(), now=Date.now(), id=randomUUID();
 process.env.GUARDIAN_ENABLE_STAFFED_PILOT="true";
 process.env.GUARDIAN_PAUSE_DISPATCH="false";
 process.env.GUARDIAN_PILOT_UIDS=owner+","+helper;
 const alert=community.collection("communityAlerts").doc(id), profile=community.collection("communityHelpers").doc(helper);
 await alert.create({owner,pilotConsent:true,expiresAt:stamp(now+60000),dispatchUntil:stamp(now-1),push:{complete:false,nextAttemptAt:now-1}});
 await profile.create({pilotConsent:true,matchPending:true,expiresAt:stamp(now-1)});
 const result=await reconcileNearbyOnce({db:community,clock:()=>now,matchHelper:()=>assert.fail("expired helper"),sendNearbyPush:()=>assert.fail("no external FCM")});
 assert.equal(result.failures,0);
 assert.equal((await alert.get()).get("push.complete"),true);
 assert.equal((await profile.get()).get("matchPending"),false);
 process.env.GUARDIAN_PAUSE_DISPATCH="true";
 assert.deepEqual(await reconcileNearbyOnce({db:community,matchHelper:()=>assert.fail(),sendNearbyPush:()=>assert.fail()}),{enabled:false,failures:0});
});
