const {createHash, randomUUID} = require("node:crypto");
const {cert, initializeApp} = require("firebase-admin/app");
const {getFirestore, Timestamp} = require("firebase-admin/firestore");
const {getMessaging} = require("firebase-admin/messaging");
const {onCall, HttpsError} = require("firebase-functions/v2/https");
const {onDocumentCreated, onDocumentUpdated, onDocumentWritten} = require("firebase-functions/v2/firestore");
const {geohashForLocation, geohashQueryBounds} = require("geofire-common");
const {active, validLocation, distanceMeters} = require("./push_targets");
const {deliverNearbyPush} = require("./nearby_push");
const {requestAccountDeletion, processAccountDeletion, requireOpenAccount} = require("./account_deletion");
const {applyConcern, blockRef, excludedPeers, participantRef, withoutBlocked} = require("./nearby_safety");
const {dutyFor} = require("./staffed_places");
const {staffedPilotEnabled, pilotMember, verifiedPilot, eligibleAlert} = require("./pilot_policy");
const {initialPush} = require("./nearby_outbox");
const {reconcileNearbyOnce} = require("./nearby_reconcile");

const standalone = process.env.GUARDIAN_STANDALONE === "true";
const serviceAccount = standalone && process.env.GUARDIAN_FIREBASE_SERVICE_ACCOUNT_JSON;
if (serviceAccount) {
  try {
    const account = JSON.parse(serviceAccount);
    if (!process.env.GCLOUD_PROJECT || account.project_id !== process.env.GCLOUD_PROJECT) {
      throw new Error();
    }
    initializeApp({projectId: account.project_id, credential: cert(account)});
  } catch {
    throw new Error("Set valid Guardian Firebase credentials that match GCLOUD_PROJECT.");
  }
} else {
  initializeApp();
}
exports.requestAccountDeletion = requestAccountDeletion;
exports.processAccountDeletion = processAccountDeletion;
const db = standalone ? getFirestore() : getFirestore("community");
const helpers = db.collection("communityHelpers");
const installations = db.collection("communityInstallations");
const alerts = db.collection("communityAlerts");
const senders = db.collection("communitySenders");
const radius = 800;
const sessionMs = 15 * 60 * 1000;
const dispatchWindowMs = 5 * 60 * 1000;
const senderWindowMs = 2 * 60 * 1000;
const buddyCount = 2;
const maxInvites = 25;

function authenticated(request, {checkApp = true} = {}) {
  if (!request.auth || request.auth.token.firebase?.sign_in_provider === "anonymous") {
    throw new HttpsError("unauthenticated", "Sign in to use Nearby Help.");
  }
  if (checkApp && process.env.GUARDIAN_ENFORCE_APP_CHECK === "true" && !request.app) {
    throw new HttpsError("failed-precondition", "Open Guardian from a supported app or browser and try again.");
  }
  return request.auth.uid;
}

function requirePilot(uid, token, {dispatch = false} = {}) {
  if (!pilotMember(uid)) throw new HttpsError("permission-denied", "Nearby Help is available to invited pilot accounts.", {reason: "nearby-invite-required"});
  if (dispatch && !staffedPilotEnabled()) throw new HttpsError("failed-precondition", "Nearby Help dispatch is paused.", {reason: "nearby-dispatch-paused"});
  if (dispatch && !verifiedPilot(uid, token)) throw new HttpsError("permission-denied", "Verify your email or phone before requesting Nearby Help.", {reason: "nearby-verification-required"});
}

function verifiedHelper(request) {
  const uid = authenticated(request);
  const auth = request.auth.token;
  if (!auth.email_verified && !auth.phone_number) {
    throw new HttpsError("permission-denied", "Verify your email before volunteering.");
  }
  return uid;
}

function requireExpectedAccount(request, uid) {
  if (request.data?.expectedOwner != null && request.data.expectedOwner !== uid) {
    throw new HttpsError("permission-denied", "The signed-in account changed.");
  }
}

