#!/usr/bin/env python3
"""Check the exact SyncPlay member's Ignore Wait against disposable stock Jellyfin."""

import argparse
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
import json
import os
import re
from pathlib import Path
import runpy
import secrets
import subprocess
import time
from threading import Event, Lock, Thread
from urllib.parse import urlsplit

NATIVE = Path(__file__).resolve().parents[1]
LEAVE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-syncplay-leave.py"))
SyncPlayRelay = LEAVE["SyncPlayRelay"]
GROUP, OWNER, GUEST, TITLE = (LEAVE[key] for key in ("GROUP", "OWNER", "GUEST", "TITLE"))
IPHONE_TEST = "MoonfinNativeUITests/PlaybackChromeUITests/testStockJellyfinConfirmsIgnoreWaitForOnlyTheCurrentSyncPlayMember"
TV_TEST = "MoonfinNativeTVUITests/TVSyncPlayPlaybackUITests/testAppleTVConfirmsIgnoreWaitForOnlyTheCurrentSyncPlayMember"
TV_SEED = "MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVJellyfinSyncPlayGuest"
POLICY = "/SyncPlay/SetIgnoreWait"
CONTROL = {"/fixture/prepare-paused", "/fixture/hold-enable", "/fixture/release-enable", "/fixture/deny-disable",
           "/fixture/allow-disable", "/fixture/finish"}


class IgnoreWaitRelay(SyncPlayRelay):
    def exchange(self):
        path = urlsplit(self.path).path
        fixture = self.server
        if path in CONTROL:
            if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != fixture.fixture_key:
                return self.reply(404)
            action = path.rsplit("/", 1)[1]
            if action == "prepare-paused":
                fixture.prepare_paused()
            actual = LEAVE["group"](fixture.owner, fixture.group_id)
            with fixture.lock:
                fixture.mode = action
                fixture.receipt["memberChecks"][action] = actual
                response = json.dumps(dict(**fixture.receipt, stock=actual)).encode()
            if action == "release-enable":
                fixture.release_enable.set()
            return self.reply(200, response)
        if path.startswith("/fixture/") and path not in ("/fixture/state", "/fixture/start"):
            return self.reply(404)
        return super().exchange()

    def request_rejection(self, path, query, payload):
        if self.command == "POST" and path == POLICY:
            body = json.loads(payload or b"{}")
            value = body.get("IgnoreWait")
            if not self.authorized() or type(value) is not bool or body != {"IgnoreWait": value}:
                self.record(path, body, 403)
                return 403
            with self.server.lock:
                mode = self.server.mode
                self.defer_enable = mode == "hold-enable" and value
            if mode == "deny-disable" and not value:
                self.record(path, body, 403)
                return 403
        return super().request_rejection(path, query, payload)

    def observe_response(self, path, query, payload, status):
        super().observe_response(path, query, payload, status)
        if self.command not in {"POST", "DELETE", "PUT", "PATCH"}:
            return
        allowed = {"/Users/AuthenticateByName", "/Sessions/Capabilities", "/Sessions/Capabilities/Full",
                   "/SyncPlay/Join", "/SyncPlay/Ping", "/SyncPlay/Ready", "/SyncPlay/Buffering", POLICY,
                   "/Sessions/Playing", "/Sessions/Playing/Progress"}
        if path not in allowed and not path.endswith("/PlaybackInfo"):
            with self.server.lock:
                self.server.receipt["otherWrites"].append(path)

    def record(self, path, payload, status):
        with self.server.lock:
            self.server.receipt["events"].append(dict(path=path, status=status, authorized=self.authorized(),
                item=payload.get("ItemId"), session=payload.get("PlaySessionId"), ticks=payload.get("PositionTicks"),
                paused=payload.get("IsPaused"), occurrence=payload.get("PlaylistItemId"), ignoreWait=payload.get("IgnoreWait")))

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        if getattr(self, "defer_enable", False) and 200 <= status < 300:
            self.server.release_enable.wait(timeout=12)
        return super().reply(status, body, content_type, headers)

    do_GET = do_POST = do_HEAD = do_DELETE = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()

    with ExitStack() as cleanup:
        admin, address, owner, guest, guest_id, password, group_id, item = LEAVE["stock"](cleanup)
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), IgnoreWaitRelay))
        relay.upstream = urlsplit(address)
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.viewer_id = guest_id
        relay.owner = owner
        relay.group_id = group_id
        relay.tokens = set()
        relay.lock = Lock()
        relay.mode = "allow"
        relay.refuse_leave = True
        relay.release_enable = Event()
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], id=group_id, name=GROUP,
                             item=item, title=TITLE, owner=OWNER, guest=GUEST, events=[], otherWrites=[], memberChecks={},
                             ownerSetup=[])

        def start_group():
            assert set(LEAVE["group"](owner, group_id)["Participants"]) == {OWNER, GUEST}
            owner.request("/SyncPlay/SetNewQueue", "POST",
                          {"PlayingQueue": [item], "PlayingItemPosition": 0, "StartPositionTicks": LEAVE["POSITION"]})
            relay.receipt["ownerSetup"].append("SetNewQueue")

        def prepare_paused():
            owner.request("/SyncPlay/Unpause", "POST")
            relay.receipt["ownerSetup"].append("Unpause")
            for _ in range(30):
                if LEAVE["group"](owner, group_id)["State"] == "Playing":
                    break
                time.sleep(0.1)
            else:
                raise RuntimeError("Stock did not enter Playing during controlled owner setup.")
            owner.request("/SyncPlay/Pause", "POST")
            relay.receipt["ownerSetup"].append("Pause")

        relay.start_group = start_group
        relay.prepare_paused = prepare_paused
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        cleanup.callback(relay.release_enable.set)
        url = f"http://127.0.0.1:{relay.server_port}"
        environment = dict(os.environ, TEST_RUNNER_MOONFIN_SYNCPLAY_IGNORE_WAIT_URL=url,
                           TEST_RUNNER_MOONFIN_SYNCPLAY_IGNORE_WAIT_PASSWORD=password,
                           TEST_RUNNER_MOONFIN_SYNCPLAY_IGNORE_WAIT_KEY=relay.fixture_key)
        if args.platform == "tvos":
            scheme = "MoonfinNativeTV"
            tests = (TV_SEED, TV_TEST)
            guest_token = re.search(r'\bToken="([^"]+)"', guest.authorization)[1]
            relay.tokens.add(guest_token)
            environment.update(TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_URL=url,
                               TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_USER=guest_id,
                               TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_TOKEN=guest_token,
                               TEST_RUNNER_MOONFIN_SYNCPLAY_IGNORE_WAIT_USER=guest_id)
        else:
            scheme = "MoonfinNative"
            tests = (IPHONE_TEST,)
        try:
            status = subprocess.run(["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", scheme, "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *("-only-testing:" + test for test in tests),
            ], env=environment).returncode
        finally:
            current = LEAVE["group"](owner, group_id)
            args.receipt.write_text(json.dumps(dict(**relay.receipt, stock=current), indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                         "--path", str(args.result_bundle.resolve())]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
            assert not relay.receipt["otherWrites"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
