// One bounded reconciliation pass over durable Firestore markers. Safe to
// invoke after restart or from a separately authorized scheduler; the timer
// is only a convenience. No new alerts, direct provider calls or in-memory queue.
const {staffedPilotEnabled, eligibleAlert, pilotMember} = require("./pilot_policy");
async function reconcileNearbyOnce({db, matchHelper, sendNearbyPush, clock = Date.now, limit = 25}) {
  if (!staffedPilotEnabled() || !Number.isInteger(limit) || limit < 1 || limit > 25) return {enabled: false, failures: 0};
  const stats = {enabled: true, matching: 0, push: 0, failures: 0};
  const helpers = await db.collection("communityHelpers").where("matchPending", "==", true).limit(limit).get();
  for (const doc of helpers.docs) {
    try {
      const data = doc.data();
      if (pilotMember(doc.id) && data.pilotConsent === true && data.expiresAt?.toMillis() > clock()) {
        await matchHelper(doc.id, data);
      }
      await doc.ref.update({matchPending: false}, {lastUpdateTime: doc.updateTime});
      stats.matching++;
    } catch { stats.failures++; }
  }
  const alerts = await db.collection("communityAlerts").where("push.complete", "==", false)
    .where("push.nextAttemptAt", "<=", clock()).orderBy("push.nextAttemptAt").limit(limit).get();
  for (const doc of alerts.docs) {
    try {
      if (!eligibleAlert(doc.data(), clock())) {
        await db.runTransaction(async tx => {
          const latest = (await tx.get(doc.ref)).data();
          if (latest?.push && !eligibleAlert(latest, clock())) {
            tx.update(doc.ref, {"push.complete": true, "push.nextAttemptAt": 0});
          }
        });
      } else if (!process.env.FIRESTORE_EMULATOR_HOST) {
        await sendNearbyPush(doc.ref);
      }
      stats.push++;
    } catch { stats.failures++; }
  }
  return stats;
}
module.exports = {reconcileNearbyOnce};