function documentId(uid, key) {
  return createHash("sha256").update(uid + ":" + key).digest("hex");
}

function point(value) {
  const {latitude, longitude, accuracy} = value ?? {};
  if (!Number.isFinite(latitude) || Math.abs(latitude) > 90 ||
      !Number.isFinite(longitude) || Math.abs(longitude) > 180 ||
      !Number.isFinite(accuracy) || accuracy < 0 || accuracy > 200) {
    throw new HttpsError("invalid-argument", "A recent, accurate location is required.");
  }
  return [latitude, longitude];
}

function alertKey(value) {
  if (typeof value !== "string" || !/^[a-z0-9-]{10,48}$/i.test(value)) {
    throw new HttpsError("invalid-argument", "Invalid alert ID.");
  }
  return value;
}

function alertView(doc, uid, {accepted = false, needsBuddy, activeHelperCount} = {}) {
  const data = doc.data();
  const owner = data.owner === uid;
  return {
    id: doc.id,
    expiresAt: data.expiresAt.toMillis(),
    accepted,
    ...(!owner && validLocation(data.location) ? {
      approximateArea: approximateArea(data.location),
      pinShared: false,
    } : {}),
    helperCount: data.accepted.length,
    ...(owner && activeHelperCount != null ? {activeHelperCount} : {}),
    invitedCount: owner ? data.invited.length : null,
    ...(owner && data.accepted.length ? {
      acceptedParticipants: data.accepted.map(helper => participantRef(doc.id, helper)),
    } : {}),
    requestKey: owner ? data.requestKey : null,
    needsBuddy: needsBuddy ?? (data.accepted.length < buddyCount),
    ...(owner && {extended: data.extended === true,
      pushProviderAcceptedCount: (data.push?.accepted ?? []).filter(id => data.invited.includes(id)).length,
      pushUncertainCount: (data.push?.uncertain ?? []).filter(id => data.invited.includes(id)).length,
      pushDeviceDeliveryConfirmed: false}),
  };
}

function approximateArea([latitude, longitude]) {
  const centre = (value, limit) => Math.min(limit - 0.0025,
    Math.max(-limit + 0.0025, Math.floor(value / 0.005) * 0.005 + 0.0025));
  return {latitude: centre(latitude, 90), longitude: centre(longitude, 180), radiusMetres: 400};
}

function coarsePoint(location) {
  const area = approximateArea(location);
  return [area.latitude, area.longitude];
}

function installationKey(value) {
  if (typeof value !== "string" ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value)) {
    throw new HttpsError("invalid-argument", "Invalid installation.");
  }
  return value.toLowerCase();
}

function notificationToken(value) {
  if (value != null && (typeof value !== "string" || !value.trim() || value.length > 4096)) {
    throw new HttpsError("invalid-argument", "Invalid notification token.");
  }
  return value ?? null;
}

function availabilityId(profile) {
  return profile.sessionId ?? `legacy-${profile.expiresAt.toMillis()}`;
}

async function eligibleProfiles(profiles, now, tx = null) {
  const current = await Promise.all(profiles.map(async doc => {
    const profile = doc.data();
    if (!active(profile, now) || profile.pilotConsent !== true || !pilotMember(doc.id)) return false;
    const duty = await dutyFor(db, doc.id, now, tx);
    return duty?.id === profile.venue && ["staff", "volunteer"].includes(duty?.role);
  }));
  return profiles.filter((_, index) => current[index]);
}

