const {distanceBetween} = require("geofire-common");
const {Timestamp} = require("firebase-admin/firestore");
const {withoutBlocked} = require("./nearby_safety");
const {dutyFor} = require("./staffed_places");
const {dispatchAllowed, eligibleRecipient} = require("./pilot_policy");

function active(data, now = Date.now()) {
  return Boolean(data && !data.closed && data.expiresAt instanceof Timestamp &&
    data.expiresAt.toMillis() > now);
}

function validLocation(location) {
  return Array.isArray(location) && location.length === 2 &&
    Number.isFinite(location[0]) && Math.abs(location[0]) <= 90 &&
    Number.isFinite(location[1]) && Math.abs(location[1]) <= 180;
}

function distanceMeters(first, second) {
  return validLocation(first) && validLocation(second)
    ? distanceBetween(first, second) * 1000
    : Infinity;
}

async function nearbyPushTargets(db, invited, location, radius, now = Date.now(), owner, tx = null) {
  if (!dispatchAllowed(owner)) return [];
  const get = ref => tx ? tx.get(ref) : ref.get();
  const getAll = (...refs) => tx ? tx.getAll(...refs) : db.getAll(...refs);
  if ((await get(db.collection("accountDeletions").doc(owner))).exists) return [];
  const candidates = await withoutBlocked(db, owner,
    [...new Set(invited.filter(uid => uid !== owner && dispatchAllowed(uid)))], tx);
  if (!candidates.length) return [];
  const helpers = await getAll(...candidates.map(uid => db.collection("communityHelpers").doc(uid)));
  const deletions = await getAll(...candidates.map(uid => db.collection("accountDeletions").doc(uid)));
  const approved = await Promise.all(helpers.map(doc => dutyFor(db, doc.id, now, tx)));
  const inRange = helpers.filter((doc, index) => {
    const helper = doc.data();
    const duty = approved[index];
    return !deletions[index].exists && duty?.id === helper?.venue &&
      ["staff", "volunteer"].includes(duty?.role) && active(helper, now) &&
      helper.pilotConsent === true && helper.installationId &&
      distanceMeters(helper.location, location) <= radius;
  });
  if (!inRange.length) return [];
  const ids = [...new Set(inRange.map(doc => doc.get("installationId")))];
  const installations = await getAll(...ids.map(id => db.collection("communityInstallations").doc(id)));
  const byId = new Map(installations.map(doc => [doc.id, doc]));
  const byToken = new Map();
  for (const helper of inRange) {
    const installation = byId.get(helper.get("installationId"));
    const registration = installation?.data();
    if (!eligibleRecipient(helper.id, helper.data(), registration, now) || !registration.token) continue;
    // Duplicate token across accounts is ambiguous; suppress both instead of sending to the wrong owner.
    if (byToken.has(registration.token)) byToken.set(registration.token, null);
    else byToken.set(registration.token, {token: registration.token, owner: helper.id, ref: installation.ref});
  }
  return [...byToken.values()].filter(Boolean);
}

async function removeRejectedToken(db, target) {
  await db.runTransaction(async tx => {
    const registration = (await tx.get(target.ref)).data();
    if (registration?.owner === target.owner && registration.token === target.token) {
      tx.update(target.ref, {token: null});
    }
  });
}

module.exports = {active, validLocation, distanceMeters, nearbyPushTargets, removeRejectedToken};
