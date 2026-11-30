<p align="center">
  <img src="android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png" width="104" height="104" alt="Guardian app icon">
</p>

<h1 align="center">Guardian</h1>

<p align="center"><strong>Personal safety tools that connect you with trusted contacts and nearby volunteers.</strong></p>

<p align="center">
  <a href="https://kunaldrafts25.github.io/guardian-downloads/">Official website</a> ·
  <a href="https://github.com/kunaldrafts25/Guardian/releases">Releases and downloads</a> ·
  <a href="https://kunaldrafts25.github.io/guardian-downloads/privacy.html">Privacy</a> ·
  <a href="https://kunaldrafts25.github.io/guardian-downloads/support.html">Support</a>
</p>

<p align="center">
  <a href="https://github.com/kunaldrafts25/Guardian/actions/workflows/flutter_ci.yml"><img alt="Guardian CI" src="https://github.com/kunaldrafts25/Guardian/actions/workflows/flutter_ci.yml/badge.svg?branch=main"></a>
  <a href="https://github.com/kunaldrafts25/Guardian/releases"><img alt="GitHub releases" src="https://img.shields.io/github/v/release/kunaldrafts25/Guardian?include_prereleases&amp;label=preview"></a>
  <a href="pubspec.yaml"><img alt="Flutter client" src="https://img.shields.io/badge/Flutter-3.32.6-02569B?logo=flutter&amp;logoColor=white"></a>
  <a href="firebase.spark.json"><img alt="Firebase backend" src="https://img.shields.io/badge/Firebase-backend-FFCA28?logo=firebase&amp;logoColor=black"></a>
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-6D4AFF"></a>
</p>

<p align="center">
  <a href="https://kunaldrafts25.github.io/guardian-downloads/"><img src="distribution/pages/guardian-together.jpg" width="760" alt="Guardian launch artwork"></a>
</p>

Guardian brings together an SOS control, trusted-contact texts, and Nearby Help, an opt-in service that can invite eligible volunteers in the area. A requester can decide whether to share a precise pin. The app also includes walking directions, arrival check-ins, saved Safe Zones, and an emergency dialer you can open without signing in.

> [!IMPORTANT]
> **Guardian 2.1.0 is available for Android.** Nearby Help is open to verified accounts. In an emergency, contact local emergency services directly when you can. Guardian never automatically dispatches police, ambulance, or other public emergency services.

