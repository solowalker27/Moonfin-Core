#!/usr/bin/env python3
"""Verify read-only Siri Group Queue access on an exact stock Jellyfin music occurrence."""

import argparse
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import subprocess
from threading import Lock, Thread
from urllib.parse import urlsplit

NATIVE = Path(__file__).resolve().parents[1]
ALBUM = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-syncplay-join-album.py"))
LEAVE = ALBUM["LEAVE"]
SEED = "MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVJellyfinSyncPlayGuest"
TEST = "MoonfinNativeTVUITests/TVSyncPlayAlbumQueueUITests/testAppleTVReadsTheExactSynchronizedAlbumQueue"
GUEST = "sync-guest"
JOIN = "/SyncPlay/Join"
HANDSHAKE = {JOIN, "/SyncPlay/Ready", "/SyncPlay/Buffering", "/SyncPlay/Ping"}
ALLOWED_REPORTS = {"/Sessions/Capabilities", "/Sessions/Capabilities/Full", "/Sessions/Playing",
                   "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"}


class ReadOnlyAlbumQueueRelay(LEAVE["SyncPlayRelay"]):
    def exchange(self):
        fixture = self.server
        path = urlsplit(self.path).path
        if not path.startswith("/fixture/"):
            return super().exchange()
        action = path.rsplit("/", 1)[1]
        if (self.headers.get("X-Moonfin-Fixture-Key") != fixture.fixture_key
                or action not in {"state", "play", "pause", "finish"}
                or self.command != ("GET" if action == "state" else "POST")):
            return self.reply(404)
        if action in {"play", "pause"}:
            fixture.companion_transport(action)
        snapshot = fixture.snapshot()
        if action == "finish":
            with fixture.lock:
                fixture.receipt["stockAtFinish"] = snapshot["stock"]
        return self.reply(200, json.dumps(snapshot).encode())

    def request_rejection(self, path, query, payload):
        fixture = self.server
        if self.command == "POST" and path == JOIN:
            body = json.loads(payload or b"{}")
            if not self.authorized() or body != {"GroupId": fixture.group_id}:
                self.record(path, body, 403)
                return 403
        if self.command in {"POST", "PUT", "DELETE", "PATCH"} and not (
            path in HANDSHAKE | ALLOWED_REPORTS or path.endswith("/PlaybackInfo")
        ):
            with fixture.lock:
                fixture.receipt["unexpectedWrites"].append(path)
            return 403
        return super().request_rejection(path, query, payload)

    do_GET = do_POST = do_HEAD = do_PUT = do_DELETE = do_PATCH = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()

    with ExitStack() as cleanup:
        fixture = ALBUM["stock"](cleanup, guest_name=GUEST, include_upcoming=True)
        admin, address, guest, guest_id, _, host, group, other, _, _, tracks, observer, original = fixture
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), ReadOnlyAlbumQueueRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = guest_id
        relay.fixture_key = secrets.token_urlsafe(24)
        token = re.search(r'\bToken="([^"]+)"', guest.authorization)[1]
        relay.tokens = {token}
        relay.lock = Lock()
        relay.group_id = group
        relay.refuse_leave = True
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], target=group, other=other,
                             name=ALBUM["TARGET"], guest=GUEST, host=ALBUM["HOST"], original=original,
                             title=tracks[2]["Name"], upcomingTitle=tracks[1]["Name"],
                             events=[], companion=[], unexpectedWrites=[])

        def snapshot():
            stock = ALBUM["group_rows"](host)
            queue = observer.latest()
            with relay.lock:
                return dict(**relay.receipt, stock=stock, ownerQueue=queue)

        def companion_transport(action):
            expected_before, endpoint, expected_after = (
                ("Paused", "/SyncPlay/Unpause", "Playing") if action == "play" else
                ("Playing", "/SyncPlay/Pause", "Paused")
            )
            current = ALBUM["group_rows"](host)[group]
            assert set(current["participants"]) == {ALBUM["HOST"], GUEST}
            assert current["state"] == expected_before
            assert ALBUM["post"](host, endpoint) == 204
            ALBUM["QUEUE"]["wait_for"](lambda: ALBUM["group_rows"](host)[group]["state"] == expected_after,
                                      "Stock owner transport did not reach the expected state.")
            with relay.lock:
                relay.receipt["companion"].append(action)

        relay.snapshot = snapshot
        relay.companion_transport = companion_transport
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_URL=url,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_USER=guest_id,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_TOKEN=token,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_ALBUM_QUEUE_URL=url,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_ALBUM_QUEUE_USER=guest_id,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_ALBUM_QUEUE_KEY=relay.fixture_key)
        try:
            status = subprocess.run(["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + SEED, "-only-testing:" + TEST,
            ], env=env).returncode
        finally:
            args.receipt.write_text(json.dumps(snapshot(), indent=2) + "\n")
        if status == 0:
            result = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                         "--path", str(args.result_bundle.resolve())]))
            assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (2, 0, 0)
            assert not relay.receipt["unexpectedWrites"] and relay.receipt["companion"] == ["play", "pause"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
