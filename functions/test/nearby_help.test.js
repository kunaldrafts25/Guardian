const {test} = require("node:test");
const assert = require("node:assert/strict");
const {randomUUID} = require("node:crypto");
const {initializeApp} = require("firebase-admin/app");
const {getAuth} = require("firebase-admin/auth");
const {getFirestore, Timestamp} = require("firebase-admin/firestore");
const {getStorage} = require("firebase-admin/storage");
const {geohashForLocation} = require("geofire-common");
const {nearbyPushTargets, removeRejectedToken} = require("../push_targets");
const {participantRef} = require("../nearby_safety");

const project = "demo-guardian";
const db = getFirestore(initializeApp({projectId: project}), "community");
const functions = `http://127.0.0.1:5001/${project}/us-central1`;
const auth = "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts";
const location = {latitude: 28.61, longitude: 77.21, accuracy: 10};
const uid = token => JSON.parse(Buffer.from(token.split(".")[1], "base64url")).sub;

async function post(url, data, token) {
  const response = await fetch(url, {
    method: "POST",
    headers: {"Content-Type": "application/json",
      ...(token && {Authorization: "Bearer " + token})},
    body: JSON.stringify(data),
  });
  return response.json();
}

async function account(verified = true) {
  const email = `${randomUUID()}@example.com`;
  const password = "guardian-emulator-only";
  const user = await post(auth + ":signUp?key=demo", {email, password, returnSecureToken: true});
  assert.ok(user.idToken, JSON.stringify(user));
  if (!verified) return user.idToken;

  const verifiedUser = await post(auth + ":update?key=demo",
    {localId: user.localId, emailVerified: true}, "owner");
  assert.equal(verifiedUser.emailVerified, true, JSON.stringify(verifiedUser));
  const signedIn = await post(auth + ":signInWithPassword?key=demo",
    {email, password, returnSecureToken: true});
  assert.ok(signedIn.idToken, JSON.stringify(signedIn));
  return signedIn.idToken;
}

const call = (name, token, data = {}) => post(`${functions}/${name}`, {data}, token);

async function result(name, token, data) {
  const response = await call(name, token, data);
  assert.ok(Object.hasOwn(response, "result"), JSON.stringify(response));
  return response.result;
}

async function error(name, token, data, expected) {
  const response = await call(name, token, data);
  assert.equal(response.error?.status, expected, JSON.stringify(response));
}

test("Volunteers who opt in after an SOS can accept its original request", async () => {
  const [requester, first, second, far] = await Promise.all([
    account(), account(), account(), account(),
  ]);
  const position = {latitude: -32.52, longitude: 116.25, accuracy: 10};
  const id = randomUUID();
  const initial = await result("requestNearbyHelp", requester, {id, ...position});
  assert.equal(initial.invitedCount, 0);
  const ref = db.collection("communityAlerts").doc(initial.id);
  await Promise.all([
    result("setHelperAvailability", first, {available: true, ...position}),
    result("setHelperAvailability", second, {available: true, ...position, latitude: -32.522}),
    result("setHelperAvailability", far, {available: true, ...position, latitude: -32.61}),
  ]);
  const deadline = Date.now() + 30000;
  for (;;) {
    const invited = (await ref.get()).get("invited");
    if (invited.length === 2) {
      assert.deepEqual(invited.sort(), [uid(first), uid(second)].sort());
      break;
    }
    assert.ok(Date.now() < deadline, "Late volunteers did not match");
    await new Promise(resolve => setTimeout(resolve, 300));
  }
  const resumed = await result("requestNearbyHelp", requester, {id, ...position});
  assert.equal(resumed.id, initial.id);
  assert.equal(resumed.expiresAt, initial.expiresAt);
  assert.deepEqual((await result("listNearbyHelp", far)).requests, []);
  const respond = {id: initial.id, ...position};
  await result("acceptNearbyHelp", first, respond);
  await error("acceptNearbyHelp", first, {...respond, accept: false}, "FAILED_PRECONDITION");
  await result("acceptNearbyHelp", second, respond);
  await result("setNearbyPinSharing", requester,
    {id: initial.id, participant: participantRef(initial.id, uid(first))});
  assert.deepEqual(await result("acceptNearbyHelp", first, {...respond, accept: false}), {
    latitude: position.latitude, longitude: position.longitude,
  });
  await result("closeNearbyHelp", requester, {id});
  assert.deepEqual((await result("listNearbyHelp", first)).requests, []);
  await error("acceptNearbyHelp", first, {...respond, accept: false}, "NOT_FOUND");
});

