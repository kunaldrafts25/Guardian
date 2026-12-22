// The same server-owned pilot allowlist and pause gate apply at every entry point.
// No config or an empty roster means no staffed dispatch. Circle and cleanup are separate.
function pilotConfig(env = process.env) {
  const members = new Set([env.GUARDIAN_PILOT_UIDS ?? "", env.GUARDIAN_ADDITIONAL_PILOT_UIDS ?? ""]
    .flatMap(value => String(value).split(",").map(uid => uid.trim()).filter(Boolean)));
  return {members, enabled: env.GUARDIAN_ENABLE_STAFFED_PILOT === "true" &&
    (env.GUARDIAN_PAUSE_DISPATCH === undefined || env.GUARDIAN_PAUSE_DISPATCH === "false") && members.size > 0};
}
function staffedPilotEnabled(env = process.env) { return pilotConfig(env).enabled; }
function pilotMember(uid, env = process.env) {
  return typeof uid === "string" && uid.length > 0 && pilotConfig(env).members.has(uid);
}
function dispatchAllowed(uid, env = process.env) {
  return staffedPilotEnabled(env) && pilotMember(uid, env);
}
function verifiedPilot(uid, token, env = process.env) {
  return dispatchAllowed(uid, env) && Boolean(token?.email_verified === true || token?.phone_number);
}
const millis = value => typeof value?.toMillis === "function" ? value.toMillis() : 0;
function eligibleAlert(alert, now = Date.now(), env = process.env) {
  return Boolean(alert && alert.closed !== true && alert.pilotConsent === true &&
    dispatchAllowed(alert.owner, env) && millis(alert.expiresAt) > now &&
    millis(alert.dispatchUntil) > now);
}
function eligibleRecipient(uid, profile, binding, now = Date.now(), env = process.env) {
  return Boolean(dispatchAllowed(uid, env) && profile?.pilotConsent === true &&
    binding?.pilotConsent === true && typeof profile.sessionId === "string" && profile.sessionId &&
    binding.sessionId === profile.sessionId && binding.owner === uid &&
    millis(profile.expiresAt) > now && millis(binding.expiresAt) > now &&
    profile.closed !== true && binding.closed !== true);
}
module.exports = {pilotConfig, staffedPilotEnabled, pilotMember, dispatchAllowed, verifiedPilot,
  eligibleAlert, eligibleRecipient};
