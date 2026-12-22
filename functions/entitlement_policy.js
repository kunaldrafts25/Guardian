"use strict";

// Commercial policy groundwork only. No endpoint, purchase SDK, merchant ID,
// receipt verification, checkout, or billing-dependent safety call is enabled.
// This module must ONLY be called from trusted server-side convenience routes.
const FREE_FEATURES = Object.freeze([
  "native_emergency_dialer", "offline_help_card", "sos_countdown", "sos_cancel",
  "sos_start", "sos_close", "sos_delivery_status", "sos_location_sharing",
  "sos_sms_draft", "sos_practice", "circle_invite", "circle_accept",
  "circle_remove_block", "circle_request", "circle_acknowledge", "circle_close",
  "circle_guest_reply", "safety_trip_timer", "safety_trip_sync",
  "safety_trip_check_in", "safety_trip_cancel", "safety_trip_missed_alert",
  "saved_contacts", "saved_places", "safety_map", "nearby_help_eligible",
  "safety_reports", "permission_health", "privacy_controls",
  "account_deletion", "theme", "fake_call",
]);

// These are proposed NEW conveniences, not features already implemented or
// commercially available. Existing theme, contact safety and timer
// actions must never be retroactively reclassified as optional purchases.
const OPTIONAL_FEATURES = Object.freeze([
  "routine_template_library", "itinerary_organizer",
]);

const MAX_VERIFICATION_AGE_MS = 24 * 60 * 60 * 1000;
const free = new Set(FREE_FEATURES);
const optional = new Set(OPTIONAL_FEATURES);

function result(allowed, kind) {
  // No upsell is returned even when a purchase might later be possible.
  return Object.freeze({allowed, kind, checkoutAvailable: false});
}

// 'allowed' on core means billing must NOT gate it. Normal authorization,
// consent, validation, local capabilities, and abuse prevention still apply.
function classifyFeature(feature) {
  if (free.has(feature)) return "free";
  if (optional.has(feature)) return "optional";
  return "unknown";
}

function validRecord(record, accountId, productIds, nowMs) {
  return record != null &&
    record.accountId === accountId &&
    record.source === "google_play_server_verified" &&
    productIds.has(record.productId) &&
    record.status === "active" &&
    Number.isSafeInteger(record.verifiedAtMs) &&
    record.verifiedAtMs >= 0 &&
    record.verifiedAtMs <= nowMs &&
    nowMs - record.verifiedAtMs <= MAX_VERIFICATION_AGE_MS &&
    Number.isSafeInteger(record.validUntilMs) &&
    record.validUntilMs > nowMs;
}

// Arguments below are supplied by the server composition root, not the request
// body, user profile document, client flags, or client-cached purchase status.
// readVerifiedRecord must independently read server-written, provider-verified
// state for the authenticated principal. A string source marker cannot itself
// prove store verification: production use is blocked until the store verifier,
// ownership binding, idempotency, account-deletion handling and route tests exist.
async function resolveFeatureAccess(feature, {
  principal, incidentState, nowMs = Date.now(),
  rolloutEnabled = false,
  offeredFeatures = [],
  productIdsByFeature = {},
  readVerifiedRecord,
} = {}) {
  const classification = classifyFeature(feature);
  if (classification === "free") return result(true, "free");
  if (classification === "unknown") return result(false, "unknown_feature");

  // Do not present optional-commercial interactions while a safety event is
  // active, resolving, unknown, or awaiting recovery. No network lookup is needed.
  if (incidentState !== "idle") return result(false, "paused_for_safety");
  const allowedProductIds = productIdsByFeature?.[feature];
  if (rolloutEnabled !== true ||
      !Array.isArray(offeredFeatures) || !offeredFeatures.includes(feature) ||
      !Array.isArray(allowedProductIds) || !allowedProductIds.length ||
      !allowedProductIds.every(id => typeof id === "string" && id.length > 0)) {
    return result(false, "not_offered");
  }

  if (typeof principal?.uid !== "string" || !principal.uid ||
      principal.anonymous !== false || principal.accountOpen !== true) {
    return result(false, "account_not_eligible");
  }
  if (!Number.isSafeInteger(nowMs) || nowMs < 0 ||
      typeof readVerifiedRecord !== "function") {
    return result(false, "verification_unavailable");
  }

  try {
    // The read adapter is deliberately injectable, to exercise only synthetic
    // records here and avoid installing or contacting a payment provider.
    const record = await readVerifiedRecord(principal.uid);
    return validRecord(record, principal.uid, new Set(allowedProductIds), nowMs)
      ? result(true, "verified_optional")
      : result(false, "not_verified");
  } catch (_) {
    // Do not return provider errors or financial/customer details to caller.
    return result(false, "verification_unavailable");
  }
}

module.exports = {
  FREE_FEATURES, OPTIONAL_FEATURES, MAX_VERIFICATION_AGE_MS,
  classifyFeature, resolveFeatureAccess,
};