exports.setHelperAvailability = onCall({maxInstances: 20}, async (request) => {
  const uid = authenticated(request);
  requireExpectedAccount(request, uid);
  const helper = helpers.doc(uid);
  const id = request.data?.installationId == null ? null : installationKey(request.data.installationId);
  if (request.data?.available === false) {
    await db.runTransaction(async tx => {
      await requireOpenAccount(db, uid, tx);
      const profile = (await tx.get(helper)).data();
      if (!profile || (request.data.thisDeviceOnly && id !== profile.installationId)) return;
      const expected = request.data.expectedAvailabilityId;
      if (expected != null && availabilityId(profile) !== expected) return;
      const installation = profile.installationId ? installations.doc(profile.installationId) : null;
      const binding = installation ? (await tx.get(installation)).data() : null;
      tx.delete(helper);
      if (binding?.owner === uid) tx.delete(installation);
    });
    return {expiresAt: null};
  }

  verifiedHelper(request);
  requirePilot(uid, request.auth.token, {dispatch: true});
  if (request.data?.available !== true) throw new HttpsError("invalid-argument", "Explicit availability consent is required.");
  const token = notificationToken(request.data?.token);
  if (token && !id) throw new HttpsError("invalid-argument", "An installation is required for push.");
  const newSessionId = randomUUID();
  return db.runTransaction(async tx => {
    await requireOpenAccount(db, uid, tx);
    const duty = await dutyFor(db, uid, Date.now(), tx);
    if (!["staff", "volunteer"].includes(duty?.role)) {
      throw new HttpsError("permission-denied", "A current partner duty shift is required.");
    }
    const location = coarsePoint([duty.place.latitude, duty.place.longitude]);
    const profile = (await tx.get(helper)).data();
    const previousId = profile?.installationId;
    if (previousId && previousId !== id) {
      const previous = installations.doc(previousId);
      if ((await tx.get(previous)).get("owner") === uid) tx.delete(previous);
    }
    const now = Date.now();
    const expiresAt = Timestamp.fromMillis(Math.min(now + sessionMs, duty?.until ?? Infinity));
    const sessionId = active(profile, now) && (profile.installationId ?? null) === id
      ? profile.sessionId ?? newSessionId
      : newSessionId;
    tx.set(helper, {
      location, geohash: geohashForLocation(location), installationId: id, expiresAt, sessionId,
      venue: duty.id, pilotConsent: true, matchPending: true,
    });
    if (id) tx.set(installations.doc(id), {owner: uid, token, expiresAt, sessionId, pilotConsent: true});
    return {expiresAt: expiresAt.toMillis(), availabilityId: sessionId};
  });
});

exports.syncHelperPushRegistration = onCall({maxInstances: 20}, async request => {
  const uid = authenticated(request);
  if (request.data?.expectedOwner !== uid) {
    throw new HttpsError("permission-denied", "The signed-in account changed.");
  }
  if (!staffedPilotEnabled() || !pilotMember(uid)) return {eligible: false};
  const id = installationKey(request.data?.installationId);
  const token = notificationToken(request.data?.token);
  const installation = installations.doc(id);
  return db.runTransaction(async tx => {
    await requireOpenAccount(db, uid, tx);
    const [bindingDoc, profileDoc] = await Promise.all([tx.get(installation), tx.get(helpers.doc(uid))]);
    const binding = bindingDoc.data();
    const profile = profileDoc.data();
    if (binding && binding.owner !== uid) {
      // A different account is now using this installation. It must opt in separately.
      if (request.data.checkOnly === true) tx.delete(installation);
      return {eligible: false};
    }
    const duty = await dutyFor(db, uid, Date.now(), tx);
    if (!active(binding) || !active(profile) || profile.installationId !== id ||
        profile.pilotConsent !== true || binding.pilotConsent !== true || binding.sessionId !== profile.sessionId ||
        duty?.id !== profile.venue || !["staff", "volunteer"].includes(duty?.role)) {
      return {eligible: false};
    }
    if (request.data.checkOnly === true) return {eligible: true};
    if (binding.token !== token) tx.update(installation, {token});
    return {eligible: true};
  });
});

