const {test} = require("node:test");
const assert = require("node:assert/strict");
const policy = require("../pilot_policy");
const outbox = require("../nearby_outbox");
const circle = require("../circle_intent");
const now= 2000000000;
const env={GUARDIAN_ENABLE_STAFFED_PILOT:"true",GUARDIAN_PILOT_UIDS:"owner,helper"};
const ts=n=>({toMillis:()=>n});
test("pilot defaults closed and pause overrides the roster",()=>{
 assert.equal(policy.staffedPilotEnabled({}),false);
 assert.equal(policy.staffedPilotEnabled({...env,GUARDIAN_PAUSE_DISPATCH:"true"}),false);
 assert.equal(policy.staffedPilotEnabled({...env,GUARDIAN_PAUSE_DISPATCH:"invalid"}),false);
 assert.equal(policy.staffedPilotEnabled({...env,GUARDIAN_PILOT_UIDS:""}),false);
 assert.equal(policy.verifiedPilot("owner",{email_verified:true},env),true);
 assert.equal(policy.verifiedPilot("intruder",{email_verified:true},env),false);
 assert.equal(policy.verifiedPilot("owner",{},env),false);
});
test("recipient consent is bound to the active installation and user",()=>{
 const profile={pilotConsent:true,sessionId:"a",expiresAt:ts(now+1000)};
 const binding={owner:"helper",pilotConsent:true,sessionId:"a",expiresAt:ts(now+1000)};
 assert.equal(policy.eligibleRecipient("helper",profile,binding,now,env),true);
 for(const b of [{...binding,sessionId:"other"},{...binding,owner:"owner"},{...binding,pilotConsent:false},{...binding,expiresAt:ts(now)}]){
  assert.equal(policy.eligibleRecipient("helper",profile,b,now,env),false);
 }
 assert.equal(policy.eligibleAlert({owner:"owner",pilotConsent:true,dispatchUntil:ts(now),expiresAt:ts(now+1000)},now,env),false);
});
test("expired persisted send becomes uncertain, never a duplicate",()=>{
 const first=outbox.claimPush(outbox.initialPush(),now,"first").push;
 const sending=outbox.beginPush(first,["helper"],now,"first");
 assert.equal(outbox.claimPush(sending,now+1000,"second").kind,"wait");
 const recovered=outbox.claimPush(sending,now+outbox.claimMs,"second").push;
 assert.deepEqual(recovered.uncertain,["helper"]);
 assert.deepEqual(outbox.readyRecipients(recovered,["helper","new"]),["new"]);
 assert.equal(outbox.finishPush(recovered,{},now,"first",["helper"],["helper"]),null);
});
test("explicit known transient failures retry, malformed batch is uncertain",()=>{
 const claimed=outbox.claimPush(outbox.initialPush(),now,"claim").push;
 const sending=outbox.beginPush(claimed,["a","b","c"],now,"claim");
 const result=outbox.outcomes(["a","b","c"],{responses:[{success:true},{success:false,error:{code:"messaging/message-rate-exceeded"}},{success:false,error:{code:"messaging/registration-token-not-registered"}}]});
 const done=outbox.finishPush(sending,result,now,"claim",["a","b","c"],["a","b","c"]);
 assert.deepEqual(done.accepted,["a"]);
 assert.deepEqual(done.failed,["c"]);
 assert.deepEqual(outbox.readyRecipients(done,["a","b","c"]),["b"]);
 assert.equal(outbox.claimPush(done,now+59999,"later").kind,"wait");
 assert.deepEqual(outbox.outcomes(["b"],null).uncertain,["b"]);
 assert.deepEqual(outbox.outcomes(["b"],{responses:[]}).uncertain,["b"]);
 assert.equal(outbox.claimPush({...done,attempts:5},now+60000,"later").kind,"exhausted");
});
test("Circle closure recognizes original intent within bounded window and writes no audience",()=>{
 const data={kind:"sos",action:"safe",startedAt:now-300000};
 assert.equal(circle.freshSosCreate(data,now),true);
 assert.equal(circle.freshSosCreate({...data,startedAt:now-300001},now),false);
 assert.equal(circle.freshSosCreate({...data,startedAt:now+10001},now),false);
 assert.equal(circle.recoverableSosClosure({...data,startedAt:now-7200000},now),true);
 assert.equal(circle.recoverableSosClosure({...data,startedAt:now-7200001},now),false);
 assert.equal(circle.recoverableSosClosure({...data,action:"create"},now),false);
 const record=circle.terminalRecord("owner",data,now,ts);
 assert.equal(record.owner,"owner"); assert.equal(record.state,"safe");
 assert.equal(record.expiresAt.toMillis(),now+circle.retentionMs);
 assert.deepEqual(Object.keys(record).sort(),["closureOnly","dueAt","expiresAt","kind","owner","quiet","startedAt","state"]);
});
