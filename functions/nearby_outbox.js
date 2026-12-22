// Alert-owned durable delivery record. No raw tokens, coordinates or phone/email in this state.
// Provider acceptance is not device delivery or human response. FCM has no exactly-once send API.
const claimMs = 75_000;
const maxAttempts = 5;
const unique = values => [...new Set(Array.isArray(values) ? values.filter(v => typeof v === "string") : [])];
const union = (...values) => unique(values.flatMap(unique));
function initialPush() { return {complete: false, nextAttemptAt: 0, accepted: [], uncertain: [], failed: [], attempts: 0}; }
function claimPush(previous = {}, now, claimId) {
  if (previous.complete === true) return {kind: "complete"};
  if (previous.claimUntil > now || previous.nextAttemptAt > now) return {kind: "wait"};
  const base = {...initialPush(), ...previous,
    accepted: unique(previous.accepted), uncertain: union(previous.uncertain, previous.inFlight),
    failed: unique(previous.failed), inFlight: []};
  delete base.claimId;
  delete base.claimUntil;
  if (!Number.isInteger(base.attempts) || base.attempts < 0 || base.attempts >= maxAttempts) {
    return {kind: "exhausted", push: {...base, complete: true, nextAttemptAt: 0}};
  }
  return {kind: "claimed", push: {...base, claimId, claimUntil: now + claimMs}};
}
function readyRecipients(push, owners) {
  const terminal = new Set(union(push.accepted, push.uncertain, push.failed));
  return unique(owners).filter(owner => !terminal.has(owner));
}
function beginPush(push, owners, now, claimId) {
  if (push.claimId !== claimId || push.claimUntil <= now || push.inFlight?.length) return null;
  const recipients = readyRecipients(push, owners);
  if (!recipients.length) return null;
  // Persist this marker before any FCM call. A lost response or worker crash becomes uncertain.
  return {...push, inFlight: recipients, attempts: push.attempts + 1};
}
const rejected = new Set(["messaging/registration-token-not-registered", "messaging/invalid-registration-token"]);
const limited = new Set(["messaging/message-rate-exceeded", "messaging/device-message-rate-exceeded"]);
const temporary = new Set(["messaging/server-unavailable", "messaging/internal-error"]);
function outcomes(owners, result) {
  const value = {accepted: [], uncertain: [], failed: [], invalid: [], retryAfter: null};
  if (!Array.isArray(result?.responses) || result.responses.length !== owners.length) {
    value.uncertain = [...owners]; return value;
  }
  result.responses.forEach((response, i) => {
    const owner = owners[i], code = response?.error?.code;
    if (response?.success === true) value.accepted.push(owner);
    else if (response?.success !== false || !code || code === "messaging/unknown-error") value.uncertain.push(owner);
    else if (rejected.has(code)) {value.invalid.push(owner); value.failed.push(owner);}
    else if (limited.has(code)) value.retryAfter = 60_000;
    else if (temporary.has(code)) value.retryAfter ??= 0;
    else value.failed.push(owner);
  });
  return value;
}
function finishPush(push, result, now, claimId, invited, initialInvited) {
  if (push.claimId !== claimId) return null;
  const allowed = new Set(unique(invited));
  const safe = values => unique(values).filter(owner => allowed.has(owner));
  const next = {
    accepted: safe(union(push.accepted, result.accepted)),
    uncertain: safe(union(push.uncertain, result.uncertain)),
    failed: safe(union(push.failed, result.failed)),
    attempts: push.attempts, inFlight: [],
    complete: (result.retryAfter == null || push.attempts >= maxAttempts) &&
      !unique(invited).some(owner => !unique(initialInvited).includes(owner)),
    nextAttemptAt: result.retryAfter == null || push.attempts >= maxAttempts ? 0 : now + result.retryAfter,
  };
  return next;
}
module.exports = {initialPush, claimPush, readyRecipients, beginPush, outcomes, finishPush, claimMs, maxAttempts};
