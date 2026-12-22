const {test} = require("node:test");
const assert = require("node:assert/strict");
const {createHash, randomUUID} = require("node:crypto");
const {initializeApp} = require("firebase-admin/app");
const {getFirestore, Timestamp} = require("firebase-admin/firestore");
const {deliverNearbyPush} = require("../nearby_push");

if (!/^127\.0\.0\.1:\d{1,5}$/.test(process.env.FIRESTORE_EMULATOR_HOST ?? "") && !/^localhost:\d{1,5}$/.test(process.env.FIRESTORE_EMULATOR_HOST ?? "")) throw new Error("Loopback Firestore emulator required");
const db = getFirestore(initializeApp({projectId: "demo-guardian"}), "community");
const location = [60.22, 24.91];
const fail = code => ({success: false, error: {code: `messaging/${code}`}});
const success = {success: true};

async function setup(tokens) {
  let now = Date.now();
  const expiresAt = Timestamp.fromMillis(now + 15 * 60_000);
  const id = createHash("sha256").update(randomUUID()).digest("hex");
  const ref = db.collection("testPushAlerts").doc(id);
  const accounts = tokens.map(() => randomUUID());
  const installations = tokens.map(() => db.collection("communityInstallations").doc(randomUUID()));
  const sender = randomUUID();
  process.env.GUARDIAN_ENABLE_STAFFED_PILOT = "true";
  process.env.GUARDIAN_PAUSE_DISPATCH = "false";
  process.env.GUARDIAN_PILOT_UIDS = [sender, ...accounts].join(",");
  const venue = "synthetic-venue";
  const batch = db.batch();
  batch.set(db.collection("pilotVenues").doc(venue), {issuer:"synthetic", active:true, verifiedAt:Timestamp.fromMillis(now), name:"Synthetic", entrance:"Test", hours:"Test", latitude:location[0], longitude:location[1]});
  for (const [index, owner] of accounts.entries()) {
    batch.set(db.collection("communityHelpers").doc(owner), {
      installationId: installations[index].id, location, expiresAt, venue, pilotConsent:true, sessionId:owner,
    });
    batch.set(installations[index], {owner, token: tokens[index], expiresAt, pilotConsent:true, sessionId:owner});
    batch.set(db.collection("pilotDuty").doc(owner), {issuer:"synthetic", venue, adultVerified:true, trainingApproved:true, status:"approved", role:"staff", startsAt:Timestamp.fromMillis(now-1000), expiresAt});
  }
  await batch.commit();
  // This collection has no trigger. The test supplies the FCM response.
  await ref.create({owner:sender, pilotConsent:true, dispatchUntil:expiresAt, invited: accounts, accepted: [], closed: false, location, expiresAt});
  return {
    ref, accounts, installations, expiresAt,
    run: send => deliverNearbyPush({db, ref, radius: 800, clock: () => now, send}),
    advance: ms => { now += ms; },
  };
}

test("Push retry skips confirmed recipients and clears rejected registrations", async () => {
  const {run, ref, accounts, installations, expiresAt} =
    await setup(["first", "temporary", "unregistered"]);
  await assert.rejects(run(async message => {
    assert.deepEqual(message.tokens, ["first", "temporary", "unregistered"]);
    assert.equal(message.android.notification.tag, ref.id);
    assert.equal(message.android.notification.title, "Nearby help requested");
    assert.equal(message.apns.headers["apns-collapse-id"], ref.id);
    assert.equal(message.apns.payload.aps.alert.title, "Nearby help requested");
    assert.equal(message.apns.headers["apns-push-type"], "alert");
    assert.equal(message.notification, undefined);
    assert.deepEqual(message.webpush, {headers: {TTL: "900"}});
    assert.equal(message.apns.headers["apns-expiration"],
      String(Math.floor(expiresAt.toMillis() / 1000)));
    assert.deepEqual(message.data,
      {type: "nearby_help", expiresAt: String(expiresAt.toMillis())});
    return {responses: [success, fail("server-unavailable"), fail("registration-token-not-registered")]};
  }), /Temporary Nearby Help/);
  assert.deepEqual((await ref.get()).get("push.accepted"), [accounts[0]]);
  assert.equal((await installations[2].get()).get("token"), null);
  await run(async message => {
    assert.deepEqual(message.tokens, ["temporary"]);
    return {responses: [success]};
  });
  await run(async () => assert.fail("A duplicate event must not send after completion"));
  assert.deepEqual((await ref.get()).get("push.accepted"), accounts.slice(0, 2));
});

