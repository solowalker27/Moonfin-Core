#!/usr/bin/env python3
"""Verify an iPhone or Apple TV local album joins an exact existing stock Jellyfin SyncPlay queue."""

import argparse
from contextlib import ExitStack
from datetime import datetime, timezone
from http.server import ThreadingHTTPServer
import json
import os
import re
from pathlib import Path
import runpy
import secrets
import subprocess
from threading import Event, Lock, Thread
from urllib.parse import urlsplit

NATIVE = Path(__file__).resolve().parents[1]
ALBUM = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-syncplay-create-album.py"))
LEAVE = ALBUM["LEAVE"]
QUEUE = ALBUM["QUEUE"]
group_rows = ALBUM["group_rows"]
post = ALBUM["json_post"]
HOST, TARGET, VIEWER = "album-host", "Album Host Group", "album-join-viewer"
PHONE_TEST = "MoonfinNativeUITests/SyncPlayAlbumJoinUITests/testStockJellyfinJoinsExactExistingGroupFromPlayingIPhoneAlbum"
TV_TEST = "MoonfinNativeTVUITests/TVSyncPlayAlbumJoinUITests/testAppleTVJoinsTheExactGroupFromABegunAlbum"
TV_SEED = "MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVJellyfinSyncPlayGuest"
JOIN, LEAVE_GROUP, SET_QUEUE = "/SyncPlay/Join", "/SyncPlay/Leave", "/SyncPlay/SetNewQueue"
CLOCK = 130_000_000


def stock(cleanup, guest_name=VIEWER, include_upcoming=False):
    admin, address, _, _, _, _, other, library, album, tracks = ALBUM["stock"](cleanup)
    guest, guest_id, password = LEAVE["viewer"](admin, address, guest_name, "JoinGroups")
    host, _, _ = LEAVE["viewer"](admin, address, HOST, "CreateAndJoinGroups")
    assert post(host, "/SyncPlay/New", {"GroupName": TARGET}) == 200
    target, = [identity for identity, row in group_rows(host).items() if row["name"] == TARGET]
    observer = QUEUE["OwnerObserver"](cleanup, address, host, target)
    order = [tracks[2]["Id"], tracks[0]["Id"], tracks[2]["Id"]]
    if include_upcoming:
        order.append(tracks[1]["Id"])
    assert post(host, SET_QUEUE, {"PlayingQueue": order, "PlayingItemPosition": 2, "StartPositionTicks": CLOCK}) == 204
    original = QUEUE["wait_for"](observer.latest, "The ordinary host did not receive the exact stock queue.")
    assert original["items"] == order and original["index"] == 2 and original["position"] == CLOCK
    assert len(set(original["ids"])) == len(order)
    ready = {"PlaylistItemId": original["ids"][2], "PositionTicks": CLOCK, "IsPlaying": False,
             "When": datetime.now(timezone.utc).isoformat()}
    assert post(host, "/SyncPlay/Ready", ready) == 204
    assert post(host, "/SyncPlay/Unpause") == 204
    QUEUE["wait_for"](lambda: group_rows(host)[target]["state"] == "Playing", "Stock host setup could not play.")
    assert post(host, "/SyncPlay/Pause") == 204
    QUEUE["wait_for"](lambda: group_rows(host)[target]["state"] == "Paused", "Stock host setup could not pause.")
    return admin, address, guest, guest_id, password, host, target, other, library, album, tracks, observer, original


