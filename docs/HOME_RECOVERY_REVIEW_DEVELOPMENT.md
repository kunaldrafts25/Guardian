# Home recovery review overlay

This change is an intentionally source-only UI overlay based on calm
home candidate `865932e3837afb413d79d32c2673b5df1097234e`. It depends on
the client SOS recovery journal and explicit closure candidate
`ff37f0501384081e6ca4390869321fcc0fbc65ff`; apply the overlay to the
combined development branch, not as a standalone build or production
release.

Home emergency and dialer actions stay first and available; the device-local
emergency state is still authoritative for current controls. When the user
is signed in and that state is idle, the new card reads the current owner's
existing secure journal. A prior possible unresolved request or unconfirmed
closure is clearly marked as uncertain and has a Review Circle action.
If the local store is slow/unavailable, the card says so without hiding
emergency tools. Empty journal produces no card and no safety claim.
The widget reads no coordinates, contact details, recipient or opaque
request IDs into the UI; it does not replay, close, send or create an SOS.
It refreshes when mounted for an idle state, when the account changes,
on app resume and after the review screen returns. Late old-account
results are discarded by the owner-keyed FutureBuilder.

Synthetic widget tests cover no reminder, unconfirmed request, queued
closure, unavailable storage and late old-account result. These need to
run with the verified Flutter 3.32.6/Dart 3.8.1 combined checkout:
`flutter test test/features/dashboard/home_recovery_review_test.dart`,
then existing home/emergency/provider/journal suites and analyze. Only
source-contract review was performed in the read-only child; this is not
a test-run claim, a public deployment, live SOS, or delivery/safe assertion.
