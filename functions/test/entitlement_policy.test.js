"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const {
  FREE_FEATURES, OPTIONAL_FEATURES, MAX_VERIFICATION_AGE_MS,
  classifyFeature, resolveFeatureAccess,
} = require("../entitlement_policy");

const nowMs = 1_800_000_000_000;
const product = "synthetic.template.product";
const feature = "routine_template_library";
const uid = "synthetic-user-a";

function fixture(changes = {}) {
  return {
    principal: {uid, anonymous: false, accountOpen: true},
    incidentState: "idle",
    rolloutEnabled: true,
    nowMs,
    offeredFeatures: OPTIONAL_FEATURES,
    productIdsByFeature: {
      [feature]: [product],
      itinerary_organizer: ["synthetic.itinerary.product"],
    },
    readVerifiedRecord: async () => ({
      accountId: uid,
      source: "google_play_server_verified",
      productId: product,
      status: "active",
      verifiedAtMs: nowMs - 100,
      validUntilMs: nowMs + 100_000,
    }),
    ...changes,
  };
}

function expectKind(value, kind, allowed = false) {
  assert.deepEqual(value, {allowed, kind, checkoutAvailable: false});
}

test("every existing free safety and privacy feature ignores billing outcomes", async () => {
  assert.equal(new Set(FREE_FEATURES).size, FREE_FEATURES.length);
  assert.equal(FREE_FEATURES.some(f => OPTIONAL_FEATURES.includes(f)), false);
  let reads = 0;
  for (const feature of FREE_FEATURES) {
    for (const incidentState of ["idle", "active", "error", "recovering", undefined]) {
      const value = await resolveFeatureAccess(feature, fixture({
        incidentState, rolloutEnabled: false, principal: undefined,
        readVerifiedRecord: () => { reads++; throw new Error("no billing"); },
      }));
      expectKind(value, "free", true);
    }
    assert.equal(classifyFeature(feature), "free");
    expectKind(await resolveFeatureAccess(feature), "free", true);
  }
  assert.equal(reads, 0);
});

test("optional features are unoffered by default and unknown features are denied", async () => {
  let reads = 0;
  const readVerifiedRecord = async () => { reads++; return null; };
  for (const feature of OPTIONAL_FEATURES) {
    assert.equal(classifyFeature(feature), "optional");
    expectKind(await resolveFeatureAccess(feature, {incidentState: "idle", readVerifiedRecord}), "not_offered");
    expectKind(await resolveFeatureAccess(feature, fixture({offeredFeatures: [], readVerifiedRecord})), "not_offered");
    expectKind(await resolveFeatureAccess(feature, fixture({productIdsByFeature: {}, readVerifiedRecord})), "not_offered");
  }
  expectKind(await resolveFeatureAccess("unchecked_safety_or_paid_feature", fixture({readVerifiedRecord})), "unknown_feature");
  assert.equal(reads, 0);
});

test("paid conveniences pause during any non-idle or unknown incident, even if verified", async () => {
  let reads = 0;
  for (const incidentState of ["countdown", "triggering", "active", "responding", "resolving", "error", "recovering", null, undefined, "unknown"]) {
    expectKind(await resolveFeatureAccess(feature, fixture({
      incidentState, readVerifiedRecord: () => { reads++; return null; },
    })), "paused_for_safety");
  }
  assert.equal(reads, 0);
});

test("optional convenience needs a trusted current open authenticated account", async () => {
  for (const principal of [
    undefined, null, {}, {uid:"", anonymous:false, accountOpen:true},
    {uid, anonymous:true, accountOpen:true}, {uid, anonymous:false, accountOpen:false},
    {uid, anonymous:false}, {uid, accountOpen:true},
  ]) {
    let reads = 0;
    expectKind(await resolveFeatureAccess(feature, fixture({
      principal, readVerifiedRecord: () => { reads++; return null; },
    })), "account_not_eligible");
    assert.equal(reads, 0);
  }
});

test("only configured product scoped to authenticated account and feature grants optional access", async () => {
  const read = fixture().readVerifiedRecord;
  let requestedUid;
  expectKind(await resolveFeatureAccess(feature, fixture({
    readVerifiedRecord: async accountId => { requestedUid=accountId; return read(); },
  })), "verified_optional", true);
  assert.equal(requestedUid, uid);
  expectKind(await resolveFeatureAccess("itinerary_organizer", fixture()), "not_verified");
  for (const patch of [
    {accountId:"synthetic-user-b"}, {productId:"synthetic.other.product"},
    {source:"client_cached"}, {source:undefined}, {status:"expired"},
    {status:"refunded"}, {status:"revoked"}, {status:"pending"},
    {verifiedAtMs:nowMs + 1}, {verifiedAtMs:nowMs - MAX_VERIFICATION_AGE_MS - 1},
    {verifiedAtMs:NaN}, {verifiedAtMs:String(nowMs)},
    {validUntilMs:nowMs}, {validUntilMs:nowMs - 1}, {validUntilMs:Infinity},
    {validUntilMs:String(nowMs + 100_000)},
  ]) {
    expectKind(await resolveFeatureAccess(feature, fixture({
      readVerifiedRecord: async () => ({...await read(), ...patch}),
    })), "not_verified");
  }
});

test("missing records, provider failures and invalid verification dependency fail closed", async () => {
  expectKind(await resolveFeatureAccess(feature, fixture({readVerifiedRecord: async () => null})), "not_verified");
  expectKind(await resolveFeatureAccess(feature, fixture({readVerifiedRecord: undefined})), "verification_unavailable");
  expectKind(await resolveFeatureAccess(feature, fixture({nowMs:NaN})), "verification_unavailable");
  expectKind(await resolveFeatureAccess(feature, fixture({
    readVerifiedRecord: async () => {throw new Error("provider response with private metadata");},
  })), "verification_unavailable");
});

test("read record alone cannot advertise checkout, including verified synthetic scenario", async () => {
  const v = await resolveFeatureAccess(feature, fixture());
  assert.equal(v.checkoutAvailable, false);
  assert(Object.isFrozen(v));
});
