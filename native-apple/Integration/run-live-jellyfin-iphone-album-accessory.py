#!/usr/bin/env python3
"""Verify the native iPhone mini-player against a disposable stock Jellyfin album."""

import argparse
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from threading import Lock, Thread
from urllib.parse import urlsplit

NATIVE = Path(__file__).resolve().parents[1]
ALBUM = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-syncplay-create-album.py"))
PLAYING = "/Sessions/Playing"
VIEWER = "album-accessory-viewer"
PEER = "album-accessory-peer"
TEST = "MoonfinNativeUITests/JellyfinAlbumAccessoryUITests/testStockAlbumContinuesAcrossIPhoneBrowsingAndRetiresWithItsProfile"


class AlbumRelay(ALBUM["LEAVE"]["SyncPlayRelay"]):
    def exchange(self):
        path = urlsplit(self.path).path
        if path.startswith("/fixture/"):
            if (path != "/fixture/state" or self.command != "GET"
                    or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key):
                return self.reply(404)
            return self.reply(200, json.dumps(self.server.snapshot()).encode())
        return super().exchange()

    def request_rejection(self, path, query, payload):
        if self.command in {"POST", "PUT", "DELETE", "PATCH"} and path not in {
            "/Users/AuthenticateByName", "/Sessions/Capabilities", "/Sessions/Capabilities/Full",
            PLAYING, PLAYING + "/Progress", PLAYING + "/Stopped",
        } and not path.endswith("/PlaybackInfo"):
            with self.server.lock:
                self.server.receipt["unexpectedWrites"].append(path)
            return 403
        return None

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        if urlsplit(self.path).path == "/Users/AuthenticateByName" and status == 200:
            user = json.loads(body)["User"]
            assert not user["Policy"]["IsAdministrator"]
            with self.server.lock:
                self.server.receipt["signedIn"].append(user["Name"])
        return super().reply(status, body, content_type, headers)

    do_GET = do_POST = do_HEAD = do_PUT = do_DELETE = do_PATCH = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()

    with ExitStack() as cleanup:
        admin, address, _, viewer_id, password, _, _, _, album, tracks = ALBUM["stock"](cleanup, VIEWER)
        _, _, peer_password = ALBUM["LEAVE"]["viewer"](admin, address, PEER, "JoinGroups")
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), AlbumRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = viewer_id
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens = set()
        relay.lock = Lock()
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], viewer=VIEWER, peer=PEER, album=album,
                             tracks=[dict(id=row["Id"], title=row["Name"]) for row in tracks],
                             signedIn=[], events=[], unexpectedWrites=[])

        def snapshot():
            with relay.lock:
                return json.loads(json.dumps(relay.receipt))

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        relay_url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, TEST_RUNNER_MOONFIN_ALBUM_ACCESSORY_URL=relay_url,
                   TEST_RUNNER_MOONFIN_ALBUM_ACCESSORY_PASSWORD=password,
                   TEST_RUNNER_MOONFIN_ALBUM_ACCESSORY_PEER_PASSWORD=peer_password,
                   TEST_RUNNER_MOONFIN_ALBUM_ACCESSORY_KEY=relay.fixture_key)
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNative", "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()),
                "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", "-only-testing:" + TEST,
            ], env=env).returncode
        finally:
            args.receipt.write_text(json.dumps(snapshot(), indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                         "--path", str(args.result_bundle.resolve())]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (1, 0, 0)
            assert relay.receipt["signedIn"] == [VIEWER, PEER] and not relay.receipt["unexpectedWrites"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