async function previousDispatch(uid, history, now, readAlert) {
  const recent = timestamp => timestamp instanceof Timestamp &&
    now - timestamp.toMillis() < senderWindowMs;
  if (!recent(history?.last)) return null;
  const id = history.lastAlertId;
  if (!recent(history.previous) && typeof id === "string" && /^[0-9a-f]{64}$/.test(id)) {
    const alert = (await readAlert(alerts.doc(id))).data();
    if (alert?.owner === uid && alert.closed === true) return history.last;
  }
  throw new HttpsError("resource-exhausted",
    "A recent Nearby Help request is still active or the short request limit was reached.",
    {reason: "nearby-request-limit"});
}

async function closestHelpers(location, owner) {
  const [excluded, results] = await Promise.all([
    excludedPeers(db, owner),
    Promise.all(geohashQueryBounds(location, radius).map(([start, end]) =>
      helpers.orderBy("geohash").startAt(start).endAt(end).get())),
  ]);
  const candidates = new Map();
  const now = Date.now();
  for (const result of results) {
    for (const doc of result.docs) {
      const helper = doc.data();
      if (doc.id === owner || excluded.has(doc.id) || !active(helper, now) || helper.pilotConsent !== true || !pilotMember(doc.id)) continue;
      const meters = distanceMeters(location, helper.location);
      if (meters <= radius) candidates.set(doc.id, meters);
    }
  }
  return [...candidates].sort((a, b) => a[1] - b[1]).slice(0, maxInvites).map(([id]) => id);
}

async function addNearbyInvites(target, candidates) {
  if (!candidates.length) return;
  await db.runTransaction(async tx => {
    const data = (await tx.get(target)).data();
    if (!eligibleAlert(data) || data.invited.length >= maxInvites) return;
    const pending = await withoutBlocked(db, data.owner,
      candidates.filter(uid => uid !== data.owner && !data.invited.includes(uid)), tx);
    if (!pending.length) return;
    const profiles = await tx.getAll(...pending.map(uid => helpers.doc(uid)));
    const now = Date.now();
    if (!eligibleAlert(data, now)) return;
    const eligible = await eligibleProfiles(profiles, now, tx);
    const added = eligible.filter(doc => availableNear(doc.data(), data.location, now))
      .slice(0, maxInvites - data.invited.length).map(doc => doc.id);
    if (!added.length) return;
    tx.update(target, {invited: [...data.invited, ...added], push: {...data.push, complete: false}});
  });
}

exports.requestNearbyHelp = onCall(async (request) => {
  const uid = authenticated(request);
  requirePilot(uid, request.auth.token, {dispatch: true});
  if (request.data?.pilotConsent !== true) {
    throw new HttpsError("failed-precondition", "Use Guardian 3.0 to request the staffed pilot explicitly.");
  }
  if (request.data?.expectedOwner != null && request.data.expectedOwner !== uid) {
    throw new HttpsError("permission-denied", "Sign in to the account that sent this SOS.");
  }
  await requireOpenAccount(db, uid);
  const key = alertKey(request.data?.id);
  const location = coarsePoint(point(request.data));
  const target = alerts.doc(documentId(uid, key));
  // The alert ID is stable across a retry after a lost response.
  const sender = senders.doc(uid);
  const [existing, recent] = await Promise.all([target.get(), sender.get()]);
  if (existing.exists) {
    if (!active(existing.data())) throw new HttpsError("failed-precondition", "This SOS has ended.");
    return alertView(existing, uid);
  }
  const requestedAt = request.data?.startedAt;
  const receivedAt = Date.now();
  if (requestedAt != null &&
      (!Number.isSafeInteger(requestedAt) || requestedAt <= 0 || requestedAt > receivedAt + 120000)) {
    throw new HttpsError("invalid-argument", "Invalid SOS start time.");
  }
  const startedAt = Math.min(receivedAt, requestedAt ?? receivedAt);
  if (receivedAt >= startedAt + dispatchWindowMs) {
    throw new HttpsError("failed-precondition", "The time to send this SOS has passed.");
  }
  await previousDispatch(uid, recent.data(), receivedAt, ref => ref.get());
  const invited = await closestHelpers(location, uid);
  return db.runTransaction(async (tx) => {
    await requireOpenAccount(db, uid, tx);
    const [previous, previousAlert] = await Promise.all([tx.get(sender), tx.get(target)]);
    if (previousAlert.exists) {
      if (!active(previousAlert.data())) throw new HttpsError("failed-precondition", "This SOS has ended.");
      return alertView(previousAlert, uid);
    }
    const createdAt = Date.now();
    if (createdAt >= startedAt + dispatchWindowMs) {
      throw new HttpsError("failed-precondition", "The time to send this SOS has passed.");
    }
    const last = await previousDispatch(uid, previous.data(), createdAt, ref => tx.get(ref));
    const permitted = await withoutBlocked(db, uid, invited, tx);
    const profiles = permitted.length ? await tx.getAll(...permitted.map(id => helpers.doc(id))) : [];
    const eligible = await eligibleProfiles(profiles, createdAt, tx);
    const currentInvites = eligible
      .filter(doc => availableNear(doc.data(), location, createdAt)).map(doc => doc.id);
    const data = {
      owner: uid, requestKey: key, location, geohash: geohashForLocation(location),
      invited: currentInvites, accepted: [], closed: false,
      pilotConsent: true, dispatchUntil: Timestamp.fromMillis(startedAt + dispatchWindowMs),
      push: initialPush(),
      expiresAt: Timestamp.fromMillis(startedAt + sessionMs),
    };
    tx.set(sender, {
      last: Timestamp.fromMillis(createdAt),
      lastAlertId: target.id,
      ...(last && {previous: last}),
      expiresAt: Timestamp.fromMillis(createdAt + sessionMs),
    });
    tx.create(target, data);
    return alertView({id: target.id, data: () => data}, uid);
  });
});