test("Confirmed account deletion removes private data and only the user's Nearby Help records", async () => {
  const [token, neighborToken] = await Promise.all([account(), account()]);
  const owner = uid(token);
  const neighbor = uid(neighborToken);
  const data = {confirm: true, expectedOwner: owner};
  const ref = (collection, id) => getFirestore().collection(collection).doc(id);
  const communityRef = (collection, id) => db.collection(collection).doc(id);
  const own = [
    ref("users", owner), ref("users", owner).collection("emergency_contacts").doc("saved"),
    ref("sos_alerts", owner), ref("emergency_alerts", owner),
    ref("emergency_responses", owner), ref("emergency_responses", `${owner}-reply`),
    communityRef("communityHelpers", owner), communityRef("communityInstallations", owner),
    communityRef("communityAlerts", owner), communityRef("mapsQuota", owner),
  ];
  const shared = communityRef("communityAlerts", neighbor);
  const neighborProfile = ref("users", neighbor);
  const neighborInstallation = communityRef("communityInstallations", neighbor);
  const bucket = getStorage().bucket(`${project}.appspot.com`);
  const ownerPhoto = bucket.file(`profile_pictures/${owner}.jpg`);
  const neighborPhoto = bucket.file(`profile_pictures/${neighbor}.jpg`);
  const expired = Timestamp.fromMillis(Date.now() - 1000);
  await Promise.all([
    ...own.map(doc => doc.set({userId: owner, owner, closed: true, expiresAt: expired,
      ...(doc.id === `${owner}-reply` && {alertId: owner, responderId: neighbor}),
      ...(doc.id === owner && doc.parent.id === "emergency_responses" && {responderId: owner})})),
    shared.set({owner: neighbor, closed: true, expiresAt: expired,
      invited: [owner, neighbor], accepted: [owner, neighbor],
      acceptanceSessions: {[owner]: "old", [neighbor]: "retained"},
      push: {accepted: [owner, neighbor], complete: true}}),
    neighborProfile.set({displayName: "Kept"}),
    neighborInstallation.set({owner: neighbor, token: "kept"}),
    ownerPhoto.save("deletion fixture", {resumable: false}),
    neighborPhoto.save("preserved fixture", {resumable: false}),
  ]);

  await error("requestAccountDeletion", null, data, "UNAUTHENTICATED");
  await error("requestAccountDeletion", neighborToken, data, "PERMISSION_DENIED");
  await error("requestAccountDeletion", token, {...data, confirm: false}, "PERMISSION_DENIED");
  assert.deepEqual(await result("requestAccountDeletion", token, data), {accepted: true});

  const marker = ref("accountDeletions", owner);
  const deadline = Date.now() + 45000;
  while (!(await marker.get()).get("completedAt")) {
    assert.ok(Date.now() < deadline, "Account deletion did not finish");
    await new Promise(resolve => setTimeout(resolve, 300));
  }
  for (const doc of await Promise.all(own.map(doc => doc.get()))) {
    assert.equal(doc.exists, false, `Retained ${doc.ref.path}`);
  }
  const remaining = (await shared.get()).data();
  assert.deepEqual(remaining.invited, [neighbor]);
  assert.deepEqual(remaining.accepted, [neighbor]);
  assert.deepEqual(remaining.acceptanceSessions, {[neighbor]: "retained"});
  assert.deepEqual(remaining.push.accepted, [neighbor]);
  assert.equal((await neighborProfile.get()).get("displayName"), "Kept");
  assert.equal((await neighborInstallation.get()).get("token"), "kept");
  assert.deepEqual(await ownerPhoto.exists(), [false]);
  assert.deepEqual(await neighborPhoto.exists(), [true]);
  await assert.rejects(getAuth().getUser(owner), {code: "auth/user-not-found"});
  assert.equal((await getAuth().getUser(neighbor)).uid, neighbor);
});

