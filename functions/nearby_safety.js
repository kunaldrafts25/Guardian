const {createHash} = require("node:crypto");
const {Timestamp} = require("firebase-admin/firestore");
const {HttpsError} = require("firebase-functions/v2/https");
const {requireOpenAccount} = require("./account_deletion");

const hash = (...parts) => createHash("sha256").update(JSON.stringify(parts)).digest("hex");
const blockRef = (db, first, second) =>
  db.collection("communityBlocks").doc(hash(...[first, second].sort()));
const participantRef = (alertId, uid) => hash(alertId, uid);

async function excludedPeers(db, uid) {
  const blocked = await db.collection("communityBlocks").where("users", "array-contains", uid).get();
  return new Set(blocked.docs.flatMap(doc => doc.get("users")).filter(peer => peer !== uid));
}

async function withoutBlocked(db, owner, candidates, transaction) {
  if (!candidates.length) return [];
  const refs = candidates.map(uid => blockRef(db, owner, uid));
  const blocks = await (transaction ? transaction.getAll(...refs) : db.getAll(...refs));
  return candidates.filter((_, index) => !blocks[index].exists);
}

async function applyConcern(db, uid, data) {
  const {id, action, participant, reason} = data ?? {};
  if (typeof id !== "string" || !/^[a-f0-9]{64}$/.test(id) ||
      !["block", "report"].includes(action) ||
      (action === "report" && !["unsafe-conduct", "false-alert", "other"].includes(reason))) {
    throw new HttpsError("invalid-argument", "Select a valid safety action.");
  }
  return db.runTransaction(async tx => {
    await requireOpenAccount(db, uid, tx);
    const alert = (await tx.get(db.collection("communityAlerts").doc(id))).data();
    const invited = alert?.invited ?? [];
    const peer = alert?.owner === uid
      ? (alert.accepted ?? []).find(candidate => participantRef(id, candidate) === participant)
      : (invited.includes(uid) ? alert.owner : null);
    if (!peer || peer === uid || alert.closed || alert.expiresAt.toMillis() <= Date.now()) {
      throw new HttpsError("not-found", "This participant is no longer available.");
    }
    await requireOpenAccount(db, peer, tx);
    const limit = db.collection("communitySafetyLimits").doc(uid);
    const report = db.collection("communityReports").doc(hash(id, uid, peer));
    const target = action === "block" ? blockRef(db, uid, peer) : report;
    const [existing, usage] = await tx.getAll(target, limit);
    if (existing.exists) return;
    const window = Math.floor(Date.now() / 3600000);
    const count = usage.get("window") === window ? usage.get("count") : 0;
    if (count >= 12) throw new HttpsError("resource-exhausted", "Try again later.");
    tx.set(limit, {window, count: count + 1, expiresAt: Timestamp.fromMillis((window + 1) * 3600000)});
    if (action === "block") {
      tx.create(target, {users: [uid, peer]});
    } else {
      const createdAt = Date.now();
      tx.create(target, {
        reporter: uid, subject: peer, reason,
        createdAt: Timestamp.fromMillis(createdAt),
        expiresAt: Timestamp.fromMillis(createdAt + 30 * 86400000),
      });
    }
  });
}

module.exports = {applyConcern, blockRef, excludedPeers, participantRef, withoutBlocked};