exports.notifyNearbyHelpers = onDocumentCreated(
  {document: "communityAlerts/{id}", database: "community", retry: true, timeoutSeconds: 60},
  async (event) => {
    if (!event.data) return;
    const alert = event.data.data();
    if (eligibleAlert(alert) && validLocation(alert.location) && alert.invited.length < buddyCount) {
      // A helper may have opted in between the initial search and the request commit.
      await addNearbyInvites(event.data.ref, await closestHelpers(alert.location, alert.owner));
    }
    await sendNearbyPush(event.data.ref);
  },
);

function sendNearbyPush(ref) {
  if (process.env.FIRESTORE_EMULATOR_HOST || !staffedPilotEnabled()) return;
  return deliverNearbyPush({
    db, ref, radius,
    send: message => getMessaging().sendEachForMulticast(message),
  });
}

exports.notifyAdditionalNearbyHelpers = onDocumentUpdated(
  {document: "communityAlerts/{id}", database: "community", retry: true, timeoutSeconds: 60},
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!eligibleAlert(after) || !after.invited.some(uid => !before?.invited?.includes(uid))) return;
    await sendNearbyPush(event.data.after.ref);
  },
);

exports.matchAvailableHelper = onDocumentWritten(
  {document: "communityHelpers/{uid}", database: "community", retry: true, timeoutSeconds: 60},
  async (event) => {
    const previous = event.data?.before.data();
    const helper = event.data?.after.data();
    if (!staffedPilotEnabled() || !pilotMember(event.params.uid) || helper?.pilotConsent !== true || !active(helper) || !validLocation(helper.location) ||
        (previous?.sessionId === helper.sessionId &&
          distanceMeters(previous?.location, helper.location) === 0)) return;
    await matchHelper(event.params.uid, helper);
  },
);

