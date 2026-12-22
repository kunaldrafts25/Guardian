# Staffed pilot reliability — development gate

This branch is not production sign-off. Both callable and standalone paths require the server enable flag `GUARDIAN_ENABLE_STAFFED_PILOT=true`, an explicit allowlist, and absent/false pause flag. Unknown pause values disable dispatch. A helper must hold current verified duty, consent and installation/session binding. Existing pre-consent records cannot dispatch; clients must explicitly re-enrol. A closed or expired alert does not start a new send.

The Firestore alert contains a bounded durable push record. Claim fencing and the pre-send in-flight marker suppress unknown-result replay. Known transient per-recipient failures retry at most five times, with one minute minimum for rate limiting. Provider acceptance is **not** device delivery or human acceptance. Unknown outcome is deliberately not resent. FCM cannot provide exactly-once delivery, nor can a closure retract an in-flight notification. No tokens or coordinates are stored in the outbox. The notification payload contains only generic copy and expiry; no private location.

The standalone `node standalone.js --reconcile-nearby-once` pass consumes bounded durable markers. A timer is convenience, not durable scheduling. A separately approved externally supervised scheduler, deployed composite index, retention/TTL maintenance, monitoring and staff drills are required before pilot admission. No new scheduler/provider resources have been provisioned.

Circle: new SOS creates require original intent `startedAt` in milliseconds (five-minute window and ten-second future tolerance). Existing owned idempotent requests still return their stored state. Pre-create safe/cancel with `kind:sos`, original timestamp no older than two hours, and same owner+UUID creates a terminal tombstone retained for 24 hours, bounded per owner. First terminal state wins; a delayed create cannot reopen it. The old APK must not be deployed against the changed creation contract until updated and tested. Existing legacy owned close remains valid. No claim of exactly-once Circle FCM; closure cannot retract an already accepted send.

Proof includes local synthetic Node tests plus bounded direct Firestore transaction fixtures. Full client compatibility, real provider/device receipts, operational outage and staff scenarios remain release gates; no real alerts, live services, or deployed changes.

## Isolated Firestore transaction gate

The existing CI pin Firebase Tools 14.27.0 specifies Firestore emulator 1.19.8: 63,634,791 bytes with SHA256 `9d43599ed6151199e8d604dc87fac51218e49e5f3a48519b1ae560bbe5e3382d`. Verify via the [official metadata](https://raw.githubusercontent.com/firebase/firebase-tools/v14.27.0/src/emulator/downloadableEmulatorInfo.json). No Auth, Functions or FCM service is needed for this bounded transaction test. Use Node 22, Java 21, and the exact npm lockfile. Install in a disposable checkout (`npm --prefix functions ci --omit=dev --ignore-scripts --engine-strict --no-audit --no-fund`). Do not point this test at any real project.

Start verified jar (only loopback, only demo project); create a disposable deny-all client rules file first (`rules_version = '2'; service cloud.firestore { match /databases/{database}/documents { match /{document=**} { allow read, write: if false; } } }`). Direct emulator Admin SDK tests bypass rules; these rules prevent accidental client access.

```sh
java -Xmx768m -jar firestore-emulator.jar --host 127.0.0.1 --port 18181 --project_id demo-guardian --single_project_mode true --single_project_mode_error true --rules deny-all-test.rules
```

In another shell with no service credentials or Firebase configuration, use:

```sh
unset GOOGLE_APPLICATION_CREDENTIALS FIREBASE_CONFIG
export FIRESTORE_EMULATOR_HOST=127.0.0.1:18181 GCLOUD_PROJECT=demo-guardian
export NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost
node --test --test-concurrency=1 functions/test/pilot_reliability.test.js functions/test/nearby_push.test.js functions/test_support/pilot_transaction_gate.cjs
```

Stop the emulator after tests; no persisted data or service account. The focused direct-Admin tests do not exercise deployed Firestore rules, real messaging, authentication middleware, production composite indexes, or true client/network delivery. Full release gate remains open.

### Recorded synthetic verification

On the exact backend parent `f9017bbbc8e1b2b5d0316c0c818c337de79b1a44`, with the focused loopback guards and fixture added here:

- Node 22.22.0, Java 21.0.13.1, Firestore emulator 1.19.8 exact expected SHA256 and size; npm frozen runtime install 207 packages, lifecycle scripts disabled.
- Five pure tests passed and five existing push transaction regressions passed: recipient-specific retry, invalid registration clearance, concurrent claim vs close, newly invited helper, quota delay/ambiguous batch, abandoned claim recovery. The combined invocation exited 124 due a 150-second wall-clock cap **after** those ten tests passed; it did not reach the additional Circle fixture.
- Separate isolated emulator invocation of `functions/test_support/pilot_transaction_gate.cjs`: 4/4 passed, process exit 0; closure-before-create with replay and foreign-owner rejection; missing/stale intent leaves no reservation; concurrent create/cancel ends terminal; expired reconciliation markers clear and pause prevents further work.
- Only synthetic IDs, no actual FCM, no authentication emulator, no live projects, no deployments. No production acceptance claim. Emulator lifecycle was bounded and stopped on shell exit. The slow shared QA host required split runs; the timings are not production latency benchmarks.
- Separate isolated emulator invocation with `--test-name-pattern='expired persisted in-flight marker'` (nearby push test): 1/1 passed, process exit 0. Persisted marker was recovered as uncertain, only the new recipient sent through a synthetic provider callback, then duplicate invocation caused no send. Total **10 real local Firestore transaction tests + 5 pure tests passed** across the three bounded invocations; no live provider used.
