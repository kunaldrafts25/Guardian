"""Check local inputs before building a public Guardian artifact."""

import argparse
from http.client import HTTPException
import ipaddress
import json
from pathlib import Path
import platform
import re
import shutil
import subprocess
from urllib.parse import urlparse
from urllib.error import HTTPError
from urllib.request import HTTPRedirectHandler, Request, build_opener


ROOT = Path(__file__).resolve().parents[1]
PROJECT_ID = "guardian-70059"
PROJECT_NUMBER = "530178096868"
ANDROID_PACKAGE = "com.company.guardian"
ANDROID_APP_ID = "1:530178096868:android:b704b50d73adde892f36f1"
SIGNING_FIELDS = ("storeFile", "storePassword", "keyAlias", "keyPassword")


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


open_release_url = build_opener(NoRedirect()).open


def release_json(endpoint, expected_status, *, data=None):
    request = Request(endpoint, data=data, headers={
        "User-Agent": "Guardian-Release-Preflight/1.0",
        "Accept": "application/json",
        **({"Content-Type": "application/json"} if data is not None else {}),
    })
    try:
        response = open_release_url(request, timeout=5)
    except HTTPError as error:
        response = error
    with response:
        if response.getcode() != expected_status or response.geturl() != endpoint:
            return None
        return json.loads(response.read(2048))


def enabled(config, key):
    value = config.get(key)
    return value is True or value == "true"


def configured(value):
    return isinstance(value, str) and bool(value.strip())


def live_nearby_service(value, *, closed_pilot=False):
    if not public_https_url(value):
        return False
    url = urlparse(value)
    if url.path not in ("", "/") or url.query or url.fragment:
        return False
    origin = value.rstrip("/")
    try:
        health = release_json(origin + "/healthz", 200)
        if (not isinstance(health, dict) or health.get("service") != "guardian-nearby-help"
                or type(health.get("circleProtocol")) is not int
                or health["circleProtocol"] != 1 or health.get("publicDispatch") is not False
                or health.get("inviteOnlyPilot") is not closed_pilot):
            return False
        for route, data in (
            ("circle", b'{"data":{"action":"list"}}'),
            ("staffedPlaces", b'{"data":{"action":"directory"}}'),
            ("listNearbyHelp", b'{"data":{}}'),
        ):
            result = release_json(origin + "/v1/" + route, 401, data=data)
            error = result.get("error") if isinstance(result, dict) else None
            if not isinstance(error, dict) or error.get("status") != "UNAUTHENTICATED":
                return False
        return True
    except (OSError, ValueError, HTTPException):
        return False


def public_https_url(value):
    try:
        url = urlparse(str(value))
        host = (url.hostname or "").rstrip(".")
        if (url.scheme != "https" or url.username is not None or url.password is not None
                or not host or any(char.isspace() for char in str(value))):
            return False
        # Evaluating the port also rejects malformed numeric port values.
        if url.port == 0:
            return False
        try:
            address = ipaddress.ip_address(host)
            return address.is_global and not address.is_multicast
        except ValueError:
            return bool(re.fullmatch(r"[a-z0-9-]+(\.[a-z0-9-]+)+", host)) and not host.endswith(
                (".example", ".invalid", ".localhost", ".local", ".test")
            )
    except ValueError:
        return False


def read_assignments(path, separator="="):
    contents = path.read_text(encoding="utf-8-sig")
    return dict(re.findall(
        rf"^[ \t]*([A-Za-z_][A-Za-z0-9_]*)[ \t]*[{separator}][ \t]*(.*?)[ \t]*$",
        contents, re.MULTILINE,
    ))


def android_registration_client(path, app_id):
    try:
        registration = json.loads(path.read_text(encoding="utf-8-sig"))
        project = registration["project_info"]
        if (project["project_id"], str(project["project_number"])) != (PROJECT_ID, PROJECT_NUMBER):
            return None
        for client in registration["client"]:
            info = client.get("client_info", {})
            if (info.get("android_client_info", {}).get("package_name") == ANDROID_PACKAGE
                    and info.get("mobilesdk_app_id") == app_id):
                return client
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        pass
    return None


def has_android_web_oauth(client):
    entries = client.get("oauth_client")
    return isinstance(entries, list) and any(
        isinstance(entry, dict) and entry.get("client_type") == 3
        and isinstance(entry.get("client_id"), str)
        and re.fullmatch(rf"{PROJECT_NUMBER}-[A-Za-z0-9_-]+\.apps\.googleusercontent\.com", entry["client_id"])
        for entry in entries
    )