test("Concurrent invocations share one send and do not overwrite a closed alert", async () => {
  const {run, ref, expiresAt} = await setup(["first"]);
  let sendStarted;
  let finish;
  const started = new Promise(resolve => { sendStarted = resolve; });
  const pending = new Promise(resolve => { finish = resolve; });
  const sending = run(async () => {
    sendStarted();
    return pending;
  });
  await started;
  try {
    await assert.rejects(run(async () => assert.fail("A send already holds the claim")), /awaiting retry/);
    await ref.set({closed: true, expiresAt});
  } finally {
    finish({responses: [fail("internal-error")]});
  }
  await sending;
  await run(async () => assert.fail("A closed alert must not send again"));
  assert.equal((await ref.get()).get("closed"), true);
  assert.deepEqual(Object.keys((await ref.get()).data()).sort(), ["closed", "expiresAt"]);
});

test("An invitation added during a send gets its own delivery without resending to the first helper", async () => {
  const {run, ref, accounts} = await setup(["first", "late"]);
  await ref.update({invited: [accounts[0]]});
  await run(async message => {
    assert.deepEqual(message.tokens, ["first"]);
    await ref.update({invited: accounts, "push.complete": false});
    return {responses: [success]};
  });
  assert.equal((await ref.get()).get("push.complete"), false);
  await run(async message => {
    assert.deepEqual(message.tokens, ["late"]);
    return {responses: [success]};
  });
  assert.equal((await ref.get()).get("push.complete"), true);
});

test("Quota retries wait at least a minute and an expired alert cannot resume", async () => {
  const {run, advance} = await setup(["limited"]);
  await assert.rejects(run(async () => ({responses: [fail("message-rate-exceeded")]})),
    /Temporary Nearby Help/);
  advance(59_999);
  await assert.rejects(run(async () => assert.fail("Quota retry ran too early")), /awaiting retry/);
  advance(1);
  await run(async message => {
    assert.deepEqual(message.tokens, ["limited"]);
    throw fail("server-unavailable").error;
  });
  await run(async () => assert.fail("Ambiguous provider result must not resend"));
  advance(14 * 60_000);
  await run(async () => assert.fail("An expired alert must not send"));
});

test("A retry can resume after an abandoned send claim expires", async () => {
  const {run, ref, advance, expiresAt} = await setup(["first"]);
  await ref.update({push: {
    claimId: "abandoned", claimUntil: expiresAt.toMillis() - 15 * 60_000 + 75_000,
  }});
  await assert.rejects(run(async () => assert.fail("A live claim must be respected")), /awaiting retry/);
  advance(75_000);
  await run(async message => {
    assert.deepEqual(message.tokens, ["first"]);
    return {responses: [success]};
  });
  assert.equal((await ref.get()).get("push.complete"), true);
});

test("An expired persisted in-flight marker is uncertain and never sent twice", async () => {
  const {run, ref, accounts, advance, expiresAt} = await setup(["ambiguous", "new"]);
  await ref.update({push: {complete:false,nextAttemptAt:0,claimId:"abandoned",
    claimUntil:expiresAt.toMillis()-15*60_000+75_000,attempts:1,inFlight:[accounts[0]]}});
  advance(75_001);
  await run(async message => {
    assert.deepEqual(message.tokens,["new"]);
    return {responses:[success]};
  });
  const push=(await ref.get()).get("push");
  assert.deepEqual(push.uncertain,[accounts[0]]);
  assert.deepEqual(push.accepted,[accounts[1]]);
  assert.equal(push.complete,true);
  await run(async () => assert.fail("Unknown previous provider result must not resend"));
});
