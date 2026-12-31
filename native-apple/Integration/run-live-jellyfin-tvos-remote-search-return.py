#!/usr/bin/env python3
"""Verify native tvOS remote Search return through real stock Jellyfin command delivery."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock, Thread
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
SEARCH = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-search-categories.py"))
DEVICE = SEARCH["KEYBOARD_DEVICE"]
SENDER_DEVICE = "moonfin-fixture-remote-search-return-sender"
TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
        "testStockJellyfinAppleTVRemoteSearchBackRestoresInterruptedLibraryDetails")
OVERLAY_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                "testStockJellyfinAppleTVRemoteDestinationsRetireIdleBrowsingOverlays")
COMMANDS = {
    "begin-old": ("GoToSearch", {"MoonfinInputId": "owned-remote-original"}),
    "old-movie": ("SendString", {"String": "aperture", "MoonfinInputId": "owned-remote-original", "MoonfinRevision": "1"}),
    "begin-new": ("GoToSearch", {"MoonfinInputId": "owned-remote-latest"}),
    "new-series": ("SendString", {"String": "station", "MoonfinInputId": "owned-remote-latest", "MoonfinRevision": "2"}),
    "obsolete-edit": ("SendString", {"String": "aperture", "MoonfinInputId": "owned-remote-original", "MoonfinRevision": "3"}),
    "focus-result": ("MoveDown", {}),
    "select-result": ("Select", {}),
    "back": ("Back", {}),
    "begin-home": ("GoToSearch", {"MoonfinInputId": "owned-remote-retire"}),
    "home-search": ("SendString", {"String": "station", "MoonfinInputId": "owned-remote-retire", "MoonfinRevision": "1"}),
    "go-home": ("GoHome", {}),
    "begin-from-home": ("GoToSearch", {"MoonfinInputId": "owned-remote-home"}),
    "from-home-search": ("SendString", {"String": "station", "MoonfinInputId": "owned-remote-home", "MoonfinRevision": "1"}),
}


OVERLAY_COMMANDS = {
    "go-home": ("GoHome", {}),
    "begin-account-search": ("GoToSearch", {"MoonfinInputId": "owned-account-overlay"}),
    "account-series": ("SendString", {"String": "station", "MoonfinInputId": "owned-account-overlay", "MoonfinRevision": "1"}),
    "notice-before-home": ("DisplayMessage", {"Header": "Home fixture notice", "Text": "An owned viewing companion."}),
    "notice-before-search": ("DisplayMessage", {"Header": "Search fixture notice", "Text": "An owned viewing companion."}),
    "begin-message-search": ("GoToSearch", {"MoonfinInputId": "owned-search-overlay"}),
    "message-movie": ("SendString", {"String": "aperture", "MoonfinInputId": "owned-search-overlay", "MoonfinRevision": "1"}),
    "notice-at-details": ("DisplayMessage", {"Header": "Details fixture notice", "Text": "An owned viewing companion."}),
    "back": ("Back", {}),
}


def prepare(address):
    stock, password = SEARCH["prepare"](address)
    sender = SEARCH["DVR"]["Jellyfin"](address)
    sender.authorization = ('MediaBrowser Client="Moonfin stock Search return companion", '
                            f'Device="{SENDER_DEVICE}", DeviceId="{SENDER_DEVICE}", Version="1"')
    login = sender.request("/Users/AuthenticateByName", "POST", {"Username": SEARCH["USERNAME"], "Pw": password})
    user = login["User"]
    assert user["Id"] == stock["viewer"] and not user["Policy"]["IsAdministrator"]
    sender.authorization += ', Token="' + login["AccessToken"] + '"'

    def readback():
        return {stock[kind]: sender.request(f"/Users/{user['Id']}/Items/{stock[kind]}")["UserData"]
                for kind in ("movie", "series")}

    before = readback()
    assert all(not data["Played"] and data["PlaybackPositionTicks"] == 0 for data in before.values())
    return stock, password, sender, readback, before


class LocalController(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, data):
        message = json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(message)))
        self.end_headers()
        self.wfile.write(message)

    def receiver(self):
        server = self.server
        required = {name for name, _ in server.commands.values()}
        models = server.sender.request("/Sessions?" + urlencode({"controllableByUserId": server.stock["viewer"]}))
        matches = [item for item in models if item.get("DeviceId") == DEVICE and item.get("UserId") == server.stock["viewer"]]
        if len(matches) != 1:
            return None
        device = matches[0]
        if not device.get("SupportsRemoteControl") or not required <= set(device.get("SupportedCommands", [])):
            return None
        return device

    def state(self, device):
        server = self.server
        return {"receiverReady": device is not None,
                "receiverPlaying": bool(device and device.get("NowPlayingItem")),
                "accepted": server.events[:], "unexpectedTargetAttempts": server.invalid}

    def do_GET(self):
        if self.path != "/fixture/state" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
            return self.reply(404, {})
        with self.server.lock:
            report = self.state(self.receiver())
        return self.reply(200, report)

    def do_POST(self):
        server = self.server
        if not self.path.startswith("/fixture/") or self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
            return self.reply(404, {})
        action = self.path.removeprefix("/fixture/")
        if action not in server.commands:
            return self.reply(404, {})
        with server.lock:
            receiver = self.receiver()
            if receiver is None or not receiver.get("Id") or receiver.get("NowPlayingItem"):
                server.invalid += 1
                return self.reply(409, self.state(receiver))
            name, arguments = server.commands[action]
            data = server.sender.request(f"/Sessions/{receiver['Id']}/Command", "POST",
                                         {"Name": name, "Arguments": arguments})
            assert data == b""
            server.events.append(action)
            report = self.state(receiver)
        return self.reply(200, report)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--dismiss-overlays", action="store_true", help="Verify only the idle companion Home and Search overlay workflow.")
    args = parser.parse_args()
    method = OVERLAY_TEST if args.dismiss_overlays else TEST
    with TemporaryDirectory(prefix="moonfin-stock-tv-remote-search-return-") as temporary:
        root = Path(temporary)
        for part in ("media", "config", "cache"):
            (root / part).mkdir()
        SEARCH["write_media"](root)
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-tvos-remote-search-return",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache", SEARCH["IMAGE"],
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            print(f"Remote Search return fixture container={container} stockPort={urlsplit(address).port}", flush=True)
            stock, password, sender, readback, before = prepare(address)
            with ThreadingHTTPServer(("127.0.0.1", 0), LocalController) as control:
                print(f"Remote Search return fixture controllerPort={control.server_port}", flush=True)
                control.sender, control.stock = sender, stock
                control.commands = OVERLAY_COMMANDS if args.dismiss_overlays else COMMANDS
                control.fixture_key = secrets.token_urlsafe(24)
                control.lock, control.events, control.invalid = Lock(), [], 0
                thread = Thread(target=control.serve_forever, daemon=True)
                thread.start()
                environment = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_URL": address,
                    "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_USERNAME": SEARCH["USERNAME"],
                    "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_VIEWER": stock["viewer"],
                    "TEST_RUNNER_MOONFIN_TV_REMOTE_SEARCH_RETURN_CONTROL": f"http://127.0.0.1:{control.server_port}",
                    "TEST_RUNNER_MOONFIN_TV_REMOTE_SEARCH_RETURN_KEY": control.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_REMOTE_SEARCH_RETURN_STOCK": json.dumps(stock),
                })
                if args.dismiss_overlays:
                    environment["TEST_RUNNER_MOONFIN_TV_REMOTE_SEARCH_RETURN_DISMISS_OVERLAYS"] = "1"
                unchanged = False
                try:
                    result = subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNativeTV",
                        "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data.resolve()),
                        "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                        "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                        "-only-testing:" + SEARCH["HOST_TEST"], "-only-testing:" + method,
                    ], env=environment).returncode
                    unchanged = before == readback()
                    if result == 0:
                        summary = json.loads(subprocess.check_output([
                            "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
                        ]))
                        assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
                        assert unchanged and control.invalid == 0
                finally:
                    with control.lock:
                        args.receipt.write_text(json.dumps({"stock": stock, "fixtureContainer": container,
                                                            "fixtureStockPort": urlsplit(address).port,
                                                            "fixtureControllerPort": control.server_port,
                                                            "senderDeviceID": SENDER_DEVICE, "receiverDeviceID": DEVICE,
                                                            "receiverAndSenderShareOrdinaryViewer": True,
                                                            "accepted": control.events, "invalid": control.invalid,
                                                            "stockViewingStateUnchanged": unchanged}, indent=2) + "\n")
                    control.shutdown()
                    thread.join()
        finally:
            subprocess.check_output(["docker", "stop", container])
    return result


if __name__ == "__main__":
    raise SystemExit(main())