test("Nearby Help sends push only to the current opted-in installation", async () => {
  const [first, second] = await Promise.all([account(), account()]);
  const owner = uid(first);
  const other = uid(second);
  const installationId = randomUUID();
  const nearby = [41.25, 4.36];
  const availability = {latitude: nearby[0], longitude: nearby[1], accuracy: 10, available: true,
    installationId};
  const targets = () => nearbyPushTargets(db, [owner, other], nearby, 800);
  const targetTokens = async () => (await targets()).map(target => target.token);
  const sync = (accountToken, data) => result("syncHelperPushRegistration", accountToken,
    {installationId, expectedOwner: uid(accountToken), ...data});

  assert.deepEqual(await sync(first, {checkOnly: true}), {eligible: false});
  const {expiresAt} = await result("setHelperAvailability", first, {...availability, token: "initial"});
  const [initial] = await targets();
  assert.equal(initial.token, "initial");
  assert.deepEqual(await sync(first, {checkOnly: true}), {eligible: true});
  await error("syncHelperPushRegistration", first,
    {installationId, expectedOwner: other, token: "wrong-account"}, "PERMISSION_DENIED");
  await sync(first, {token: "rotated"});
  assert.equal((await initial.ref.get()).get("expiresAt").toMillis(), expiresAt);
  assert.deepEqual(await targetTokens(), ["rotated"]);
  assert.deepEqual(await nearbyPushTargets(db, [owner], [41.35, 4.36], 800), []);
  assert.deepEqual(await nearbyPushTargets(db, [owner], nearby, 800, expiresAt), []);
  await removeRejectedToken(db, initial);
  assert.deepEqual(await targetTokens(), ["rotated"]);
  const [rotated] = await targets();
  await removeRejectedToken(db, rotated);
  assert.deepEqual(await targetTokens(), []);
  await sync(first, {token: "rotated"});
  await result("setHelperAvailability", first, {available: false, thisDeviceOnly: true,
    installationId: randomUUID()});
  assert.deepEqual(await targetTokens(), ["rotated"]);

  const otherInstallationId = randomUUID();
  const otherDevice = {...availability, installationId: otherInstallationId, token: "other-device"};
  await result("setHelperAvailability", first, otherDevice);
  assert.equal((await initial.ref.get()).exists, false);
  const [moved] = await targets();
  assert.equal(moved.token, "other-device");
  await result("setHelperAvailability", first, {...availability, token: "rotated"});
  assert.equal((await moved.ref.get()).exists, false);

  assert.deepEqual(await sync(second, {checkOnly: true}), {eligible: false});
  assert.deepEqual(await targetTokens(), []);
  assert.deepEqual(await sync(first, {token: "late-first-account"}), {eligible: false});
  await result("setHelperAvailability", second, {...availability, token: "second-account"});
  assert.deepEqual(await sync(first, {token: "late-first-account"}), {eligible: false});
  assert.deepEqual(await nearbyPushTargets(db, [owner], nearby, 800), []);
  assert.deepEqual(await targetTokens(), ["second-account"]);
  await result("setHelperAvailability", first, otherDevice);
  assert.equal((await initial.ref.get()).get("token"), "second-account");
  await result("setHelperAvailability", first, {available: false,
    installationId: otherInstallationId, thisDeviceOnly: true});
  assert.deepEqual(await targetTokens(), ["second-account"]);
  await result("setHelperAvailability", second, {available: false, installationId, thisDeviceOnly: true});
  assert.deepEqual(await targetTokens(), []);
});