async function matchHelper(uid, helper) {
    if (!staffedPilotEnabled() || !pilotMember(uid) || helper?.pilotConsent !== true) return;
    const now = Timestamp.now();
    const results = await Promise.all(geohashQueryBounds(helper.location, radius).map(([start, end]) =>
      alerts.where("closed", "==", false)
        .where("geohash", ">=", start).where("geohash", "<=", end)
        .where("expiresAt", ">", now)
        .orderBy("geohash").orderBy("expiresAt").limit(maxInvites).get()));
    const targets = new Map();
    for (const result of results) {
      for (const doc of result.docs) {
        const alert = doc.data();
        if (!eligibleAlert(alert, now.toMillis()) || alert.owner === uid || alert.invited.includes(uid) ||
            alert.invited.length >= maxInvites || !availableNear(helper, alert.location, now.toMillis())) {
          continue;
        }
        targets.set(doc.id, doc.ref);
      }
    }
    await Promise.all([...targets.values()].slice(0, maxInvites).map(ref => addNearbyInvites(ref, [uid])));
}

// Only the standalone process consumes these workers.
if (standalone) {
  exports.standaloneWorkers = {matchHelper, sendNearbyPush,
    reconcileNearbyOnce: () => reconcileNearbyOnce({db, matchHelper, sendNearbyPush})};
}
exports.listNearbyHelp = onCall({maxInstances: 20}, async (request) => {
  const uid = authenticated(request);
  requireExpectedAccount(request, uid);
  if (!staffedPilotEnabled() || !pilotMember(uid)) return {availableUntil: null, availabilityId: null, requests: [], dispatchEnabled: false};
  await requireOpenAccount(db, uid);
  const [helper, invited, own, excluded] = await Promise.all([
    helpers.doc(uid).get(),
    alerts.where("invited", "array-contains", uid).where("expiresAt", ">", Timestamp.now()).get(),
    alerts.where("owner", "==", uid).where("expiresAt", ">", Timestamp.now()).get(),
    excludedPeers(db, uid),
  ]);
  const now = Date.now();
  const profile = helper.data();
  const duty = profile ? await dutyFor(db, uid, now) : null;
  const available = active(profile, now) && profile.pilotConsent === true &&
    duty?.id === profile.venue && ["staff", "volunteer"].includes(duty?.role);
  const nearby = available ? invited.docs.filter((doc) => {
    const alert = doc.data();
    return active(alert, now) && alert.pilotConsent === true && pilotMember(alert.owner) && !excluded.has(alert.owner) && availableNear(profile, alert.location, now);
  }) : [];
  const ownActive = own.docs.filter(doc => active(doc.data(), now) && doc.get("pilotConsent") === true);
  const buddyIds = nearby.flatMap(doc => {
    const alert = doc.data();
    return hasCurrentAcceptance(alert, uid, profile) ? alert.accepted.filter(id => id !== uid) : [];
  });
  const helperIds = [...new Set([...buddyIds, ...ownActive.flatMap(doc => doc.get("accepted"))])];
  const [profiles, blockedBuddies] = await Promise.all([
    helperIds.length ? db.getAll(...helperIds.map(id => helpers.doc(id))) : [],
    Promise.all(nearby.map(doc => {
      const alert = doc.data();
      return withoutBlocked(db, alert.owner, hasCurrentAcceptance(alert, uid, profile)
        ? alert.accepted.filter(id => id !== uid && !excluded.has(id))
        : []);
    })),
  ]);
  const byId = new Map((await eligibleProfiles(profiles, now)).map(doc => [doc.id, doc.data()]));
  return {
    availableUntil: available ? profile.expiresAt.toMillis() : null,
    availabilityId: available ? availabilityId(profile) : null,
    requests: [
      ...nearby.map((doc, index) => {
        const alert = doc.data();
        const accepted = hasCurrentAcceptance(alert, uid, profile);
        const hasBuddy = accepted && blockedBuddies[index].some(id =>
          availableAcceptance(alert, id, byId.get(id), now));
        return alertView(doc, uid, {accepted, needsBuddy: !hasBuddy});
      }),
      ...ownActive.map(doc => {
        const data = doc.data();
        const alert = {...data, invited: data.invited.filter(id => !excluded.has(id)),
          accepted: data.accepted.filter(id => !excluded.has(id))};
        const activeHelperCount = alert.accepted.filter(id =>
          availableAcceptance(alert, id, byId.get(id), now)).length;
        return alertView({id: doc.id, data: () => alert}, uid,
          {activeHelperCount, needsBuddy: activeHelperCount < buddyCount});
      }),
    ],
  };
});

