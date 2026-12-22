# SOS client recovery (development-only)

Base: Guardian 3 main commit `3a4c877368967dbbb7f1f4845e529a7b80218f1d`.
This branch does **not** claim a completed emergency reliability release,
real handset delivery, a safe outcome, a signed APK, or production readiness.

- A Circle SOS records its stable UUID, original intent timestamp and
  nullable explicit closure action in owner-scoped secure storage before
  transport (best effort, up to one second before emergency fallback).
  There are no locations, phone numbers, names, contact identifiers,
  messages, tokens, or raw account email in the persisted value.
- Concurrent same-owner journal operations serialize; other account data is
  separated. Explicit cancellation and mark-safe are distinct; retries use
  the original action. A known pending closure prevents reservation from
  reopening the request. Account and active SOS generation are checked
  after the storage boundary and before transport.
- The existing direct call is retained when local storage fails or times
  out: an emergency path must not be disabled by local storage. Consequently
  durable recovery is best effort under a storage fault. The recovered
  screen warns when the store cannot be checked. Never replay a create,
  SMS, push, location attachment or new emergency on restart.
- Persist mark-safe intent before waiting for the in-flight Circle create
  result. Retrying a previously chosen closure requires the same account,
  stable ID, original timestamp and original explicit action. The legacy
  preferences closure queue remains for prior releases/storage failure.
  Missing, expired, offline, denied or unknown responses do not confirm
  closure. Only authenticated server responses with matching SOS identity
  and explicit safe/cancelled state clear the local reminder. The
  authoritative sent list may reconcile a lost response.
- Recover through emergency provider initialization/account return and
  Circle refresh/resume. The Circle screen shows the previous request as
  unconfirmed and requires explicit user confirmation before requesting
  safe closure if they did not previously do so. No new rescue notification
  or "delivered" inference. Retention (2h, 32 entries/account) is a privacy
  and resource bound; local expiry is not a safe outcome. No continuous
  OS background wake promised. Physical OS storage guarantees still untested.
- Nearby Help records the opaque request identity and conservative expected
  expiry before dispatch, retains uncertain reminders when absent from a list,
  and removes the cached identity on a successfully completed explicit closure
  action. No additional nearby dispatch occurs on restart.
- SOS logging no longer includes raw location/transport errors that might
  contain sensitive fields or an opaque alert identifier. Existing private
  history data still needs its own retention/minimization audit.

## Protocol / release gating

The corresponding backend development must accept a new SOS create with
`startedAt` (original intent; server enforces freshness), and an explicit
`safe` or `cancel` closure with `kind:'sos'` and original `startedAt`
for owner-bound pre-create terminal tombstones. The client accepts only
matching explicit server terminal states, never a missing-record error.
Legacy server can close a previously created SOS, but cannot prevent the
late-create reopening race without a tombstone. Legacy APK compatibility
and a coordinated protocol upgrade are required. Do not deploy an
incompatible backend or this client until the combined exact source is
validated with a versioned rollout. The existing server is authoritative
for closed/expired states; the journal is not trusted server evidence.

## Verification

Synthetic Flutter tests at
`test/core/services/sos_recovery_journal_test.dart` cover owner separation,
stable IDs/timestamps, minimal persisted fields, close-before-create,
intent preservation under concurrent writes, wrong/missing/expired/mismatched
closure receipts, local retention, malformed values, and bounded storage.
Use `flutter test test/core/services/sos_recovery_journal_test.dart` and
the existing recipient, nearby cache, browser and full Flutter suites.
No actual emergency data, notifications, network calls or location sharing.
This review environment has no Flutter/Dart SDK; these new Flutter tests
were written but **not run**. Source review and static contract checks are
not runtime verification. Required before merge/release: pinned Flutter
3.32.6 analyze/format/test; exact Android compile; emulator tests covering
time-outs, double-tap/gesture, process kill/restart, same/different auth,
close-before-create and backend tombstone races; retail Android locked-screen
and notification permissions/device delivery, backend fault injection and
staffed pilot. Never use real 112 calls or real emergency notifications for
automated tests.


## Cross-review: explicit cancellation (child change)

Reviewed the corresponding backend candidate
`f9017bbbc8e1b2b5d0316c0c818c337de79b1a44`. Its `circle_intent.js`
enforces original SOS create timestamp within five minutes (10s future
tolerance), recovered explicit closure within two hours, and 24h
owner-bound pre-create tombstone. Existing safe/cancel results include
matching ID, kind, terminal state and terminal/closureRecorded markers.
The client preserves original timestamp, never invents one for an old
legacy fallback, and never treats absent, expired, mismatched or explicitly
nonterminal receipts as closure confirmation.

The sending-state UI's **Cancel SOS** is not a declaration of safety.
It now passes explicit cancellation all the way to the local status,
Circle closure/action fallback and SMS policy. Only the separately
labelled “I'm Safe” action can request safe; no automatic safety-confirmation
SMS is generated by a cancellation. A successful local stop shows a
message to review Circle or earlier Nearby requests for actual closure
confirmation. The legacy fallback queue keeps explicit action and known
original timestamp even if secure storage fails. The existing Nearby
closure queue has no outcome field and the backend conservatively defaults
to cancelled; it does not issue a false safe assertion. Explicit Nearby
outcome propagation still needs separate durable-contract design.

Extra synthetic Flutter tests cover cancellation versus actual safe
confirmation during SMS, explicit contradictory receipt markers, and
fallback action/time compatibility. Nine source-contract assertions pass
in the read-only review; Flutter runtime execution is pending in the
parent's verified SDK environment.
