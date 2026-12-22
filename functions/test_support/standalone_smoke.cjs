const assert = require("node:assert/strict");
const {spawn} = require("node:child_process");
const {randomUUID} = require("node:crypto");
const {createServer} = require("node:http");
const {once} = require("node:events");
const path = require("node:path");
const {participantRef} = require("../nearby_safety");

const loopback = /^(?:127\.0\.0\.1|localhost|\[::1\]):[0-9]{1,5}$/;
if (process.env.GCLOUD_PROJECT !== "demo-guardian" ||
    !loopback.test(process.env.FIRESTORE_EMULATOR_HOST ?? "") ||
    !loopback.test(process.env.FIREBASE_AUTH_EMULATOR_HOST ?? "")) {
  throw Error("The standalone smoke test requires demo-guardian and loopback Auth and Firestore emulators.");
}
const auth = `http://${process.env.FIREBASE_AUTH_EMULATOR_HOST}/identitytoolkit.googleapis.com/v1/accounts`;
async function createAccount(verified = true) {
  const email = `${randomUUID()}@example.test`;
  const password = randomUUID();
  const response = await fetch(auth + ":signUp?key=demo", {
    method: "POST",
    headers: {"Content-Type": "application/json"},
    body: JSON.stringify({email, password, returnSecureToken: true}),
  });
  assert.equal(response.status, 200);
  const account = await response.json();
  const updated = await fetch(auth + ":update?key=demo", {
    method: "POST",
    headers: {"Content-Type": "application/json", Authorization: "Bearer owner"},
    body: JSON.stringify({localId: account.localId, emailVerified: verified, returnSecureToken: true}),
  });
  assert.equal(updated.status, 200);
  const signedIn = await fetch(auth + ":signInWithPassword?key=demo", {
    method: "POST",
    headers: {"Content-Type": "application/json"},
    body: JSON.stringify({email, password, returnSecureToken: true}),
  });
  assert.equal(signedIn.status, 200);
  return {...account, idToken: (await signedIn.json()).idToken};
}