test("A participant block revokes directions and prevents future matching", async () => {
  const [owner, first, second, unrelated] = await Promise.all([account(), account(), account(), account()]);
  const at = {latitude: -41.28, longitude: 174.77, accuracy: 10};
  await Promise.all([first, second].map(helper =>
    result("setHelperAvailability", helper, {...at, available: true})));
  const key = randomUUID();
  const {id} = await result("requestNearbyHelp", owner, {...at, id: key});
  const accept = {...at, id};
  await result("acceptNearbyHelp", first, accept);
  await result("acceptNearbyHelp", second, accept);
  const [alert] = (await result("listNearbyHelp", owner)).requests;
  assert.equal(alert.acceptedParticipants.length, 2);
  await error("submitNearbyConcern", unrelated, {id, action: "block"}, "NOT_FOUND");
  assert.deepEqual(await result("submitNearbyConcern", first,
    {id, action: "report", reason: "unsafe-conduct"}), {saved: true});
  assert.deepEqual(await result("submitNearbyConcern", first, {id, action: "block"}), {saved: true});
  await error("acceptNearbyHelp", first, {...accept, accept: false}, "NOT_FOUND");
  await error("acceptNearbyHelp", second, {...accept, accept: false}, "FAILED_PRECONDITION");
  assert.deepEqual((await result("listNearbyHelp", first)).requests, []);
  assert.equal((await result("listNearbyHelp", owner)).requests[0].helperCount, 1);
  await result("closeNearbyHelp", owner, {id: key});
  const next = await result("requestNearbyHelp", owner, {...at, id: randomUUID()});
  assert.equal(next.invitedCount, 1);
  await Promise.all([first, second].map(helper => result("setHelperAvailability", helper, {available: false})));
});

