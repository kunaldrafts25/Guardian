const {randomUUID} = require("node:crypto");
const {nearbyPushTargets, removeRejectedToken} = require("./push_targets");
const {staffedPilotEnabled, eligibleAlert} = require("./pilot_policy");
const {claimPush, beginPush, readyRecipients, outcomes, finishPush} = require("./nearby_outbox");

function messageFor(id, expiresAt, ttl, targets) {
  const title = "Nearby help requested";
  const body = "Open Guardian if you can safely help.";
  return {
    tokens: targets.map(target => target.token),
    data: {type: "nearby_help", expiresAt: String(expiresAt)},
    android: {
      priority: "high", ttl,
      notification: {title, body, channelId: "guardian_sos", tag: id},
    },
    apns: {
      headers: {
        "apns-expiration": String(Math.floor(expiresAt / 1000)),
        "apns-collapse-id": id,
        "apns-push-type": "alert",
      },
      payload: {aps: {alert: {title, body}}},
    },
    webpush: {
      headers: {TTL: String(Math.floor(ttl / 1000))},
    },
  };
}

async function deliverNearbyPush({db, ref, radius, send, clock = Date.now}) {
  if (!staffedPilotEnabled()) return;
  const claimId = randomUUID();
  const alert = await db.runTransaction(async tx => {
    const data = (await tx.get(ref)).data();
    const now = clock();
    if (!eligibleAlert(data, now) || !Array.isArray(data.invited) || !data.invited.length) return null;
    if ((await tx.get(db.collection("accountDeletions").doc(data.owner))).exists) return null;
    const result = claimPush(data.push, now, claimId);
    if (result.kind === "wait") throw new Error("Nearby push delivery is awaiting retry");
    if (result.push) tx.update(ref, {push: result.push});
    return result.kind === "claimed" ? data : null;
  });
  if (!alert) return;

  // Read current helper, duty, opt-in, installation, block and deletion state in the
  // same transaction that persists the sending marker. No external send in a tx.
  const work = await db.runTransaction(async tx => {
    const latest = (await tx.get(ref)).data();
    const now = clock();
    if (!eligibleAlert(latest, now) || latest.push?.claimId !== claimId ||
        latest.push.claimUntil <= now) return null;
    const owners = readyRecipients(latest.push, latest.invited);
    const targets = await nearbyPushTargets(db, owners, latest.location, radius, now, latest.owner, tx);
    const push = beginPush(latest.push, targets.map(t => t.owner), now, claimId);
    if (!push) {
      const done = finishPush(latest.push, outcomes([], {responses: []}), now, claimId, latest.invited, latest.invited);
      if (done) tx.update(ref, {push: done});
      return null;
    }
    tx.update(ref, {push});
    return {targets, invited: latest.invited, expiresAt: latest.dispatchUntil.toMillis()};
  });
  if (!work) return;

  let result;
  const owners = work.targets.map(t => t.owner);
  try {
    const latest = (await ref.get()).data();
    const now = clock();
    if (!eligibleAlert(latest, now) || latest.push?.claimId !== claimId ||
        latest.push.claimUntil <= now || !owners.every(owner => latest.invited.includes(owner))) {
      // No provider call made, but conservatively do not replay the persisted attempt.
      result = outcomes(owners, null);
    } else {
      // Recheck eligibility immediately before sending; races after this read cannot be eliminated.
      const consent = await nearbyPushTargets(db, owners, latest.location, radius, clock(), latest.owner);
      if (consent.length !== work.targets.length || !work.targets.every(t =>
        consent.some(c => c.owner === t.owner && c.token === t.token)) || !staffedPilotEnabled()) {
        result = outcomes(owners, null);
      } else {
        const current = (await ref.get()).data();
        const valid = eligibleAlert(current, clock()) && current.push?.claimId === claimId &&
          current.push.claimUntil > clock() && Array.isArray(current.invited) && owners.every(owner => current.invited.includes(owner));
        const expiresAt = valid ? Math.min(work.expiresAt, current.dispatchUntil.toMillis()) : 0;
        const ttl = expiresAt - clock();
        result = ttl > 0 ? outcomes(owners, await send(messageFor(ref.id, expiresAt, ttl, work.targets)))
          : outcomes(owners, null);
      }
    }
  } catch {
    // A lost provider response is ambiguous; never replay the same recipients automatically.
    result = outcomes(owners, null);
  }
  const recorded = await db.runTransaction(async tx => {
    const latest = (await tx.get(ref)).data();
    const now = clock();
    if (!eligibleAlert(latest, now) || latest.push?.claimId !== claimId) return false;
    const next = finishPush(latest.push, result, now, claimId, latest.invited, work.invited);
    if (!next) return false;
    tx.update(ref, {push: next});
    return !next.complete && result.retryAfter != null;
  });
  const invalid = work.targets.filter(t => result.invalid.includes(t.owner));
  await Promise.allSettled(invalid.map(target => removeRejectedToken(db, target)));
  if (recorded) throw new Error("Temporary Nearby Help push delivery failure");
}

module.exports = {deliverNearbyPush};
