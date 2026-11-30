import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from release_preflight import (
    ANDROID_APP_ID,
    ANDROID_PACKAGE,
    PROJECT_ID,
    PROJECT_NUMBER,
    android_registration_client,
    enabled,
    has_android_web_oauth,
    ios_oauth_pair_matches,
    public_https_url,
    live_nearby_service,
    read_assignments,
)


class ReleasePreflightTest(unittest.TestCase):
    def test_direct_release_requires_public_dispatch_with_no_health_redirect(self):
        origin = "https://nearby.guardian.org"
        with patch("release_preflight.urlopen") as fetch:
            response = fetch.return_value.__enter__.return_value
            response.geturl.return_value = origin + "/healthz"
            response.read.return_value = b'{"service":"guardian-nearby-help","publicDispatch":true}'
            self.assertTrue(live_nearby_service(origin))
            response.read.return_value = b'{"service":"guardian-nearby-help","publicDispatch":false}'
            self.assertFalse(live_nearby_service(origin))
            response.geturl.return_value = "https://another.example/healthz"
            response.read.return_value = b'{"service":"guardian-nearby-help","publicDispatch":true}'
            self.assertFalse(live_nearby_service(origin))
            self.assertFalse(live_nearby_service(origin + "/v1"))

    def test_closed_pilot_requires_active_invite_only_dispatch(self):
        origin = "https://nearby.guardian.org"
        with patch("release_preflight.urlopen") as fetch:
            response = fetch.return_value.__enter__.return_value
            response.geturl.return_value = origin + "/healthz"
            health = {"service": "guardian-nearby-help"}
            for public, invited, accepted in ((False, True, True), (True, False, False), (False, False, False)):
                with self.subTest(public=public, invited=invited):
                    response.read.return_value = json.dumps({
                        **health, "publicDispatch": public, "inviteOnlyPilot": invited,
                    }).encode()
                    self.assertEqual(live_nearby_service(origin, closed_pilot=True), accepted)
                    self.assertEqual(live_nearby_service(origin), public)

    def test_flags_match_flutter_defines(self):
        for value in (True, "true"):
            self.assertTrue(enabled({"flag": value}, "flag"))
        for value in (False, "false", "True", " true", 1, None):
            self.assertFalse(enabled({"flag": value}, "flag"))

    def test_privacy_url_requires_public_https(self):
        self.assertTrue(public_https_url("https://guardian-64640.web.app/privacy.html"))
        for value in (
            "https://localhost",
            "https://10.0.0.1/privacy",
            "https://127.0.0.1/privacy",
            "https://[::1]/privacy",
            "https://guardian.example./privacy",
            "https://user:pw@guardian-64640.web.app/privacy.html",
            "https://guardian-64640.web.app:broken/privacy.html",
            "http://guardian-64640.web.app/privacy.html",
        ):
            self.assertFalse(public_https_url(value), value)

    def test_android_registration_must_match_the_project_and_package(self):
        registration = {
            "project_info": {"project_id": PROJECT_ID, "project_number": PROJECT_NUMBER},
            "client": [{"client_info": {
                "android_client_info": {"package_name": ANDROID_PACKAGE},
                "mobilesdk_app_id": ANDROID_APP_ID,
            }}],
        }
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "google-services.json"
            path.write_text(json.dumps(registration), encoding="utf-8")
            self.assertEqual(android_registration_client(path, ANDROID_APP_ID), registration["client"][0])
            self.assertIsNone(android_registration_client(path, "wrong-app"))
            registration["project_info"]["project_id"] = "demo-guardian"
            path.write_text(json.dumps(registration), encoding="utf-8")
            self.assertIsNone(android_registration_client(path, ANDROID_APP_ID))
            path.write_text("{", encoding="utf-8")
            self.assertIsNone(android_registration_client(path, ANDROID_APP_ID))

    def test_android_google_sign_in_requires_project_web_client(self):
        web_client = f"{PROJECT_NUMBER}-web-client.apps.googleusercontent.com"
        self.assertFalse(has_android_web_oauth({}))
        self.assertFalse(has_android_web_oauth({"oauth_client": [{"client_type": 1, "client_id": web_client}]}))
        self.assertFalse(has_android_web_oauth({"oauth_client": [{"client_type": 3, "client_id": "123-other.apps.googleusercontent.com"}]}))
        self.assertTrue(has_android_web_oauth({"oauth_client": [{"client_type": 3, "client_id": web_client}]}))

    def test_ios_oauth_requires_a_matching_reverse_scheme(self):
        client_id = "1234-abc.apps.googleusercontent.com"
        self.assertTrue(ios_oauth_pair_matches(client_id, "com.googleusercontent.apps.1234-abc"))
        self.assertFalse(ios_oauth_pair_matches(client_id, "com.googleusercontent.apps.other"))

    def test_empty_assignment_does_not_consume_next_value(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "Config.xcconfig"
            path.write_text("FIRST =\nSECOND = next\n", encoding="utf-8")
            self.assertEqual(read_assignments(path), {"FIRST": "", "SECOND": "next"})