test("Nearby SOS matches consenting locals, gates directions, and revokes access", async () => {
  const [requester, first, second, far, unverified] = await Promise.all([
    account(), account(), account(), account(), account(false),
  ]);
  const availability = {...location, available: true};
  await error("setHelperAvailability", null, availability, "UNAUTHENTICATED");
  await error("setHelperAvailability", unverified, availability, "PERMISSION_DENIED");
  await error("setHelperAvailability", first, {...availability, accuracy: 1000}, "INVALID_ARGUMENT");
  await Promise.all([
    result("setHelperAvailability", requester, availability),
    result("setHelperAvailability", first, availability),
    result("setHelperAvailability", second, {...availability, latitude: 28.613}),
    result("setHelperAvailability", far, {...availability, latitude: 28.66}),
  ]);
  const geohash = geohashForLocation([location.latitude, location.longitude]);
  const brokenProfiles = [
    {geohash, location: null, expiresAt: Timestamp.fromMillis(Date.now() + 60000)},
    {geohash, location: [location.latitude, location.longitude]},
  ];
  await Promise.all(brokenProfiles.map(profile =>
    db.collection("communityHelpers").doc(randomUUID()).set(profile)));

  const key = randomUUID();
  await error("requestNearbyHelp", requester,
    {id: key, expectedOwner: "another-account", ...location}, "PERMISSION_DENIED");
  const oldStartedAt = Date.now() - 6 * 60 * 1000;
  await error("requestNearbyHelp", requester, {id: key, startedAt: oldStartedAt, ...location},
    "FAILED_PRECONDITION");
  await error("requestNearbyHelp", requester, {id: key, startedAt: Date.now() + 180000, ...location},
    "INVALID_ARGUMENT");
  const startedAt = Date.now() - 25 * 1000;
  const incident = await result("requestNearbyHelp", requester, {id: key, startedAt, ...location});
  assert.equal(incident.expiresAt, startedAt + 15 * 60 * 1000);
  assert.equal(incident.invitedCount, 2);
  const retried = await result("requestNearbyHelp", requester,
    {id: key, startedAt: oldStartedAt, ...location});
  assert.equal(retried.id, incident.id);
  assert.equal(retried.expiresAt, incident.expiresAt);
  await error("requestNearbyHelp", requester, {id: randomUUID(), ...location}, "RESOURCE_EXHAUSTED");
  assert.equal((await result("listNearbyHelp", far)).requests.length, 0);
  const [preview] = (await result("listNearbyHelp", first)).requests;
  await error("listNearbyHelp", first, {expectedOwner: "other-account"}, "PERMISSION_DENIED");
  assert.equal(preview.id, incident.id);
  assert.equal(preview.latitude, undefined);
  assert.equal(preview.requestKey, null);
  assert.equal(preview.activeHelperCount, undefined);
  assert.equal((await result("listNearbyHelp", requester)).requests[0].activeHelperCount, 0);

  const accept = {id: incident.id, ...location};
  const directions = {...accept, accept: false};
  await error("acceptNearbyHelp", first, {...accept, expectedOwner: "other-account"}, "PERMISSION_DENIED");
  await error("acceptNearbyHelp", far, accept, "NOT_FOUND");
  await error("acceptNearbyHelp", second, {...accept, latitude: 28.66}, "FAILED_PRECONDITION");
  const firstAccepted = await result("acceptNearbyHelp", first, accept);
  assert.equal(firstAccepted.helperCount, 1);
  assert.equal((await result("listNearbyHelp", requester)).requests[0].activeHelperCount, 1);
  assert.equal((await result("acceptNearbyHelp", first, accept)).helperCount, 1);
  await error("acceptNearbyHelp", first, directions, "FAILED_PRECONDITION");
  await result("acceptNearbyHelp", second, accept);
  const [paired] = (await result("listNearbyHelp", requester)).requests;
  assert.equal(paired.activeHelperCount, 2);
  assert.equal(paired.needsBuddy, false);
  await result("setHelperAvailability", first, availability);
  assert.equal((await result("listNearbyHelp", first)).requests[0].accepted, true);
  assert.equal((await result("listNearbyHelp", requester)).requests[0].activeHelperCount, 2);
  assert.equal((await result("listNearbyHelp", first)).requests[0].needsBuddy, false);
  assert.notDeepEqual(firstAccepted.approximateArea,
    {latitude: location.latitude, longitude: location.longitude, radiusMetres: 400});
  const share = {id: incident.id, participant: participantRef(incident.id, uid(first))};
  await error("acceptNearbyHelp", first, directions, "PERMISSION_DENIED");
  await error("setNearbyPinSharing", first, share, "NOT_FOUND");
  await result("setNearbyPinSharing", requester, share);
  await error("acceptNearbyHelp", second, directions, "PERMISSION_DENIED");
  assert.deepEqual(await result("acceptNearbyHelp", first, directions), {
    latitude: location.latitude, longitude: location.longitude,
  });
  await result("setNearbyPinSharing", requester, {...share, participant: null});
  await error("acceptNearbyHelp", first, directions, "PERMISSION_DENIED");
  await result("setNearbyPinSharing", requester, share);
  await result("setHelperAvailability", second, {...availability, latitude: 28.66});
  const [moved] = (await result("listNearbyHelp", requester)).requests;
  assert.equal(moved.helperCount, 2);
  assert.equal(moved.activeHelperCount, 1);
  assert.equal(moved.needsBuddy, true);
  await error("acceptNearbyHelp", first, directions, "FAILED_PRECONDITION");
  const oldAvailability = (await result("listNearbyHelp", second)).availabilityId;
  await result("setHelperAvailability", second,
    {available: false, expectedAvailabilityId: oldAvailability});
  assert.equal((await result("listNearbyHelp", first)).requests[0].needsBuddy, true);
  assert.equal((await result("listNearbyHelp", requester)).requests[0].activeHelperCount, 1);
  await error("acceptNearbyHelp", first, directions, "FAILED_PRECONDITION");
  const newAvailability = (await result("setHelperAvailability", second, availability)).availabilityId;
  assert.notEqual(newAvailability, oldAvailability);
  await result("setHelperAvailability", second,
    {available: false, expectedAvailabilityId: oldAvailability});
  assert.equal((await result("listNearbyHelp", second)).availabilityId, newAvailability);
  const [returned] = (await result("listNearbyHelp", second)).requests;
  assert.equal(returned.accepted, false);
  assert.equal((await result("listNearbyHelp", requester)).requests[0].activeHelperCount, 1);
  await error("acceptNearbyHelp", second, directions, "FAILED_PRECONDITION");
  await error("acceptNearbyHelp", first, directions, "FAILED_PRECONDITION");
  await result("acceptNearbyHelp", second, accept);
  assert.equal((await result("listNearbyHelp", requester)).requests[0].activeHelperCount, 2);
  await db.collection("communityHelpers").doc(uid(second)).update({
    expiresAt: Timestamp.fromMillis(Date.now() - 1000),
  });
  await result("setHelperAvailability", second, availability);
  assert.equal((await result("listNearbyHelp", second)).requests[0].accepted, false);
  assert.equal((await result("listNearbyHelp", requester)).requests[0].activeHelperCount, 1);
  await result("setHelperAvailability", first, {...availability, installationId: randomUUID()});
  assert.equal((await result("listNearbyHelp", first)).requests[0].accepted, false);
  assert.equal((await result("listNearbyHelp", requester)).requests[0].activeHelperCount, 0);
  await error("closeNearbyHelp", requester,
    {id: key, expectedOwner: "another-account"}, "PERMISSION_DENIED");
  await result("closeNearbyHelp", requester, {id: key});
  await result("closeNearbyHelp", requester, {id: key});
  const closedDoc = (await db.collection("communityAlerts").doc(incident.id).get()).data();
  assert.deepEqual(Object.keys(closedDoc).sort(), ["closed", "expiresAt", "owner"]);
  assert.equal(closedDoc.owner, uid(requester));
  assert.equal(closedDoc.closed, true);
  assert.equal(closedDoc.expiresAt.toMillis(), incident.expiresAt);
  await error("acceptNearbyHelp", first, directions, "NOT_FOUND");
  assert.deepEqual((await result("listNearbyHelp", first)).requests, []);
  await error("requestNearbyHelp", requester, {id: key, ...location}, "FAILED_PRECONDITION");

  // If a cancellation reaches Firebase before the create request, it still wins.
  const cancelledFirst = randomUUID();
  await result("closeNearbyHelp", requester, {id: cancelledFirst});
  await error("requestNearbyHelp", requester, {id: cancelledFirst, ...location}, "FAILED_PRECONDITION");

  // A fresh emergency can follow a confirmed close. Concurrent requests share the same limit.
  const nextKeys = [randomUUID(), randomUUID()];
  const next = await Promise.all(nextKeys.map(id =>
    call("requestNearbyHelp", requester, {id, ...location})));
  const acceptedIndex = next.findIndex(response => response.result?.id);
  assert.notEqual(acceptedIndex, -1, JSON.stringify(next));
  assert.equal(next[1 - acceptedIndex].error?.status, "RESOURCE_EXHAUSTED", JSON.stringify(next));
  assert.equal(next[1 - acceptedIndex].error?.details?.reason, "nearby-request-limit");
  const nextKey = nextKeys[acceptedIndex];
  const secondIncident = next[acceptedIndex].result;
  assert.notEqual(secondIncident.id, incident.id);
  assert.equal((await result("requestNearbyHelp", requester, {id: nextKey, ...location})).id,
    secondIncident.id);
  await result("closeNearbyHelp", requester, {id: nextKey});
  await error("requestNearbyHelp", requester, {id: randomUUID(), ...location}, "RESOURCE_EXHAUSTED");

  const sender = db.collection("communitySenders").doc(uid(requester));
  await sender.update({previous: Timestamp.fromMillis(Date.now() - 121000)});
  const afterWindow = await result("requestNearbyHelp", requester, {id: randomUUID(), ...location});
  assert.notEqual(afterWindow.id, secondIncident.id);
});