class AlbumJoinRelay(QUEUE["QueueRelay"]):
    def exchange(self):
        fixture = self.server
        path = urlsplit(self.path).path
        if path.startswith("/fixture/"):
            action = path.rsplit("/", 1)[1]
            if (self.headers.get("X-Moonfin-Fixture-Key") != fixture.fixture_key
                    or self.command != ("GET" if action == "state" else "POST")):
                return self.reply(404)
            if action in {"deny-join", "deny-item", "hold-join"}:
                with fixture.lock:
                    assert not fixture.joined
                    fixture.phase = action
                    fixture.did_request_join = False
                    if action == "hold-join":
                        fixture.hold_match = {"ids": fixture.original["ids"], "index": fixture.original["index"]}
            elif action == "release":
                fixture.release_queue.set()
            elif action not in {"state", "finish"}:
                return self.reply(404)
            snapshot = fixture.snapshot()
            if action == "finish":
                with fixture.lock:
                    fixture.receipt["stockAtFinish"] = snapshot["stock"]
            return self.reply(200, json.dumps(snapshot).encode())
        return super().exchange()

    def request_rejection(self, path, query, payload):
        fixture = self.server
        item_paths = {"/Items/" + fixture.selected, f"/Users/{fixture.viewer_id}/Items/{fixture.selected}"}
        if self.command == "GET" and path in item_paths:
            with fixture.lock:
                if fixture.joined and fixture.phase == "deny-item":
                    fixture.receipt["itemReads"].append(
                        {"phase": fixture.phase, "item": fixture.selected, "status": 403, "authorized": self.authorized()})
                    return 403
        if self.command == "POST" and path in {JOIN, LEAVE_GROUP}:
            body = json.loads(payload or b"{}")
            with fixture.lock:
                if path == JOIN:
                    allowed = (self.authorized() and not fixture.joined and not fixture.did_request_join
                               and fixture.phase in {"deny-item", "hold-join"} and body == {"GroupId": fixture.group_id})
                    fixture.did_request_join = True
                else:
                    allowed = self.authorized() and fixture.joined and fixture.phase == "deny-item" and not body
            if not allowed:
                self.record(path, body, 403)
                return 403
        if self.command == "POST" and path.startswith("/SyncPlay/") and path not in {
            JOIN, LEAVE_GROUP, "/SyncPlay/Ready", "/SyncPlay/Buffering", "/SyncPlay/Ping",
        }:
            with fixture.lock:
                fixture.receipt["otherWrites"].append(path)
            return 403
        return super().request_rejection(path, query, payload)

    def observe_response(self, path, query, body, status):
        LEAVE["SyncPlayRelay"].observe_response(self, path, query, body, status)
        fixture = self.server
        with fixture.lock:
            if self.command == "POST" and 200 <= status < 300:
                if path == JOIN:
                    fixture.joined = True
                elif path == LEAVE_GROUP:
                    fixture.joined = False
            if self.command == "GET" and fixture.joined and path in {
                "/Items/" + fixture.selected, f"/Users/{fixture.viewer_id}/Items/{fixture.selected}",
            }:
                fixture.receipt["itemReads"].append(
                    {"phase": fixture.phase, "item": fixture.selected, "status": status, "authorized": self.authorized()})
            if self.command in {"POST", "PUT", "DELETE", "PATCH"} and not path.endswith("/PlaybackInfo") and path not in {
                JOIN, LEAVE_GROUP, "/Users/AuthenticateByName", "/Sessions/Capabilities", "/Sessions/Capabilities/Full",
                "/SyncPlay/Ready", "/SyncPlay/Buffering", "/SyncPlay/Ping",
                "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped",
            }:
                fixture.receipt["otherWrites"].append(path)

    def record(self, path, payload, status):
        fixture = self.server
        with fixture.lock:
            fixture.receipt["events"].append(dict(path=path, status=status, authorized=self.authorized(),
                phase=fixture.phase, group=payload.get("GroupId") or (fixture.group_id if path == LEAVE_GROUP else None),
                item=payload.get("ItemId"), ticks=payload.get("PositionTicks"),
                session=payload.get("PlaySessionId"), paused=payload.get("IsPaused"), occurrence=payload.get("PlaylistItemId")))

    do_GET = do_POST = do_HEAD = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()

    apple_tv = args.platform == "tvos"
    guest_name = "sync-guest" if apple_tv else VIEWER
    with ExitStack() as cleanup:
        fixture = stock(cleanup, guest_name=guest_name, include_upcoming=apple_tv)
        admin, address, guest, guest_id, password, host, target, other, library, album, tracks, observer, original = fixture
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), AlbumJoinRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = guest_id
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens = set()
        relay.lock = Lock()
        relay.release_queue = Event()
        relay.hold_match = {}
        relay.feature = "album-join"
        relay.refuse_leave = False
        relay.group_id = target
        relay.original = original
        relay.selected = original["items"][original["index"]]
        relay.phase = "idle"
        relay.joined = False
        relay.did_request_join = False
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], viewer=guest_name, host=HOST, other=other,
                             target=target, targetName=TARGET, album=album, albumTitle=ALBUM["ALBUM"],
                             library=library, artist=ALBUM["ARTIST"],
                             tracks=[{"id": track["Id"], "title": track["Name"]} for track in tracks],
                             original=original, itemReads=[], events=[], otherWrites=[])

        def snapshot():
            current = group_rows(host)
            owner_queue = observer.latest()
            with relay.lock:
                return dict(**relay.receipt, stock=current, ownerQueue=owner_queue)

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        cleanup.callback(relay.release_queue.set)
        relay_url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, TEST_RUNNER_MOONFIN_SYNCPLAY_ALBUM_JOIN_URL=relay_url,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_ALBUM_JOIN_PASSWORD=password,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_ALBUM_JOIN_KEY=relay.fixture_key)
        scheme = "MoonfinNative"
        selectors = (PHONE_TEST,)
        if apple_tv:
            scheme = "MoonfinNativeTV"
            selectors = (TV_SEED, TV_TEST)
            token = re.search(r'\bToken="([^"]+)"', guest.authorization)[1]
            relay.tokens.add(token)
            env.update(TEST_RUNNER_MOONFIN_SYNCPLAY_ALBUM_JOIN_USER=guest_id,
                       TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_URL=relay_url,
                       TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_USER=guest_id,
                       TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_TOKEN=token)
        try:
            status = subprocess.run(["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", scheme, "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *("-only-testing:" + selector for selector in selectors),
            ], env=env).returncode
        finally:
            args.receipt.write_text(json.dumps(snapshot(), indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                         "--path", str(args.result_bundle.resolve())]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(selectors), 0, 0)
            assert not relay.receipt["otherWrites"] and relay.receipt["heldQueue"]["ids"] == original["ids"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
