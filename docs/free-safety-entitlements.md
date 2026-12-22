# Free safety and optional commercial features — implementation gate

Status: **policy foundation only; billing is not integrated or enabled.**
Source baseline: Guardian main `3a4c877368967dbbb7f1f4845e529a7b80218f1d`.
No merchant account, store SKU, checkout page, payment SDK, payment credentials,
purchase verification, subscriptions, or live entitlement endpoint is added.

## Baseline evidence

- `pubspec.yaml` has Flutter/Firebase dependencies but no purchase SDK;
  `functions/package.json` has Firebase/GeoFire dependencies, not payment or
  receipt-verification libraries. Source search for premium, in_app_purchase,
  Stripe, and Razorpay yielded no matches on this baseline. "Subscription"
  matches are stream/listener lifecycle and "billing" matches concern cloud cost.
- `lib/features/settings/presentation/screens/settings_screen.dart` exposes
  privacy, appearance, safety, account deletion, and sign-out, but no plan/status
  or purchase controls. Dashboard, startup dialer, and emergency flows have no
  tier check. The existing public v3.0.0 APK is a free direct-download release,
  not proof of Play Store merchant availability.
- `functions/index.js`, `functions/circle.js`, and
  `functions/standalone.js` implement safety endpoints/workers, not purchasing.
  `firestore.rules` permits users to update their own profile; such a document
  must **never** authorize paid features. Default denial covers an unlisted
  billing collection, but no billing collection exists or is written by this patch.
  `functions/account_deletion.js` must be extended and tested before any new
  payment-linked user records are retained.
- `functions/entitlement_policy.js` is an isolated future server-side convenience
  access policy. It is deliberately not imported by production safety paths,
  exposed as a callable, or used to display an actual subscription. Existing
  features and authorization, consent, pilot restrictions, expiry, abuse
  protection, delivery semantics, emergency dialer, and account controls are
  unchanged.

## Invariants

All existing safety tools are free and may not depend on payment service
availability, accounts signed into a merchant provider, entitlement freshness,
network calls to billing endpoints, trials, or a successful purchase. Keep SOS
start/countdown/cancel/close and delivery status, official emergency dialer,
offline help, practice, location-sharing consent, contact invitation and removal,
Circle requests/ack/closure/guest reply, timer setup/sync/check-in/cancel and
missed alert, maps/saved contacts/saved places, eligible pilot access, safety
reports, permission diagnostics, account/data deletion and privacy controls free.
Existing theme and fake-call tools are grandfathered free as well.

Proposed NEW optional conveniences are restricted to template-library and
itinerary-organization workflows. They cannot modify the ability to set or
complete normal check-ins, alerts, fallback behavior, relevant notifications,
privacy, or data access. No convenience feature is actually available to buy.
The proposed future plan prices (if validated) are ₹99/individual and
₹199/household per month; these are hypotheses, not listed products.
Never sell precise location, incident details, or payment-priority dispatch.
Never interrupt an incident/recovery with commercial prompts, including an
unknown state, a closing request, offline state, or an unresolved recovery journal.

## Policy contract

The isolated pure feature classification has an explicit allowlist for existing
free features, an explicit limited allowlist for future optional conveniences,
and an unknown-feature result. It is **not** a general application authorization
or a feature router. "Allowed" on a free feature means billing may not block it.
Unknown or newly implemented safety features must be added to free coverage,
not routed through a paid check. Existing safety paths must stay independent.

For optional routes only, a future server composition root must supply the
authenticated account and non-anonymous/open account state, server-derived
incident/recovery context, server-controlled rollout/offered feature IDs,
per-feature allowed provider product IDs, server clock and independently
verified record reader. Defaults do not offer anything; incident or unknown
state never reads billing; missing/revoked/refunded/stale/mismatched records
deny optional conveniences. A temporary provider failure disables **only** the
optional convenience. The normalized record shape (`accountId`, `source`,
`productId`, `status`, `verifiedAtMs`, `validUntilMs`) carries no raw receipt
or purchase token. Its source marker is not a cryptographic attestation:
verification and storage are trusted server adapter responsibilities. There is
no checkout or purchase UI; `checkoutAvailable` is always false.

The 24-hour verification age is an initial conservative policy, not a store SLA.
Future verified cancellation may preserve access until the actual paid expiry
if the store confirms it; refund/revocation and expiry remove only optional
benefits. Verify and normalize all vendor-specific states before rollout.
Do not use a client receipt, local preference, client-supplied UID or plan,
profile field, client clock, checkout redirect, or success animation as proof.

## Integration gates before any enablement

1. Establish merchant eligibility and lawful distribution for India. For digital
   features distributed via Play, follow Play Billing policy and subscription
   rules. India alternative billing is a separate qualified program, not a
   fee-free workaround. Do not ship a random Stripe/Razorpay link within apps.
   [Play payments](https://support.google.com/googleplay/android-developer/answer/9858738)
   · [India alternative billing](https://support.google.com/googleplay/android-developer/answer/13306652)
   · [Play service fees](https://support.google.com/googleplay/android-developer/answer/112622)
   · [Play Billing integration](https://developer.android.com/google/play/billing/integrate).
   Keep current direct APK and iOS unpublished billing path separate. Check
   Apple policy and eligibility if iOS later becomes viable:
   [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/).
2. Implement provider-authoritative verification in a narrowly scoped server:
   authenticate account, bind purchase token to one account and approved
   product/package/environment, use current Android Publisher APIs, validate
   purchase and subscription state, expiry, acknowledgment and revocation.
   Verify notifications, handle retries/reconciliation idempotently and never
   trust client claims or notification payload alone. Protect secrets with
   minimum privileges; no raw tokens in logs/responses.
   [Secure Play Billing backend](https://developer.android.com/google/play/billing/security)
   · [Subscription lifecycle](https://developer.android.com/google/play/billing/lifecycle/subscriptions).
3. Make server-authoritative entitlement store default deny to direct clients,
   verify real Firestore rules in emulator, account deletion/retention policies,
   prevent old account or purchase replay, support refund/restore/cancel/expiry,
   fixture-test ownership and duplicate events. Avoid storing user location,
   contact lists or incident metadata in billing records.
4. Verify normal safety flows in both free and paid/offline/error states using
   drills/mock transactions (no real SOS), including app startup, notification
   permissions, active/unknown recovery, account transitions, and local helpers.
   Surface actual paid status only after verified server result. No prompts on
   emergency paths. Price, cadence, cancellation, tax and service boundaries
   must be visible before a purchase.
5. Test real store sandbox independently with approved merchant account and
   restricted permissions, then review privacy disclosures, regional rules,
   platform policies, consumer rights and payment accounting before public use.
   No live checkout, actual charge, cloud changes, credentials or deployments
   are authorized in this branch.

## Synthetic tests

`node --test test/entitlement_policy.test.js` (from `functions/`) exercises:
free features and no reads despite billing failure, default/offered/unknown
classification, safety incident pause, identity/account eligibility, feature
product and owner binding, time bounds and revoked/refunded/expired records,
missing/failing adapter handling, and disabled checkout even for a synthetic
verified record. No network/provider/emergency activity. These tests do not
prove actual store verification, app integration or database rules.
