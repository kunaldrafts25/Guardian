const minute = 60_000;
const maxCreateAge = 5 * minute;
const maxClosureAge = 120 * minute;
const retentionMs = 24 * 60 * minute;
function validIntentTime(startedAt, now, maxAge) {
  return Number.isSafeInteger(startedAt) && startedAt > 0 && Number.isSafeInteger(now) &&
    startedAt <= now + 10_000 && now - startedAt <= maxAge;
}
function freshSosCreate(data, now) {
  return data?.kind === "sos" && validIntentTime(data.startedAt, now, maxCreateAge);
}
function recoverableSosClosure(data, now) {
  return data?.kind === "sos" && ["safe", "cancel"].includes(data.action) &&
    validIntentTime(data.startedAt, now, maxClosureAge);
}
function terminal(state) { return state === "safe" || state === "cancelled"; }
function terminalRecord(uid, data, now, timestamp) {
  return {owner: uid, kind: "sos", quiet: "any",
    state: data.action === "safe" ? "safe" : "cancelled",
    dueAt: now, expiresAt: timestamp(now + retentionMs),
    startedAt: Math.min(data.startedAt, now), closureOnly: true};
}
module.exports = {freshSosCreate, recoverableSosClosure, terminal, terminalRecord, retentionMs};
