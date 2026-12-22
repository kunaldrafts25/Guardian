const {getApp} = require("firebase-admin/app");
const {getAuth} = require("firebase-admin/auth");
const {FieldPath, FieldValue, getFirestore, Timestamp} = require("firebase-admin/firestore");
const {getStorage} = require("firebase-admin/storage");
const {onDocumentCreated} = require("firebase-functions/v2/firestore");
const {onCall, HttpsError} = require("firebase-functions/v2/https");

const collection = "accountDeletions";
const recentSeconds = 5 * 60;
const markerLifetime = 24 * 60 * 60 * 1000;
const pageSize = 100;

async function requireOpenAccount(db, uid, transaction) {
  const ref = db.collection(collection).doc(uid);
  const marker = await (transaction ? transaction.get(ref) : ref.get());
  if (marker.exists) throw new HttpsError("permission-denied", "This account is being deleted.");
}

async function forEachPage(query, action) {
  let cursor;
  for (;;) {
    const page = await (cursor ? query.startAfter(cursor) : query).limit(pageSize).get();
    if (page.empty) return;
    await action(page.docs);
    if (page.size < pageSize) return;
    cursor = page.docs[page.docs.length - 1];
  }
}

function deleteMatching(db, query) {
  return forEachPage(query, async docs => {
    const batch = db.batch();
    for (const doc of docs) batch.delete(doc.ref, {lastUpdateTime: doc.updateTime});
    await batch.commit();
  });
}

async function removeCommunityData(db, uid) {
  const alerts = db.collection("communityAlerts");
  const batch = db.batch();
  batch.set(db.collection(collection).doc(uid), {}, {merge: true});
  for (const name of ["communityHelpers", "communitySenders", "mapsQuota", "communitySafetyLimits"]) {
    batch.delete(db.collection(name).doc(uid));
  }
  batch.delete(db.collection("circlePush").doc(uid));
  batch.delete(db.collection("circleLimits").doc(uid));
  batch.delete(db.collection("circleClosureLimits").doc(uid));
  batch.delete(db.collection("pilotDuty").doc(uid));
  await batch.commit();
  for (const [name, field, operator] of [
    ["circlePairs", "owner", "=="], ["circlePairs", "recipient", "=="],
    ["circleRequests", "owner", "=="], ["circleRequests", "audience", "array-contains"],
    ["venueRequests", "owner", "=="], ["venueRequests", "handler", "=="],
  ]) {
    await deleteMatching(db, db.collection(name).where(field, operator, uid));
  }
  await deleteMatching(db, db.collection("communityBlocks").where("users", "array-contains", uid));
  await deleteMatching(db, db.collection("communityReports").where("reporter", "==", uid));
  await deleteMatching(db, db.collection("communityReports").where("subject", "==", uid));
  await deleteMatching(db, db.collection("communityInstallations").where("owner", "==", uid));
  await deleteMatching(db, alerts.where("owner", "==", uid));
  await forEachPage(alerts.where("invited", "array-contains", uid), async docs => {
    const batch = db.batch();
    for (const doc of docs) {
      batch.update(doc.ref,
        "invited", FieldValue.arrayRemove(uid),
        "accepted", FieldValue.arrayRemove(uid),
        new FieldPath("acceptanceSessions", uid), FieldValue.delete(),
        "push.accepted", FieldValue.arrayRemove(uid),
        "push.uncertain", FieldValue.arrayRemove(uid),
        "push.failed", FieldValue.arrayRemove(uid),
        "push.inFlight", FieldValue.arrayRemove(uid),
        {lastUpdateTime: doc.updateTime});
    }
    await batch.commit();
  });
}

async function removePrivateData(db, uid) {
  const responses = db.collection("emergency_responses");
  const emergencies = db.collection("emergency_alerts").where("userId", "==", uid);
  // Remove responses to the user's SOS before removing its alert ID.
  await forEachPage(emergencies, async docs => {
    for (const doc of docs) {
      await deleteMatching(db, responses.where("alertId", "==", doc.id));
    }
  });
  for (const [name, field] of [
    ["emergency_responses", "responderId"], ["emergency_alerts", "userId"],
    ["sos_alerts", "userId"], ["guardian_sessions", "userId"],
    ["guardian_circles", "ownerId"], ["guardian_contacts", "ownerId"],
    ["mesh_relays", "relayedBy"],
  ]) {
    await deleteMatching(db, db.collection(name).where(field, "==", uid));
  }
  await db.recursiveDelete(db.collection("users").doc(uid));
  const bucket = process.env.GUARDIAN_PROFILE_BUCKET || getApp().options.storageBucket;
  if (bucket) {
    await getStorage().bucket(bucket).file(`profile_pictures/${uid}.jpg`).delete({ignoreNotFound: true});
  }
}

const requestAccountDeletion = onCall(async request => {
  const auth = request.auth;
  if (!auth || auth.token.firebase?.sign_in_provider === "anonymous") {
    throw new HttpsError("unauthenticated", "Sign in to delete your account.");
  }
  if (request.data?.confirm !== true || request.data.expectedOwner !== auth.uid) {
    throw new HttpsError("permission-denied", "Confirm deletion for the signed-in account.");
  }
  const db = getFirestore();
  const marker = db.collection(collection).doc(auth.uid);
  await db.runTransaction(async transaction => {
    if ((await transaction.get(marker)).exists) return;
    const now = Math.floor(Date.now() / 1000);
    const authenticatedAt = auth.token.auth_time;
    if (!Number.isSafeInteger(authenticatedAt) || authenticatedAt > now + 30 ||
        now - authenticatedAt > recentSeconds) {
      throw new HttpsError("failed-precondition", "Sign in again to confirm deletion.");
    }
    transaction.create(marker, {requestedAt: FieldValue.serverTimestamp(), pending: true});
  });
  return {accepted: true};
});

const processAccountDeletion = onDocumentCreated(
  {document: `${collection}/{uid}`, retry: true, timeoutSeconds: 540},
  async event => {
    const marker = event.data?.ref;
    if (!marker) return;
    const state = await marker.get();
    if (!state.exists || state.get("completedAt")) return;
    const {uid} = event.params;
    const auth = getAuth();
    try {
      await auth.updateUser(uid, {disabled: true});
    } catch (error) {
      if (error.code !== "auth/user-not-found") throw error;
    }
    const community = process.env.GUARDIAN_STANDALONE === "true"
      ? getFirestore() : getFirestore("community");
    await removeCommunityData(community, uid);
    await removePrivateData(getFirestore(), uid);
    try {
      await auth.deleteUser(uid);
    } catch (error) {
      if (error.code !== "auth/user-not-found") throw error;
    }
    const expiresAt = Timestamp.fromMillis(Date.now() + markerLifetime);
    await community.collection(collection).doc(uid).set({expiresAt}, {merge: true});
    await marker.update({completedAt: FieldValue.serverTimestamp(), expiresAt, pending: false});
  },
);

module.exports = {requestAccountDeletion, processAccountDeletion, requireOpenAccount};
