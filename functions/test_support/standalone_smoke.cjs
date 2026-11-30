const assert = require("node:assert/strict");
const {randomUUID} = require("node:crypto");
const {createServer} = require("node:http");
const {once} = require("node:events");
const {participantRef} = require("../nearby_safety");

if (!process.env.FIRESTORE_EMULATOR_HOST || !process.env.FIREBASE_AUTH_EMULATOR_HOST) {
  throw Error("The standalone smoke test requires local emulators.");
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
  const publicDispatch = process.argv.includes("--public");
  const unverified = publicDispatch ? await createAccount(false) : null;
  process.env.GUARDIAN_PILOT_UIDS = [requester, first].map(account => account.localId).join(",");
  process.env.GUARDIAN_ADDITIONAL_PILOT_UIDS = publicDispatch ? "" : second.localId;
  process.env.GUARDIAN_PUBLIC_PILOT = String(publicDispatch);
  const {handle, startWorkers} = require("../standalone");
  const timer = startWorkers();
  const server = createServer(handle);
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const origin = `http://127.0.0.1:${server.address().port}`;
  async function checkHealth(dispatchEnabled) {
    const response = await fetch(`${origin}/healthz`, {signal: AbortSignal.timeout(10000)});
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), {
      service: "guardian-nearby-help", publicDispatch: publicDispatch && dispatchEnabled,
      inviteOnlyPilot: !publicDispatch && dispatchEnabled,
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
    if (publicDispatch) {
      assert.equal((await call("listNearbyHelp", outsider)).dispatchEnabled, true);
      const denied = await call("requestNearbyHelp", unverified, {id: randomUUID(), ...point}, 403);
      assert.equal(denied.details.reason, "nearby-verification-required");
    } else {
      const invite = await call("listNearbyHelp", outsider, {}, 403);
      assert.equal(invite.details.reason, "nearby-invite-required");
      await call("setHelperAvailability", outsider, {available: true, ...point}, 403);
    }
    assert.equal((await call("listNearbyHelp", first)).dispatchEnabled, true);
    await call("setHelperAvailability", first, {available: true, ...point});
    const created = await call("requestNearbyHelp", requester, {id: requestKey, ...point});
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
    await call("setNearbyPinSharing", requester, {
      id: created.id, participant: participantRef(created.id, first.localId),
    });
    assert.deepEqual(await call("acceptNearbyHelp", first, pin),
      {latitude: point.latitude, longitude: point.longitude});
    await call("acceptNearbyHelp", second, pin, 403);
    const {getFirestore} = require("firebase-admin/firestore");
    await getFirestore().collection("communityAlerts").doc(created.id)
      .update({"pinGrant.expiresAt": Date.now() - 1000});
    await call("acceptNearbyHelp", first, pin, 403);
    await call("setNearbyPinSharing", requester, {
      id: created.id, participant: participantRef(created.id, first.localId),
      meetingPoint: "Main library entrance",
    });
    assert.deepEqual(await call("acceptNearbyHelp", first, pin), {meetingPoint: "Main library entrance"});
    process.env.GUARDIAN_PAUSE_DISPATCH = "true";
    await checkHealth(false);
    const paused = await call("setHelperAvailability", first, {available: true, ...point}, 400);
    assert.equal(paused.details.reason, "nearby-dispatch-paused");
    await call("requestNearbyHelp", outsider, {id: randomUUID(), ...point}, publicDispatch ? 400 : 403);
    await call("requestNearbyHelp", requester, {id: randomUUID(), ...point}, 400);
    await call("closeNearbyHelp", requester, {id: requestKey});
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
    console.log("Standalone authentication, pilot gating, pin consent, paused dispatch, closure and deletion passed.");
  } finally {
    clearInterval(timer);
    server.close();
  }
}

run().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