async function run() {
  const [requester, first, second, outsider] = await Promise.all(Array.from({length: 4}, createAccount));
  const unverified = await createAccount(false);
  process.env.GUARDIAN_PILOT_UIDS = [requester, first, unverified]
    .map(account => account.localId).join(",");
  process.env.GUARDIAN_ADDITIONAL_PILOT_UIDS = second.localId;
  process.env.GUARDIAN_ENABLE_STAFFED_PILOT = "true";
  process.env.GUARDIAN_PUBLIC_PILOT = "true"; // A legacy flag must not open the pilot.
  const {handle, startWorkers} = require("../standalone");
  let timer = startWorkers();
  const server = createServer(handle);
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const origin = `http://127.0.0.1:${server.address().port}`;
  async function checkHealth(dispatchEnabled) {
    const response = await fetch(`${origin}/healthz`, {signal: AbortSignal.timeout(10000)});
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), {
      service: "guardian-nearby-help", circleProtocol: 1, publicDispatch: false,
      inviteOnlyPilot: dispatchEnabled,
    });
  }
  async function call(operation, account, data = {}, status = 200) {
    const response = await fetch(`${origin}/v1/${operation}`, {
      method: "POST", headers: {"Content-Type": "application/json",
        ...(account && {Authorization: "Bearer " + account.idToken})},
      body: JSON.stringify({data}), signal: AbortSignal.timeout(10000),
    });
    const payload = await response.json();
    assert.equal(response.status, status, JSON.stringify(payload));
    return status < 400 ? payload.result : payload.error;
  }
  try {
    await checkHealth(true);
    const point = {latitude: 19.076, longitude: 72.8777, accuracy: 20};
    const requestKey = randomUUID();
    await call("listNearbyHelp", null, {}, 401);
    const {getFirestore, Timestamp} = require("firebase-admin/firestore");
    const db = getFirestore();
    const now = Date.now();
    const venue = "testlibrary";
    const issuer = "synthetic-partner";
    await db.collection("pilotVenues").doc(venue).set({
      active: true, issuer, name: "Synthetic library", entrance: "Public east desk",
      hours: "Synthetic shift", verifiedAt: Timestamp.fromMillis(now - 1),
      stepFree: true, latitude: point.latitude, longitude: point.longitude,
    });
    const roleFor = (account, role) => db.collection("pilotDuty").doc(account.localId).set({
      venue, role, issuer, adultVerified: true, trainingApproved: true, status: "approved",
      startsAt: Timestamp.fromMillis(now - 1000), expiresAt: Timestamp.fromMillis(now + 600000),
    });
    const denied = await call("requestNearbyHelp", unverified, {id: randomUUID(), ...point}, 403);
    assert.equal(denied.details.reason, "nearby-verification-required");
    const invite = await call("listNearbyHelp", outsider, {}, 403);
    assert.equal(invite.details.reason, "nearby-invite-required");
    await call("setHelperAvailability", outsider, {available: true, ...point}, 403);
    await call("setHelperAvailability", first, {available: true, ...point}, 403);
    await roleFor(first, "staff");
    await roleFor(second, "volunteer");
    assert.equal((await call("listNearbyHelp", first)).dispatchEnabled, true);
    await call("setHelperAvailability", first, {available: true, ...point});
    await call("requestNearbyHelp", requester, {id: requestKey, ...point}, 400);
    const created = await call("requestNearbyHelp", requester, {id: requestKey, pilotConsent: true, ...point});
    assert.equal(created.invitedCount, 1);
    await call("setHelperAvailability", second, {available: true, ...point});
    const matchDeadline = Date.now() + 35_000;
    while (!(await call("listNearbyHelp", second)).requests.some(request => request.id === created.id)) {
      assert.ok(Date.now() < matchDeadline, "The worker did not match a late helper");
      await new Promise(resolve => setTimeout(resolve, 1000));
    }
    const pin = {id: created.id, ...point, accept: false};
    const [view] = (await call("listNearbyHelp", first)).requests;
    assert.equal(view.approximateArea.radiusMetres, 400);
    assert.notEqual(view.approximateArea.latitude, point.latitude);
    await call("acceptNearbyHelp", first, {id: created.id, ...point});
    await call("acceptNearbyHelp", second, {id: created.id, ...point});
    await call("acceptNearbyHelp", first, pin, 403);
    const legacyGrant = {helper: first.localId, expiresAt: Date.now() + 100000};
    await db.collection("communityAlerts").doc(created.id).update({pinGrant: legacyGrant});
    await call("setNearbyPinSharing", requester, {
      id: created.id, participant: participantRef(created.id, first.localId),
    }, 403);
    await call("acceptNearbyHelp", first, pin, 403);
    await call("acceptNearbyHelp", second, pin, 403);
    assert.equal((await call("listNearbyHelp", first)).requests[0].pinShared, false);
    const saved = (await db.collection("communityAlerts").doc(created.id).get()).data();
    assert.notDeepEqual(saved.location, [point.latitude, point.longitude]);
    assert.equal(saved.closed, false);
    await call("extendNearbyHelp", first, {id: requestKey}, 404);
    await call("extendNearbyHelp", requester, {id: requestKey});
    await call("acceptNearbyHelp", second, {id: created.id, withdraw: true});
    assert.equal((await call("listNearbyHelp", requester)).requests[0].helperCount, 1);

    const circle = (account, action, data, code) => call("circle", account, {
      ...data, action, expectedOwner: account.localId,
    }, code);
    const pair = randomUUID();
    const circleId = randomUUID();
    await circle(requester, "invite", {id: pair, email: first.email, label: "Test caregiver"});
    await circle(second, "allow", {id: pair}, 404);
    await circle(first, "allow", {id: pair});
    const registration = db.collection("circlePush").doc(first.localId);
    await circle(first, "register", {token: "synthetic_android_token", androidSosDataV1: true});
    assert.equal((await registration.get()).get("androidSosDataV1"), true);
    await circle(first, "refreshRegistration", {token: "synthetic_legacy_token"});
    assert.equal((await registration.get()).get("androidSosDataV1"), false);
    await circle(first, "register", {token: null});
    assert.equal((await registration.get()).exists, false);
    const backupPair = randomUUID();
    await circle(requester, "invite", {id: backupPair, email: second.email, label: "Test backup"});
    await circle(second, "allow", {id: backupPair});
    const privateFix = {...point, time: Date.now()};
    const draft = {id: circleId, kind: "stay", quiet: "noCall", primary: pair, minutes: 5, privateFix};
    await Promise.all([circle(requester, "create", draft), circle(requester, "create", draft)]);
    assert.equal((await circle(first, "list")).received[0].quiet, "noCall");
    assert.deepEqual((await circle(first, "list")).received[0].privateFix, privateFix);
    assert.deepEqual((await circle(second, "list")).received, []);
    await circle(first, "reply", {id: circleId, reply: "acknowledged"});
    const open = (await circle(requester, "list")).sent[0];
    assert.equal(open.state, "open");
    assert.equal(open.reply, "acknowledged");
    await circle(first, "safe", {id: circleId}, 404);
    assert.equal((await circle(requester, "safe", {id: circleId})).state, "safe");
    assert.equal((await circle(first, "list")).received[0].privateFix, undefined);
    const sosId = randomUUID();
    const findRequest = async (account, box) =>
      (await circle(account, "list"))[box].find(item => item.id === sosId);
    assert.equal((await circle(requester, "create", {
      id: sosId, kind: "sos", startedAt: Date.now(), quiet: "any", primary: pair, minutes: 15,
    })).state, "open");
    assert.equal((await findRequest(first, "received")).privateFix, undefined);
    assert.equal(await findRequest(second, "received"), undefined);
    const fix = {...point, time: Date.now()};
    const attach = {id: sosId, privateFix: fix};
    await circle(first, "attachSosFix", attach, 404);
    await circle(requester, "attachSosFix", {...attach, privateFix: {...fix, time: 1}}, 400);
    await circle(requester, "attachSosFix", attach);
    await circle(requester, "attachSosFix", {...attach, privateFix: {...fix, longitude: 72}});
    assert.deepEqual((await findRequest(first, "received")).privateFix, fix);
    assert.equal(await findRequest(second, "received"), undefined);
    assert.equal((await findRequest(requester, "sent")).privateFix, undefined);
    await circle(first, "reply", {id: sosId, reply: "acknowledged"});
    assert.equal((await findRequest(requester, "sent")).state, "open");
    await circle(first, "safe", {id: sosId}, 404);
    assert.equal((await circle(requester, "safe", {id: sosId})).state, "safe");
    assert.equal((await findRequest(first, "received")).privateFix, undefined);
    await circle(requester, "attachSosFix", attach, 404);
    const practice = randomUUID();
    const alertsBefore = (await db.collection("communityAlerts").get()).size;
    const deskRequestsBefore = (await db.collection("venueRequests").get()).size;
    await circle(requester, "create", {
      id: practice, kind: "practice", quiet: "any", primary: pair, minutes: 5,
    });
    assert.equal((await circle(first, "list")).received.find(item => item.id === practice).kind, "practice");
    await circle(first, "reply", {id: practice, reply: "acknowledged"});
    assert.equal((await circle(requester, "list")).sent.find(item => item.id === practice).reply, "acknowledged");
    assert.equal((await db.collection("communityAlerts").get()).size, alertsBefore);
    assert.equal((await db.collection("venueRequests").get()).size, deskRequestsBefore);
    const fallback = randomUUID();
    await circle(requester, "create", {...draft, id: fallback, backup: backupPair});
    const fallbackRef = db.collection("circleRequests").doc(fallback);
    const trip = randomUUID();
    await circle(requester, "create", {id: trip, kind: "trip", quiet: "text", primary: pair, minutes: 5});
    assert.equal((await circle(first, "list")).received.some(item => item.id === trip), false);
    const tripRef = db.collection("circleRequests").doc(trip);
    clearInterval(timer);
    const due = Date.now() - 200;
    await fallbackRef.update({backupAt: due});
    await tripRef.update({dueAt: due, nextPushAt: due});
    const worker = spawn(process.execPath, ["-e", "require('./standalone').startWorkers()"], {
      cwd: path.join(__dirname, ".."),
      stdio: ["ignore", "inherit", "inherit"],
    });
    const stopped = once(worker, "exit");
    stopped.catch(() => {});
    try {
      const workBy = Date.now() + 45000;
      while ((await tripRef.get()).get("nextPushAt") !== null ||
          (await fallbackRef.get()).get("activeRole") !== "backup") {
        assert.ok(Date.now() < workBy, "Fresh worker process did not recover due Circle work");
        await Promise.race([
          stopped.then(([code, signal]) => { throw Error(`Fresh worker exited early: ${code ?? signal}`); }),
          new Promise(resolve => setTimeout(resolve, 500)),
        ]);
      }
    } finally {
      worker.kill();
      await stopped;
    }
    timer = startWorkers();
    console.log("PASS a fresh worker process resumed a due Safety Trip and backup Circle handoff.");
    assert.equal((await circle(first, "list")).received.some(item => item.id === trip), true);
    assert.equal((await circle(first, "list")).received.some(item => item.id === fallback), false);
    assert.equal((await circle(second, "list")).received.some(item => item.id === fallback), true);
    assert.equal((await circle(second, "list")).received.find(item => item.id === fallback).privateFix, undefined);
    await circle(first, "revoke", {id: pair});
    assert.deepEqual((await circle(first, "list")).received, []);
    const guest = {id: randomUUID(), code: randomUUID()};
    await circle(requester, "create", {
      id: guest.id, guest: guest.code, kind: "stay", quiet: "noReply", minutes: 5, privateFix,
    }, 400);
    await circle(requester, "create", {id: guest.id, guest: guest.code, kind: "stay", quiet: "noReply", minutes: 5});
    assert.equal((await fetch(origin + "/circle")).status, 200);
    await call("circleGuest", null, {...guest, code: randomUUID()}, 404);
    assert.equal((await call("circleGuest", null, guest)).quiet, "noReply");
    await call("circleGuest", null, {...guest, reply: "safe"}, 400);
    await call("circleGuest", null, {...guest, reply: "acknowledged"});
    await circle(requester, "cancel", {id: guest.id});
    await call("circleGuest", null, guest, 404);

    const desk = (account, action, data, code) => call("staffedPlaces", account, {
      ...data, action, expectedOwner: account.localId,
    }, code);
    const handoff = {id: randomUUID(), venue, stepFree: true, cannotMove: true};
    assert.equal((await desk(requester, "directory")).places[0].id, venue);
    const coverage = await desk(requester, "mapCoverage");
    assert.equal(coverage.enabled, true);
    assert.ok(coverage.places.some(place => place.id === venue && place.onDuty === true));
    assert.equal(coverage.staffQueue, undefined);
    assert.equal(coverage.requests, undefined);
    await desk(requester, "request", handoff);
    assert.equal((await desk(first, "directory")).staffQueue[0].stepFree, true);
    assert.deepEqual((await desk(second, "directory")).staffQueue, []);
    await desk(second, "accept", handoff, 404);
    await desk(first, "accept", handoff);
    const [confirmed] = (await desk(requester, "directory")).requests;
    assert.equal(confirmed.state, "confirmed");
    assert.equal(confirmed.entrance, "Public east desk");
    assert.equal(confirmed.latitude, undefined);
    await desk(first, "safe", handoff, 404);
    await db.collection("pilotDuty").doc(first.localId).update({status: "revoked"});
    assert.equal((await desk(requester, "mapCoverage")).places[0].onDuty, false);
    assert.equal((await desk(requester, "directory")).requests[0].state, "unavailable");
    await desk(requester, "safe", handoff);
    assert.equal((await desk(requester, "directory")).requests[0].state, "safe");
    await desk(requester, "request", {...handoff, id: randomUUID()}, 400);
    process.env.GUARDIAN_PAUSE_DISPATCH = "true";
    await checkHealth(false);
    const paused = await call("setHelperAvailability", first, {available: true, ...point}, 400);
    assert.equal(paused.details.reason, "nearby-dispatch-paused");
    await call("requestNearbyHelp", outsider, {id: randomUUID(), ...point}, 403);
    await call("requestNearbyHelp", requester, {id: randomUUID(), ...point}, 400);
    await call("closeNearbyHelp", requester, {id: requestKey, outcome: "safe"});
    const inbox = await call("listNearbyHelp", first);
    assert.equal(inbox.dispatchEnabled, false);
    assert.deepEqual(inbox.requests, []);
    await call("setHelperAvailability", first, {available: false});
    await call("setHelperAvailability", second, {available: false});
    const receipt = await call("requestAccountDeletion", requester, {
      confirm: true, expectedOwner: requester.localId,
    });
    assert.equal(receipt.accepted, true);
    const {getAuth} = require("firebase-admin/auth");
    const deadline = Date.now() + 40_000;
    for (;;) {
      try { await getAuth().getUser(requester.localId); } catch (error) {
        if (error.code === "auth/user-not-found") break;
        throw error;
      }
      assert.ok(Date.now() < deadline, "Deletion worker did not remove the pilot account");
      await new Promise(resolve => setTimeout(resolve, 500));
    }
    console.log("Standalone synthetic Circle consent, durable timer, guest scope, staffed desk, pilot gating, no-pin policy, closure and deletion passed.");
  } finally {
    clearInterval(timer);
    server.close();
  }
}

run().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
