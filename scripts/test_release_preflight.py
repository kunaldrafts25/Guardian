import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from io import BytesIO
import tempfile
import unittest
from pathlib import Path
from threading import Thread
from unittest.mock import patch
from urllib.error import HTTPError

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
    release_json,
)


def reply(url, status, data):
    return HTTPError(url, status, "", {}, BytesIO(json.dumps(data).encode()))


def release_responses(origin, health, *, health_url=None, protected=None):
    def respond(request, timeout):
        if request.full_url == origin + "/healthz":
            return reply(health_url or request.full_url, 200, health)
        assert request.get_method() == "POST"
        assert request.get_header("Authorization") is None
        assert request.data == {
            "/circle": b'{"data":{"action":"list"}}',
            "/staffedPlaces": b'{"data":{"action":"directory"}}',
            "/listNearbyHelp": b'{"data":{}}',
        }["/" + request.full_url.rsplit("/", 1)[1]]
        status, body = (protected or {}).get(request.full_url, (
            401, {"error": {"status": "UNAUTHENTICATED"}},
        ))
        response = reply(request.full_url, status, body)
        if status >= 300:
            raise response
        return response
    return respond


class ReleasePreflightTest(unittest.TestCase):
    def test_direct_release_requires_circle_and_disabled_dispatch_without_redirect(self):
        origin = "https://nearby.guardian.org"
        required = {"service": "guardian-nearby-help", "circleProtocol": 1,
                    "publicDispatch": False, "inviteOnlyPilot": False}
        with patch("release_preflight.open_release_url") as fetch:
            fetch.side_effect = release_responses(origin, {**required, "publicDispatch": True})
            self.assertFalse(live_nearby_service(origin))
            fetch.side_effect = release_responses(origin, {**required, "circleProtocol": True})
            self.assertFalse(live_nearby_service(origin))
            fetch.side_effect = release_responses(origin, required)
            self.assertTrue(live_nearby_service(origin))
            fetch.side_effect = release_responses(origin, required, health_url="https://another.example/healthz")
            self.assertFalse(live_nearby_service(origin))
            self.assertFalse(live_nearby_service(origin + "/v1"))

    def test_closed_pilot_requires_active_invite_only_dispatch(self):
        origin = "https://nearby.guardian.org"
        with patch("release_preflight.open_release_url") as fetch:
            health = {"service": "guardian-nearby-help", "circleProtocol": 1}
            for public, invited, accepted in ((False, True, True), (True, False, False), (False, False, False)):
                with self.subTest(public=public, invited=invited):
                    fetch.side_effect = release_responses(origin, {
                        **health, "publicDispatch": public, "inviteOnlyPilot": invited,
                    })
                    self.assertEqual(live_nearby_service(origin, closed_pilot=True), accepted)
                    self.assertEqual(live_nearby_service(origin), not public and not invited)

    def test_release_probe_requires_guardian_authentication_on_each_route(self):
        origin = "https://nearby.guardian.org"
        health = {"service": "guardian-nearby-help", "circleProtocol": 1,
                  "publicDispatch": False, "inviteOnlyPilot": False}
        with patch("release_preflight.open_release_url") as fetch:
            fetch.side_effect = release_responses(origin, health)
            self.assertTrue(live_nearby_service(origin))
            self.assertEqual(
                [call.args[0].full_url for call in fetch.call_args_list],
                [origin + route for route in ("/healthz", "/v1/circle", "/v1/staffedPlaces", "/v1/listNearbyHelp")],
            )
            for route, status, body in (
                ("circle", 200, {"result": []}),
                ("staffedPlaces", 401, {"error": {"status": "other"}}),
                ("listNearbyHelp", 302, {}),
            ):
                with self.subTest(route=route, status=status):
                    fetch.side_effect = release_responses(origin, health, protected={
                        origin + "/v1/" + route: (status, body),
                    })
                    self.assertFalse(live_nearby_service(origin))

    def test_release_url_does_not_follow_redirects(self):
        paths = []

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                paths.append(self.path)
                self.send_response(302)
                self.send_header("Location", "/redirected")
                self.end_headers()

            def log_message(self, *args):
                pass

        with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
            worker = Thread(target=server.serve_forever)
            worker.start()
            try:
                origin = f"http://127.0.0.1:{server.server_port}"
                self.assertIsNone(release_json(origin + "/healthz", 200))
                self.assertEqual(paths, ["/healthz"])
            finally:
                server.shutdown()
                worker.join()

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
