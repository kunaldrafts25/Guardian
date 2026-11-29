const {randomUUID} = require("node:crypto");
const {active, nearbyPushTargets, removeRejectedToken} = require("./push_targets");

// Leave time for the trigger to finish before a retry can take over a stale claim.
const claimMs = 75_000;
const rejectedTokens = new Set([
  "messaging/registration-token-not-registered", "messaging/invalid-registration-token",
]);
const rateLimits = new Set([
  "messaging/message-rate-exceeded", "messaging/device-message-rate-exceeded",
]);
const temporaryErrors = new Set([
  "messaging/server-unavailable", "messaging/internal-error", "messaging/unknown-error",
]);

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
  const claimId = randomUUID();
  const alert = await db.runTransaction(async tx => {
    const data = (await tx.get(ref)).data();
    const now = clock();
    if (!active(data, now) || !data.invited.length || data.push?.complete) return null;
    if (data.push?.claimUntil > now || data.push?.nextAttemptAt > now) {
      throw new Error("Nearby push delivery is awaiting retry");
    }
    tx.update(ref, {push: {...data.push, claimId, claimUntil: now + claimMs}});
    return data;
  });
  if (!alert) return;

  const accepted = new Set(alert.push?.accepted);
  const invalid = [];
  const permanent = [];
  let retryAfter = null;
  try {
    const targets = (await nearbyPushTargets(db, alert.invited, alert.location, radius, clock(), alert.owner))
      .filter(target => !accepted.has(target.owner));
    if (targets.length) {
      // A requester can close this alert while the helper reads are in progress.
      const latest = (await ref.get()).data();
      const now = clock();
      if (active(latest, now) && latest.push?.claimId === claimId) {
        if (latest.push.claimUntil <= now) {
          throw new Error("Nearby push send claim expired before delivery");
        }
        const expiresAt = latest.expiresAt.toMillis();
        const {responses} = await send(messageFor(ref.id, expiresAt, expiresAt - now, targets));
        for (const [index, response] of responses.entries()) {
          const target = targets[index];
          const code = response.error?.code;
          if (response.success) accepted.add(target.owner);
          else if (rejectedTokens.has(code)) invalid.push(target);
          else if (rateLimits.has(code)) retryAfter = 60_000;
          else if (temporaryErrors.has(code)) retryAfter ??= 0;
          else permanent.push(code ?? "unclassified");
        }
      }
    }
  } catch (error) {
    // The SDK can also fail the batch without per-recipient results.
    retryAfter = rateLimits.has(error?.code) ? 60_000 : 0;
  }
  const recorded = await db.runTransaction(async tx => {
    const latest = (await tx.get(ref)).data();
    const now = clock();
    if (!active(latest, now) || latest.push?.claimId !== claimId) return false;
    const hasNewInvites = latest.invited.some(uid => !alert.invited.includes(uid));
    tx.update(ref, {push: {
      accepted: latest.invited.filter(uid => accepted.has(uid)),
      complete: retryAfter == null && !hasNewInvites,
      nextAttemptAt: retryAfter == null ? 0 : now + retryAfter,
    }});
    return true;
  });

  const cleanups = await Promise.allSettled(invalid.map(target => removeRejectedToken(db, target)));
  if (cleanups.some(result => result.status === "rejected")) {
    console.warn("Could not clear one or more rejected Nearby Help registrations");
  }
  if (permanent.length) console.warn("Nearby Help push configuration or token error", [...new Set(permanent)]);
  if (recorded && retryAfter != null) throw new Error("Temporary Nearby Help push delivery failure");
}

module.exports = {deliverNearbyPush};