[Downloads](#downloads-and-status) · [How Guardian works](#how-guardian-works) · [Privacy](#privacy-and-delivery) · [Architecture](#architecture) · [Run locally](#run-locally) · [Verification](#verification) · [Contributing](#contributing)

## Downloads and status

| Distribution | What is available |
| --- | --- |
| 🌐 **Public website** | The [Guardian download site](https://kunaldrafts25.github.io/guardian-downloads/) has the Android release status, installation guidance, privacy policy, and support. |
| 📦 **GitHub developer preview** | The [versioned preview](https://github.com/kunaldrafts25/Guardian/releases/tag/v2.0.0-preview.2) contains source downloads, a static website ZIP, the verified backend image archive, checksums, and release notes. |
| 🤖 **Android** | [Download the signed public APK and checksum](https://github.com/kunaldrafts25/Guardian/releases/tag/v2.1.0). The [official download page](https://kunaldrafts25.github.io/guardian-downloads/releases.html#download) has installation and update instructions. |
| 🍎 **iOS** | Flutter client source and platform integration are in the repo. Public TestFlight and App Store builds are pending. |
| 🖥️ **Web app** | The Flutter client can run locally against Firebase emulators. The public website is a separate static site. |
| 🐳 **Backend image** | A tagged OCI image packages the standalone Nearby Help service. See [backend package](#backend-package) for what it contains and how to run it. |

## How Guardian works

| Feature | What you can do |
| --- | --- |
| **SOS and practice** | Start SOS from the Emergency screen, cancel it during setup, or use practice to learn the controls without sending an alert. Open the emergency dialer directly in the app. |
| **Guardian Circle** | Save up to five trusted contacts. Use a prefilled SMS draft or copy the SOS text. The Android build with approved SMS permission can send automatically when the user has granted permission. |
| **Nearby Help** | Ask opted-in volunteers near the SOS location for help. Review accepts and choose whether to share an exact pin or public meeting point with an eligible helper. |
| **Walking directions** | Search for a destination or choose a saved Safe Zone, open walking navigation in Google Maps, and set an arrival check-in. Map warnings reflect the directions provider and available data. |
| **Arrival check-ins** | Set a timer and mark yourself safe on arrival. Overdue text delivery depends on the configured Android SMS mode, permissions, and whether the app can run. |
| **Safe Zones** | Save places such as home or work. Monitoring uses available location fixes and waits when GPS uncertainty overlaps a zone boundary. |
| **Android SOS gesture** | Enable the Android safety service to use three rapid changes in screen state as an SOS trigger on supported devices. Verify the gesture in practice on your own phone with the service running. |

### Nearby Help from SOS to closure

1. A verified user creates an SOS while online. A willing helper turns on **Available to help** and shares a recent location for matching.
2. The backend can invite up to **25** eligible helpers within **800 m**. A helper’s availability lasts **15 minutes**. Nearby Help remains available in the app if a push is missed.
3. The initial invitation exposes an approximate area. At least two eligible helpers must accept before the requester can grant an exact pin or public meeting point to one selected helper.
4. A precise share expires after **five minutes** or when the SOS ends, whichever comes first. Eligibility is rechecked before the helper can open directions.
5. **I’m Safe** ends the local SOS and requests backend closure. If the connection drops, Guardian saves the closure request and retries. Helpers may see the request until closure is confirmed or it expires.

## Privacy and delivery

- **Location.** Availability is opt-in and time-limited. Nearby invitations show a coarse area. A precise pin requires an explicit share and expires.
- **Trusted contacts.** The direct-download Android build opens a text draft for the user to send. A supported automatic-SMS build can report phone-side submission, while carrier delivery may remain unknown.
- **Push.** Firebase Cloud Messaging submission confirms acceptance by the service. Handset receipt depends on network access, device settings, and the operating system.
- **Safe Zones and routes.** Saved zones are places you choose. Route guidance is subject to map coverage and current conditions.
- **Account control.** The app provides a verified account deletion flow. The public privacy page also describes how to request deletion by email and what data is involved. [Privacy and account deletion](https://kunaldrafts25.github.io/guardian-downloads/privacy.html#delete-account)

Use SOS practice for demonstrations. Use the verified support channel for personal information, security reports, or incidents involving someone’s location. [Guardian support](https://kunaldrafts25.github.io/guardian-downloads/support.html#contact)

## Architecture

~~~mermaid
flowchart LR
    App["Flutter app"]
    Native["Android and iOS device integrations"]
    Auth["Firebase Authentication"]
    API["Nearby Help service"]
    Store[("Cloud Firestore")]
    Push["Firebase Cloud Messaging"]
    Volunteers["Opted-in volunteers"]
    Maps["Google Maps"]

    App --> Native
    App --> Auth
    App -->|Authenticated requests| API
    API --> Store
    API --> Push
    Push --> Volunteers
    App --> Maps
~~~

| Path | Responsibility |
| --- | --- |
| [lib](lib/) | Flutter screens, routing, app state, authentication, SOS, maps, local persistence, and supported device services. |
| [android](android/) and [ios](ios/) | Native platform integration, build settings, signing hooks, and permissions. |
| [functions](functions/) | Nearby Help matching, opt-in, status changes, push, account deletion, and the standalone HTTP entry point. |
| [firebase.json](firebase.json) and [firebase.spark.json](firebase.spark.json) | Emulator and deployment configurations for the Functions and standalone modes. |
| [distribution/pages](distribution/pages/) | Public GitHub Pages source, including the download, privacy, support, and release-status pages. |
| [test](test/), [integration_test](integration_test/), and [scripts](scripts/) | Flutter tests, emulator web entry point, and signing/configuration preflight. |

The Android pilot architecture uses the standalone HTTPS service with Firebase Authentication, Firestore, and FCM. The [Firebase Spark configuration](firebase.spark.json) supports local development without deploying Cloud Functions. The repo also retains the Firebase Functions path for deployments that use that service. An operator runs the standalone service and manages its HTTPS endpoint and Firebase credentials separately.

## Run locally

### Requirements

| Tool | Version or purpose |
| --- | --- |
| Flutter SDK | **3.32.6** on the stable channel. Dart comes with Flutter. |
| Node.js | **22** for the backend and browser tests. |
| Java | **21** for Firebase emulators and **17** for Android builds, matching CI. |
| Android SDK | Platforms 34–36, Build Tools 35.0.0, CMake 3.22.1 and NDK 27.0.12077973. |
| Firebase CLI | CI pins **14.27.0**. Use the demo project for local development. |
| Chromium | Installed with Playwright for browser verification. |

### App against Firebase emulators

From the repository root, install the locked dependencies and build the emulator-only web target.

~~~sh
flutter pub get --enforce-lockfile
npm --prefix functions ci --engine-strict
flutter build web --no-pub \
  --target integration_test/support/emulator_web.dart \
  --dart-define=GOOGLE_MAPS_API_KEY_WEB=emulator-maps-test-key \
  --dart-define=GUARDIAN_PRIVACY_POLICY_URL=https://guardian-policy.example/privacy \
  --output build/emulator-web
~~~

The target is restricted to `127.0.0.1` and the `demo-guardian` project. Start the Firebase emulators in one terminal and serve the build in another. For personal account use, create a test account in the Auth Emulator.

~~~sh
npx --yes firebase-tools@14.27.0 emulators:start --project demo-guardian --only auth,firestore,functions,storage
~~~

~~~sh
python -m http.server 8084 --bind 127.0.0.1 --directory build/emulator-web
~~~

Open `http://127.0.0.1:8084` in a browser. The demo map key is for emulator tests. Production maps and push require a correctly registered client with project-specific settings.

### Native or configured web builds

Copy [guardian.config.example.json](guardian.config.example.json) to the ignored `guardian.config.json` and supply the client settings for a Firebase project you administer. For Android and iOS, set up the platform’s Firebase registration and signing configuration. Keep service credentials and signing keys on systems you control.

~~~sh
flutter run --dart-define-from-file=guardian.config.json
python scripts/release_preflight.py android --direct-download
~~~

The Android direct-download configuration sets `GUARDIAN_DIRECT_DOWNLOAD=true` and `GUARDIAN_ANDROID_AUTOMATIC_SMS=false` and uses a production HTTPS `GUARDIAN_BACKEND_URL`. A public build requires production signing, an install and in-place update on a real phone, and live checks for push, SOS closure, and account deletion.

## Backend package

The container runs the standalone Nearby Help entry point as an unprivileged user. Public dispatch defaults to disabled. The service expects separate Firebase project credentials for live operation and an HTTPS reverse proxy for external access. The packaged port is `8085`.

Download the Linux `amd64` image archive from the [developer preview](https://github.com/kunaldrafts25/Guardian/releases/tag/v2.0.0-preview.2) and load it into Docker. The matching registry tag is `ghcr.io/kunaldrafts25/guardian-backend:2.0.0-preview.2`.

~~~sh
docker load --input guardian-backend-2.0.0-preview.2-linux-amd64.tar.gz
~~~

You can also build and start the image locally from the checked-out source.

~~~sh
docker build --file functions/Dockerfile --tag guardian-backend:local .
docker run --rm --read-only --cap-drop ALL \
  --security-opt no-new-privileges \
  --env GCLOUD_PROJECT=demo-guardian \
  --publish 127.0.0.1:8085:8085 guardian-backend:local
~~~

In another terminal, `curl http://127.0.0.1:8085/healthz` checks process readiness and reports the public dispatch flag. Use the Spark emulator smoke test for an end-to-end Firebase check. The package workflow builds, verifies, and publishes versions from Git tags. [Package workflow](https://github.com/kunaldrafts25/Guardian/actions/workflows/backend_package.yml) · [GitHub Packages](https://github.com/kunaldrafts25/Guardian/packages)

### Hostless pilot

[hostless.yaml](hostless.yaml) builds the `functions` container and configures a single replica with an HTTP health check at `/healthz`. Guardian listens on the platform-assigned `PORT`. Firebase Authentication, Firestore and Cloud Messaging continue to use `guardian-70059`.

Set `GCLOUD_PROJECT=guardian-70059`, `GUARDIAN_PUBLIC_PILOT=false` and `GUARDIAN_PILOT_UIDS` to the comma-separated Firebase UIDs of the invited test accounts. Set `GUARDIAN_FIREBASE_SERVICE_ACCOUNT_JSON` as a private runtime secret using a dedicated service identity with the Firebase permissions needed by the backend. Keep service credentials out of source, the container image, and the APK.

Before sharing a pilot APK, check that the HTTPS endpoint reports `publicDispatch: false` and `inviteOnlyPilot: true`, rejects SOS requests without a Firebase token, and accepts a controlled SOS from an invited account. Check push delivery and closure after an idle interval and a restart. Set the verified HTTPS origin as `GUARDIAN_BACKEND_URL` in the private Android build config and run `python scripts/release_preflight.py android --direct-download --closed-pilot`.

## Verification

The [CI workflow](.github/workflows/flutter_ci.yml) runs against `main` and pull requests:

| Gate | Coverage |
| --- | --- |
| **Flutter** | Static analysis, unit and widget tests, coverage, and release tooling tests. |
| **Firebase** | Security rules, SOS lifecycle, opt-in and location sharing, push behavior, account deletion, full Chromium scenarios, and standalone Spark operation. |
| **Website** | Mobile and desktop layouts, navigation, and internal anchors in Chromium. |
| **Android** | Kotlin SOS gesture tests, release bundle compilation, and debug APK signature, permissions, and checksum validation. |

~~~sh
flutter analyze --no-fatal-infos
flutter test --no-pub --dart-define=GUARDIAN_ANDROID_AUTOMATIC_SMS=true
python -m unittest discover -s scripts
npm --prefix functions exec -- playwright-core install chromium
npm --prefix functions run test:website
npx --yes firebase-tools@14.27.0 emulators:exec --config firebase.spark.json \
  --project demo-guardian --only auth,firestore 'node functions/test_support/standalone_smoke.cjs'
~~~

Use the [release notes](https://github.com/kunaldrafts25/Guardian/releases) to identify a specific build and its checksums. On Linux use `sha256sum -c SHA256SUMS.txt`. On Windows use `Get-FileHash -Algorithm SHA256 <file>` and compare the result with the entry in `SHA256SUMS.txt`.

## Contributing

Open a GitHub issue with the platform, release or commit, steps to reproduce, expected behavior, and what happened. For changes, keep pull requests focused and run the checks for the affected area before opening one. Use demo accounts and test locations in screenshots and reports. Send issues involving private locations, contact details, or account data through support.

[Report an issue](https://github.com/kunaldrafts25/Guardian/issues/new) · [Open a pull request](https://github.com/kunaldrafts25/Guardian/compare) · [Contact support](https://kunaldrafts25.github.io/guardian-downloads/support.html#contact)

Guardian is available under the [MIT License](LICENSE).