function availableNear(profile, location, now) {
  return active(profile, now) && distanceMeters(profile.location, location) <= radius;
}

function hasCurrentAcceptance(alert, uid, profile) {
  return Boolean(profile?.sessionId && alert.acceptanceSessions?.[uid] === profile.sessionId);
}

function availableAcceptance(alert, uid, profile, now) {
  return hasCurrentAcceptance(alert, uid, profile) && availableNear(profile, alert.location, now);
}

exports.acceptNearbyHelp = onCall({maxInstances: 20}, async (request) => {
  const uid = verifiedHelper(request);
  requireExpectedAccount(request, uid);
  const id = request.data?.id;
  if (typeof id !== "string" || !/^[0-9a-f]{64}$/.test(id)) {
    throw new HttpsError("invalid-argument", "Invalid request ID.");
  }
  if (request.data?.withdraw !== true) requirePilot(uid, request.auth.token, {dispatch: true});
  if (request.data?.accept === false) {
    throw new HttpsError("permission-denied", "Volunteer location access has been removed.");
  }
  const target = alerts.doc(id);
  const newSessionId = randomUUID();
  return db.runTransaction(async (tx) => {
    await requireOpenAccount(db, uid, tx);
    const [doc, helper] = await Promise.all([tx.get(target), tx.get(helpers.doc(uid))]);
    const data = doc.data();
    const profile = helper.data();
    const now = Date.now();
    if (!active(data, now) || !data.invited.includes(uid)) {
      throw new HttpsError("not-found", "This request is no longer available.");
    }
    if ((await tx.get(blockRef(db, uid, data.owner))).exists) {
      throw new HttpsError("not-found", "This request is no longer available.");
    }
    if (request.data?.withdraw === true) {
      const acceptanceSessions = {...data.acceptanceSessions};
      delete acceptanceSessions[uid];
      tx.update(target, {accepted: data.accepted.filter((id) => id !== uid), acceptanceSessions,
        pinGrant: null});
      return {withdrawn: true};
    }
    const duty = await dutyFor(db, uid, now, tx);
    if (data.pilotConsent !== true || !pilotMember(data.owner) || !active(profile, now) || profile.pilotConsent !== true ||
        duty?.id !== profile.venue || !["staff", "volunteer"].includes(duty?.role)) {
      throw new HttpsError("failed-precondition", "A current availability and duty window is required.");
    }
    const sessionId = profile.sessionId ?? newSessionId;
    if (profile.sessionId == null) tx.update(helpers.doc(uid), {sessionId});
    if (!hasCurrentAcceptance(data, uid, profile)) {
      data.accepted = [...new Set([...data.accepted, uid])];
      tx.update(target, {accepted: data.accepted, acceptanceSessions: {
        ...data.acceptanceSessions, [uid]: sessionId,
      }});
    }
    return alertView({id: doc.id, data: () => data}, uid, {accepted: true});
  });
});

exports.setNearbyPinSharing = onCall(async request => {
  const uid = authenticated(request);
  requireExpectedAccount(request, uid);
  const {id, participant} = request.data ?? {};
  if (typeof id !== "string" || !/^[a-f0-9]{64}$/.test(id)) throw new HttpsError("invalid-argument", "Invalid request.");
  if (participant !== null) throw new HttpsError("permission-denied", "Volunteer location access has been removed.");
  const target = alerts.doc(id);
  await db.runTransaction(async tx => {
    await requireOpenAccount(db, uid, tx);
    const alert = (await tx.get(target)).data();
    if (!active(alert) || alert.owner !== uid) {
      throw new HttpsError("not-found", "This request is no longer available.");
    }
    tx.update(target, {pinGrant: null});
  });
  return {saved: true};
});

