#!/usr/bin/env python3
"""Verify native Apple SyncPlay discovery against two same-name stock groups."""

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
from threading import Event, Lock, Thread
from urllib.parse import urlsplit

NATIVE = Path(__file__).resolve().parents[1]
LEAVE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-syncplay-leave.py"))
JOIN, LEAVE_GROUP, LIST = "/SyncPlay/Join", "/SyncPlay/Leave", "/SyncPlay/List"
OTHER, FRIEND = "neighbor-owner", "roster-friend"
TEST = "MoonfinNativeUITests/SyncPlayDiscoveryUITests/testStockJellyfinDiscoversSameNameSyncPlayGroupsByExactRoster"
TV_TEST = "MoonfinNativeTVUITests/TVSyncPlayDiscoveryUITests/testAppleTVDiscoversSameNameSyncPlayGroupsByExactRoster"
TV_SEED = "MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVJellyfinSyncPlayGuest"


def groups(entries):
    return {entry["GroupId"]: {key: entry[key] for key in ("GroupId", "GroupName", "State", "Participants")}
            for entry in entries}


class DiscoveryRelay(LEAVE["SyncPlayRelay"]):
    def exchange(self):
        fixture = self.server
        route = urlsplit(self.path)
        if route.path.startswith("/fixture/"):
            action = route.path.rsplit("/", 1)[1]
            if (self.headers.get("X-Moonfin-Fixture-Key") != fixture.fixture_key
                    or self.command != ("GET" if action == "state" else "POST")):
                return self.reply(404)
            if action == "hold-refresh":
                fixture.friend.request(JOIN, "POST", {"GroupId": fixture.group_id})
                fresh = fixture.stock_groups()
                assert set(fresh[fixture.group_id]["Participants"]) == {LEAVE["OWNER"], FRIEND}
                assert fresh[fixture.other_id]["Participants"] == [OTHER]
                with fixture.lock:
                    fixture.hold_next_list = True
            elif action == "release-refresh":
                fixture.release.set()
            elif action == "deny-refresh":
                with fixture.lock:
                    fixture.deny_list = True
            elif action == "allow-refresh":
                with fixture.lock:
                    fixture.deny_list = False
                    fixture.watch_fresh_list = True
            elif action not in {"state", "finish"}:
                return self.reply(404)
            return self.reply(200, json.dumps(fixture.snapshot()).encode())
        return super().exchange()

    def request_rejection(self, path, query, payload):
        fixture = self.server
        if self.command == "GET" and path == LIST:
            with fixture.lock:
                if fixture.deny_list:
                    fixture.receipt["refusedLists"].append({"status": 403, "authorized": self.authorized()})
                    return 403
        if self.command == "POST" and path == JOIN:
            body = json.loads(payload or b"{}")
            with fixture.lock:
                allowed = (fixture.can_join and not fixture.receipt["membership"] and self.authorized()
                           and body == {"GroupId": fixture.group_id})
            if not allowed:
                self.record(path, body, 403)
                return 403
        return super().request_rejection(path, query, payload)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        fixture = self.server
        if self.command == "GET" and urlsplit(self.path).path == LIST and status == 200:
            with fixture.lock:
                result = {"status": status, "authorized": self.authorized(), "groups": groups(json.loads(body))}
                fixture.receipt["lists"].append(result)
                hold = fixture.hold_next_list
                if hold:
                    fixture.hold_next_list = False
                    fixture.receipt["heldList"] = result
                if fixture.watch_fresh_list and result["authorized"]:
                    fixture.watch_fresh_list = False
                    fixture.can_join = True
            if hold and not fixture.release.wait(15):
                raise RuntimeError("The signed test did not release the genuine stock List response.")
        return super().reply(status, body, content_type, headers)

    def record(self, path, payload, status):
        with self.server.lock:
            if path in {JOIN, LEAVE_GROUP}:
                self.server.receipt["membership"].append({
                    "path": path, "status": status, "authorized": self.authorized(), "group": payload.get("GroupId"),
                })

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        with self.server.lock:
            if path.endswith("/PlaybackInfo") or path.startswith(("/Sessions/Playing", "/Videos/", "/Audio/")):
                self.server.receipt["playback"].append(path)
            if self.command in {"POST", "DELETE", "PUT", "PATCH"} and path not in {
                JOIN, LEAVE_GROUP, "/Users/AuthenticateByName", "/Sessions/Capabilities",
                "/Sessions/Capabilities/Full", "/SyncPlay/Ping",
            }:
                self.server.receipt["otherWrites"].append(path)

    do_GET = do_POST = do_HEAD = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    args = parser.parse_args()
    apple_tv = args.platform == "tvos"
    scheme = "MoonfinNativeTV" if apple_tv else "MoonfinNative"
    tests = [TV_SEED, TV_TEST] if apple_tv else [TEST]

    with ExitStack() as cleanup:
        admin, address, _, guest, guest_id, password, selected, _ = LEAVE["stock"](cleanup)
        neighbor, _, _ = LEAVE["viewer"](admin, address, OTHER, "CreateAndJoinGroups")
        friend, _, _ = LEAVE["viewer"](admin, address, FRIEND, "JoinGroups")
        neighbor.request("/SyncPlay/New", "POST", {"GroupName": LEAVE["GROUP"]})

        def stock_groups():
            return groups(guest.request(LIST))

        before = stock_groups()
        assert len(before) == 2
        other = next(identity for identity in before if identity != selected)
        assert all(row["GroupName"] == LEAVE["GROUP"] and row["State"] == "Idle" for row in before.values())
        assert before[selected]["Participants"] == [LEAVE["OWNER"]]
        assert before[other]["Participants"] == [OTHER]

        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), DiscoveryRelay))
        relay.upstream = urlsplit(address)
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.viewer_id = guest_id
        relay.group_id = selected
        relay.other_id = other
        relay.friend = friend
        relay.stock_groups = stock_groups
        relay.tokens = set()
        relay.lock = Lock()
        relay.release = Event()
        relay.hold_next_list = False
        relay.deny_list = False
        relay.watch_fresh_list = False
        relay.can_join = False
        relay.refuse_leave = False
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], selected=selected, other=other,
                             name=LEAVE["GROUP"], guest=LEAVE["GUEST"], owner=LEAVE["OWNER"], neighbor=OTHER,
                             friend=FRIEND, lists=[], refusedLists=[], membership=[], playback=[], otherWrites=[])

        def snapshot():
            current = stock_groups()
            with relay.lock:
                return dict(**relay.receipt, stock=current)

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        cleanup.callback(relay.release.set)
        url = f"http://127.0.0.1:{relay.server_port}"
        environment = dict(os.environ, TEST_RUNNER_MOONFIN_SYNCPLAY_DISCOVERY_URL=url,
                           TEST_RUNNER_MOONFIN_SYNCPLAY_DISCOVERY_PASSWORD=password,
                           TEST_RUNNER_MOONFIN_SYNCPLAY_DISCOVERY_KEY=relay.fixture_key)
        if apple_tv:
            guest_token = re.search(r'\bToken="([^"]+)"', guest.authorization)[1]
            relay.tokens.add(guest_token)
            environment.update(TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_URL=url,
                               TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_USER=guest_id,
                               TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_TOKEN=guest_token,
                               TEST_RUNNER_MOONFIN_SYNCPLAY_DISCOVERY_USER=guest_id)
        try:
            status = subprocess.run(["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", scheme, "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *["-only-testing:" + test for test in tests],
            ], env=environment).returncode
        finally:
            args.receipt.write_text(json.dumps(snapshot(), indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                         "--path", str(args.result_bundle.resolve())]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
            assert not relay.receipt["playback"] and not relay.receipt["otherWrites"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
