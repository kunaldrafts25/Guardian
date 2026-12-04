"""Drive the actual signed Guardian APK on the dedicated synthetic AVD."""

import argparse
import re
import subprocess
import time
import xml.etree.ElementTree as ET
from pathlib import Path


PACKAGE = "com.company.guardian"
ACTIVITY = f"{PACKAGE}/.MainActivity"
ROOT = Path(__file__).resolve().parents[1]
EVIDENCE = ROOT / "build" / "guardian-ui-qa" / "android"
NODE_BOUNDS = re.compile(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]")


def run(adb, serial, apk, baseline, expect_label, build_number, baseline_build, evidence_dir):
    def command(*parts, check=True):
        return subprocess.run(
            [str(adb), "-s", serial, *map(str, parts)],
            check=check, capture_output=True, timeout=100,
        ).stdout

    def shell(*parts):
        return command("shell", *parts).decode("utf-8", errors="replace")

    def capture(filename):
        (evidence_dir / filename).write_bytes(command("exec-out", "screencap", "-p"))

    def labels():
        result = command("shell", "uiautomator", "dump", "/sdcard/guardian-ui-qa.xml", check=False)
        if b"dumped" not in result.lower():
            return []
        return list(ET.fromstring(command("shell", "cat", "/sdcard/guardian-ui-qa.xml")).iter("node"))

    def state():
        return [s for node in labels() for s in (node.get("text", ""), node.get("content-desc", "")) if s]

    def find(value, *, scroll=0, exact=False):
        deadline = time.monotonic() + 32 + scroll * 4
        if scroll:
            width, height = display_size()
        while time.monotonic() < deadline:
            for node in labels():
                candidates = (node.get("text", "").strip(), node.get("content-desc", "").strip())
                if any(s == value if exact else value in s for s in candidates):
                    return node
            if scroll:
                shell("input", "swipe", width // 2, height * 3 // 4,
                      width // 2, height // 3, 400)
                scroll -= 1
        raise AssertionError(f"Missing UI control {value!r}. Visible labels: {state()}")

    def display_size():
        pixels = re.findall(r"(\d+)x(\d+)", shell("wm", "size"))
        return tuple(map(int, pixels[-1]))

    def point(node):
        a, b, c, d = map(int, NODE_BOUNDS.fullmatch(node.attrib["bounds"]).groups())
        assert c > a and d > b, node.attrib["bounds"]
        return (a + c) // 2, (b + d) // 2

    def tap(value, **options):
        shell("input", "tap", *point(find(value, **options)))

    def boot_app():
        shell("am", "force-stop", PACKAGE)
        result = shell("am", "start", "-W", "-n", ACTIVITY)
        assert "Status: ok" in result, result

    def dialer():
        activities = shell("dumpsys", "activity", "activities")
        return next(line for line in activities.splitlines() if "topResumedActivity=" in line)

    def complete_onboarding(check_gate=False):
        tap("Continue", exact=True)
        find("Ask someone nearby for help")
        if check_gate and expect_label:
            find("Nearby Help is available during approved staffed pilots.")
        tap("Continue", exact=True)
        find("Know what Guardian can do")
        if check_gate:
            next_button = find("Continue to sign in")
            assert next_button.get("enabled") == "false", next_button.attrib
        tap("I understand how Guardian works", scroll=4)
        tap("Continue to sign in")
        find("Sign in to Guardian")

    assert serial.startswith("emulator-"), "This test requires an Android emulator."
    avd = command("emu", "avd", "name").decode().splitlines()[0].strip()
    assert avd == "GuardianRecipient", "Only the dedicated synthetic GuardianRecipient AVD may be reset."
    deadline = time.monotonic() + 180
    while True:
        ready = shell("getprop", "sys.boot_completed").strip() == "1"
        if ready and all(
            shell("service", "check", service).strip().endswith(": found")
            for service in ("activity", "phone", "wifi")
        ):
            break
        if time.monotonic() >= deadline:
            raise AssertionError("The emulator booted without usable Android services.")
        time.sleep(2)
    evidence_dir.mkdir(parents=True, exist_ok=True)
    old_size = shell("wm", "size")
    old_font = shell("settings", "get", "system", "font_scale").strip()
    old_timeout = shell("settings", "get", "system", "screen_off_timeout").strip()
    old_wifi = shell("settings", "get", "global", "wifi_on").strip()
    old_data = shell("settings", "get", "global", "mobile_data").strip()
    sdk = shell("getprop", "ro.build.version.sdk").strip()
    print(f"Android API {sdk} on the dedicated {avd} emulator.", flush=True)
    try:
        shell("settings", "put", "system", "screen_off_timeout", "600000")
        shell("input", "keyevent", "KEYCODE_WAKEUP")
        shell("wm", "dismiss-keyguard")
        shell("svc", "wifi", "disable")
        shell("svc", "data", "disable")
        command("uninstall", PACKAGE, check=False)
        assert b"Success" in command("install", apk)
        boot_app()
        find("Step 1 of 3")
        capture("01-clean-onboarding.png")
        complete_onboarding(check_gate=True)
        print("PASS offline clean install, onboarding progression, consent gate and login.", flush=True)

        tap("Open emergency tools", scroll=2)
        tap("Call emergency services", exact=True)
        find("Local emergency number")
        tap("Cancel", exact=True)
        find("Call 112 (India)")
        tap("Call 112 (India)")
        find("112", exact=True)
        assert ".dialer" in dialer()
        capture("02-native-112-dialer.png")
        shell("am", "start", "-W", "-n", ACTIVITY)
        tap("Call emergency services", exact=True)
        width, height = display_size()
        shell("input", "swipe", width // 2, height * 7 // 10,
              width // 2, height // 2, 400)
        phone_fields = [node for node in labels() if node.get("class") == "android.widget.EditText"]
        assert len(phone_fields) == 1, state()
        field = phone_fields[0]
        label = "Other local number"
        label_counts = [field.get("content-desc", "").count(label)]
        if expect_label:
            probe = shell("am", "instrument", "-w", "qa.guardian.accessibility/.Inspect")
            editor_records = re.findall(r"^hint=(.*?); description=([^\r\n]*)", probe, re.M | re.S)
            assert editor_records, "Install the Guardian Android accessibility probe before using --expect-label."
            label_counts = [(hint + description).count(label) for hint, description in editor_records]
        has_label = max(label_counts) == 1
        if has_label:
            print("PASS Android accessibility exposed the custom-number editor label once per node.", flush=True)
        else:
            print(f"FINDING Android accessibility custom-number editor label counts were {label_counts}.", flush=True)
        shell("input", "tap", *point(field))
        shell("input", "text", "15555215554")
        shell("input", "keyevent", "66")
        for _ in range(10):
            if ".dialer" in dialer():
                break
            time.sleep(0.3)
        else:
            raise AssertionError(f"Custom number did not open the system dialer: {state()}")
        assert any(re.sub(r"\D", "", value) == "15555215554" for value in state())
        shell("am", "start", "-W", "-n", ACTIVITY)
        print("PASS native dialer prefilled 112 and the custom non-emergency emulator number. No call placed.", flush=True)

        tap("Show this screen for help")
        find("Please help me.")
        tap("हिन्दी")
        find("कृपया मेरी मदद करें।")
        capture("03-offline-hindi.png")
        shell("input", "keyevent", "4")
        shell("settings", "put", "system", "font_scale", "2.0")
        shell("wm", "size", "560x1080")
        boot_app()
        find("Sign in to Guardian")
        tap("Open emergency tools", scroll=4)
        find("Call 112 (India)")
        tap("Show this screen for help", scroll=1)
        find("Please help me.")
        find("One Stop Centre directory", scroll=14)
        capture("04-offline-card-large-text.png")
        print("PASS offline bilingual help and emergency actions at 200% font scale on a narrow layout.", flush=True)

        original_override = re.search(r"Override size: (\d+x\d+)", old_size)
        shell("wm", "size", original_override.group(1) if original_override else "reset")
        if old_font == "null":
            shell("settings", "delete", "system", "font_scale")
        else:
            shell("settings", "put", "system", "font_scale", old_font)
        command("uninstall", PACKAGE)
        assert b"Success" in command("install", baseline)
        boot_app()
        if baseline_build < 6:
            tap("Skip")
            find("Login", scroll=3)
        else:
            complete_onboarding()
        shell("am", "force-stop", PACKAGE)
        assert b"Success" in command("install", "-r", apk)
        boot_app()
        find("Sign in to Guardian")
        info = shell("dumpsys", "package", PACKAGE)
        assert "versionName=3.0.0" in info and f"versionCode={build_number} " in info
        capture("05-upgraded-stitch-login.png")
        print(f"PASS signed build {baseline_build} to candidate build {build_number} upgrade retained onboarding completion.", flush=True)
        if expect_label:
            assert has_label, f"Expected a single native custom-number label, got label counts {label_counts}."
    except BaseException:
        capture("failure.png")
        raise
    finally:
        override = re.search(r"Override size: (\d+x\d+)", old_size)
        shell("wm", "size", override.group(1) if override else "reset")
        if old_timeout == "null":
            shell("settings", "delete", "system", "screen_off_timeout")
        else:
            shell("settings", "put", "system", "screen_off_timeout", old_timeout)
        if old_font == "null":
            shell("settings", "delete", "system", "font_scale")
        else:
            shell("settings", "put", "system", "font_scale", old_font)
        shell("svc", "data", "disable" if old_data == "0" else "enable")
        shell("svc", "wifi", "disable" if old_wifi == "0" else "enable")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("adb", type=Path)
    parser.add_argument("serial")
    parser.add_argument("apk", type=Path)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("--expect-label", action="store_true")
    parser.add_argument("--build-number", type=int, default=6)
    parser.add_argument("--baseline-build", type=int, default=5)
    parser.add_argument("--evidence-dir", type=Path, default=EVIDENCE)
    args = parser.parse_args()
    run(args.adb, args.serial, args.apk, args.baseline, args.expect_label,
        args.build_number, args.baseline_build, args.evidence_dir)