def ios_oauth_pair_matches(client_id, reversed_id):
    return bool(re.fullmatch(r"[0-9]+-[A-Za-z0-9_-]+\.apps\.googleusercontent\.com", client_id)
                and reversed_id == ".".join(reversed(client_id.split("."))))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["android", "ios", "web"])
    parser.add_argument("--config", type=Path, default=ROOT / "guardian.config.json")
    parser.add_argument("--direct-download", action="store_true",
                        help="Check the signed Android APK configuration for direct distribution.")
    parser.add_argument("--closed-pilot", action="store_true",
                        help="Require an active invite-only service for a private direct-download APK.")
    parser.add_argument("--sms-approved", action="store_true",
                        help="Confirm Play approval for the automatic SMS variant.")
    args = parser.parse_args()
    if args.direct_download and args.target != "android":
        parser.error("Direct download supports Android only.")
    if args.closed_pilot and not args.direct_download:
        parser.error("Closed pilot requires --direct-download.")
    try:
        config = json.loads(args.config.read_text(encoding="utf-8-sig"))
    except (OSError, ValueError):
        parser.exit(2, "Could not read a valid local release configuration.\n")
    if not isinstance(config, dict):
        parser.exit(2, "The local release configuration must be a JSON object.\n")

    missing = []
    if config.get("FIREBASE_PROJECT_ID", PROJECT_ID) != PROJECT_ID:
        missing.append(f"The {PROJECT_ID} Firebase project for the public build")
    if str(config.get("FIREBASE_MESSAGING_SENDER_ID", PROJECT_NUMBER)) != PROJECT_NUMBER:
        missing.append(f"The messaging sender ID registered for {PROJECT_ID}")
    app_id = config.get(f"FIREBASE_{args.target.upper()}_APP_ID")
    if app_id is not None and (
        not isinstance(app_id, str)
        or not re.fullmatch(rf"1:{PROJECT_NUMBER}:{args.target}:[A-Za-z0-9]+", app_id)
    ):
        missing.append(f"A {PROJECT_ID} Firebase app ID for {args.target}")
    required = [f"FIREBASE_{args.target.upper()}_API_KEY"]
    if args.target == "web":
        required += ["GOOGLE_MAPS_API_KEY_WEB", "FIREBASE_WEB_VAPID_KEY",
                     "GUARDIAN_RECAPTCHA_SITE_KEY"]
    if args.target == "android":
        if args.direct_download:
            if not live_nearby_service(config.get("GUARDIAN_BACKEND_URL", ""), closed_pilot=args.closed_pilot):
                mode = "an active invite-only staffed pilot" if args.closed_pilot else "staffed dispatch disabled"
                missing.append(f"GUARDIAN_BACKEND_URL for the live Circle v1 HTTPS service with {mode} and protected API routes")
            if not enabled(config, "GUARDIAN_DIRECT_DOWNLOAD"):
                missing.append("GUARDIAN_DIRECT_DOWNLOAD enabled")
            if enabled(config, "GUARDIAN_ANDROID_AUTOMATIC_SMS"):
                missing.append("Automatic SMS disabled for direct distribution")
        else:
            required += ["GOOGLE_MAPS_API_KEY_ANDROID"]
        signing = ROOT / "android/key.properties"
        google_services = ROOT / "android/app/google-services.json"
        if not signing.is_file():
            missing.append("Android release signing in android/key.properties")
        else:
            try:
                signing_fields = read_assignments(signing, "=:")
            except (OSError, ValueError):
                signing_fields = {}
            for key in SIGNING_FIELDS:
                if not configured(signing_fields.get(key)):
                    missing.append(f"{key} in android/key.properties")
        android_client = android_registration_client(google_services, app_id or ANDROID_APP_ID)
        if android_client is None:
            missing.append(f"An Android google-services.json matching {PROJECT_ID}, the package, and the Firebase App ID")
        elif not has_android_web_oauth(android_client):
            missing.append("An updated Android google-services.json with the Firebase Google Sign-In web OAuth client")
        if enabled(config, "GUARDIAN_ANDROID_AUTOMATIC_SMS") and not args.sms_approved:
            missing.append("Play SMS permission approval for the selected build")
    if args.target == "ios":
        native = ROOT / "ios/Runner/Config.xcconfig"
        fields = {}
        if native.is_file():
            try:
                fields = read_assignments(native)
            except (OSError, ValueError):
                pass
        for key in ("GOOGLE_MAPS_API_KEY", "GOOGLE_SIGN_IN_CLIENT_ID",
                    "GOOGLE_SIGN_IN_REVERSED_CLIENT_ID"):
            if not configured(fields.get(key)):
                missing.append(f"{key} in ios/Runner/Config.xcconfig")
        client_id = fields.get("GOOGLE_SIGN_IN_CLIENT_ID", "")
        reversed_id = fields.get("GOOGLE_SIGN_IN_REVERSED_CLIENT_ID", "")
        if client_id and reversed_id and not ios_oauth_pair_matches(client_id, reversed_id):
            missing.append("Matching Google OAuth client ID and reversed URL scheme in ios/Runner/Config.xcconfig")
        if not enabled(config, "GUARDIAN_IOS_SOCIAL_SIGN_IN"):
            missing.append("GUARDIAN_IOS_SOCIAL_SIGN_IN enabled after provider setup")
        xcode = shutil.which("xcodebuild") if platform.system() == "Darwin" else None
        version = subprocess.run([xcode, "-version"], capture_output=True, text=True).stdout if xcode else ""
        match = re.search(r"Xcode (\d+)", version)
        if not match or int(match[1]) < 26:
            missing.append("Xcode 26 or newer on a Mac")

    for key in required:
        if not configured(config.get(key)):
            missing.append(key)
    if not public_https_url(config.get("GUARDIAN_PRIVACY_POLICY_URL", "")):
        missing.append("GUARDIAN_PRIVACY_POLICY_URL as a public HTTPS URL")
    if not args.direct_download and not enabled(config, "GUARDIAN_ENABLE_APP_CHECK"):
        missing.append("GUARDIAN_ENABLE_APP_CHECK enabled after platform registration")

    if missing:
        build = "Closed pilot" if args.closed_pilot else "Public release"
        parser.exit(1, "\n".join([f"{build} configuration is incomplete."] + [
            f"- {item}" for item in missing
        ]) + "\n")
    if args.closed_pilot:
        print("Local Android pilot inputs are present. Distribute the APK only to invited testers.")
    else:
        print(f"Local {args.target} release inputs are present. Run the staging and device checks before publishing.")


if __name__ == "__main__":
    main()