exports.submitNearbyConcern = onCall({maxInstances: 10}, async request => {
  const uid = authenticated(request);
  requireExpectedAccount(request, uid);
  await applyConcern(db, uid, request.data);
  return {saved: true};
});

exports.closeNearbyHelp = onCall(async (request) => {
  const uid = authenticated(request, {checkApp: !standalone});
  if (request.data?.expectedOwner != null && request.data.expectedOwner !== uid) {
    throw new HttpsError("permission-denied", "Sign in to the account that sent this SOS.");
  }
  const key = alertKey(request.data?.id);
  const target = alerts.doc(documentId(uid, key));
  await db.runTransaction(async (tx) => {
    await requireOpenAccount(db, uid, tx);
    const doc = await tx.get(target);
    // Keep the ID reserved for retries while removing the location and volunteer data.
    const expiresAt = doc.get("expiresAt");
    tx.set(target, {
      owner: uid,
      closed: true,
      outcome: doc.get("outcome") ?? (request.data?.outcome === "safe" ? "safe" : "cancelled"),
      expiresAt: expiresAt instanceof Timestamp
        ? expiresAt : Timestamp.fromMillis(Date.now() + sessionMs),
    });
  });
  return {closed: true};
});

exports.extendNearbyHelp = onCall(async request => {
  const uid = authenticated(request);
  requireExpectedAccount(request, uid);
  requirePilot(uid, request.auth.token, {dispatch: true});
  const target = alerts.doc(documentId(uid, alertKey(request.data?.id)));
  await db.runTransaction(async tx => {
    await requireOpenAccount(db, uid, tx);
    const data = (await tx.get(target)).data();
    if (!active(data) || data.owner !== uid) throw new HttpsError("not-found", "This request is no longer open.");
    if (!data.extended) tx.update(target, {
      extended: true,
      expiresAt: Timestamp.fromMillis(data.expiresAt.toMillis() + 5 * 60_000),
    });
  });
  return {extended: true};
});

exports.suspendNearbyHelp = onCall(async request => {
  const uid = verifiedHelper(request);
  requireExpectedAccount(request, uid);
  const id = request.data?.id;
  if (typeof id !== "string" || !/^[a-f0-9]{64}$/.test(id)) {
    throw new HttpsError("invalid-argument", "Invalid request.");
  }
  const target = alerts.doc(id);
  await db.runTransaction(async tx => {
    await requireOpenAccount(db, uid, tx);
    const duty = await dutyFor(db, uid, Date.now(), tx);
    const data = (await tx.get(target)).data();
    if (duty?.role !== "moderator" || !active(data) || data.owner === uid ||
        distanceMeters(coarsePoint([duty.place.latitude, duty.place.longitude]), data.location) > radius) {
      throw new HttpsError("not-found", "This request is unavailable.");
    }
    tx.set(target, {owner: data.owner, closed: true, outcome: "suspended", expiresAt: data.expiresAt});
  });
  return {suspended: true};
});
const {defineSecret} = require("firebase-functions/params");
const mapsKey = defineSecret("GOOGLE_MAPS_SERVER_KEY");

const {mapRequest, fetchMapData} = require("./google_maps");

exports.googleMapData = onCall({secrets: [mapsKey], maxInstances: 10}, async (request) => {
  const uid = authenticated(request);
  const googleRequest = mapRequest(request.data ?? {});

  const now = Date.now();
  const minute = Math.floor(now / 60000);
  const quota = db.collection("mapsQuota").doc(uid);
  await db.runTransaction(async (tx) => {
    await requireOpenAccount(db, uid, tx);
    const usage = (await tx.get(quota)).data();
    const count = usage?.minute === minute ? usage.count + 1 : 1;
    if (count > 30) throw new HttpsError("resource-exhausted", "Try Maps again in a minute.");
    tx.set(quota, {minute, count, expiresAt: Timestamp.fromMillis(now + 60 * 60 * 1000)});
  });

  return fetchMapData(googleRequest, mapsKey.value());
});
