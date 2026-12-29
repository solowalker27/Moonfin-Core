#!/usr/bin/env python3
"""Verify the bare Siri Remote Play/Pause on one authoritative stock Jellyfin music occurrence."""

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
ALBUM = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-syncplay-join-album.py"))
LEAVE = ALBUM["LEAVE"]
QUEUE = ALBUM["QUEUE"]
SEED = "MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVJellyfinSyncPlayGuest"
TEST = "MoonfinNativeTVUITests/TVSyncPlayMusicTransportUITests/testAppleTVBarePlayPauseUsesTheExactMusicGroupTransport"
GUEST = "sync-guest"
JOIN, PLAY, PAUSE = "/SyncPlay/Join", "/SyncPlay/Unpause", "/SyncPlay/Pause"
HANDSHAKE = {JOIN, "/SyncPlay/Ready", "/SyncPlay/Buffering", "/SyncPlay/Ping"}
REPORTS = {"/Sessions/Capabilities", "/Sessions/Capabilities/Full", "/Sessions/Playing",
           "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"}


class MusicTransportRelay(QUEUE["QueueRelay"]):
    def exchange(self):
        fixture = self.server
        path = urlsplit(self.path).path
        if not path.startswith("/fixture/"):
            return super().exchange()
        action = path.rsplit("/", 1)[1]
        if (self.headers.get("X-Moonfin-Fixture-Key") != fixture.fixture_key
                or action not in {"state", "deny-play", "hold-play", "release", "pause", "finish"}
                or self.command != ("GET" if action == "state" else "POST")):
            return self.reply(404)
        with fixture.lock:
            if action in {"deny-play", "hold-play", "pause"}:
                fixture.phase = action
                fixture.issued = False
                if action == "hold-play":
                    fixture.hold_match = {"kind": "Unpause"}
            elif action == "release":
                fixture.release_queue.set()
        snapshot = fixture.snapshot()
        if action == "finish":
            with fixture.lock:
                fixture.receipt["stockAtFinish"] = snapshot["stock"]
        return self.reply(200, json.dumps(snapshot).encode())

    def frame_event(self, payload):
        envelope = json.loads(payload)
        if envelope.get("MessageType") == "SyncPlayCommand":
            message = envelope["Data"]
            return dict(group=message.get("GroupId"), kind=message.get("Command"),
                        occurrence=message.get("PlaylistItemId"), position=message.get("PositionTicks"))
        return None

    def request_rejection(self, path, query, payload):
        fixture = self.server
        if self.command == "POST" and path == JOIN:
            body = json.loads(payload or b"{}")
            if not self.authorized() or body != {"GroupId": fixture.group_id}:
                self.record(path, body, 403)
                return 403
        if self.command == "POST" and path in {PLAY, PAUSE}:
            with fixture.lock:
                expected = PAUSE if fixture.phase == "pause" else PLAY
                allowed = (self.authorized() and not payload and not fixture.issued and path == expected
                           and fixture.phase in {"deny-play", "hold-play", "pause"})
                if allowed:
                    fixture.issued = True
                else:
                    fixture.receipt["otherWrites"].append(path)
            if not allowed or fixture.phase == "deny-play":
                self.record(path, {}, 403)
                return 403
            return None
        if self.command in {"POST", "PUT", "DELETE", "PATCH"} and not (
            path in HANDSHAKE | REPORTS or path.endswith("/PlaybackInfo")
        ):
            with fixture.lock:
                fixture.receipt["otherWrites"].append(path)
            return 403
        return super().request_rejection(path, query, payload)

    def observe_response(self, path, query, payload, status):
        LEAVE["SyncPlayRelay"].observe_response(self, path, query, payload, status)

    def record(self, path, payload, status):
        fixture = self.server
        with fixture.lock:
            fixture.receipt["events"].append(dict(
                path=path, status=status, authorized=self.authorized(), phase=fixture.phase, item=payload.get("ItemId"),
                session=payload.get("PlaySessionId"), ticks=payload.get("PositionTicks"), paused=payload.get("IsPaused"),
                occurrence=payload.get("PlaylistItemId")))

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
        admin, address, guest, guest_id, _, owner, group, other, _, _, tracks, observer, original = fixture
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), MusicTransportRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = guest_id
        relay.fixture_key = secrets.token_urlsafe(24)
        token = re.search(r'\bToken="([^"]+)"', guest.authorization)[1]
        relay.tokens = {token}
        relay.lock = Lock()
        relay.group_id = group
        relay.refuse_leave = True
        relay.hold_match = {}
        relay.release_queue = Event()
        relay.feature = "music-transport"
        relay.phase = "setup"
        relay.issued = False
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], target=group, other=other,
                             guest=GUEST, host=ALBUM["HOST"], original=original, title=tracks[2]["Name"],
                             events=[], otherWrites=[])

        def snapshot():
            stock = ALBUM["group_rows"](owner)
            queue = observer.latest()
            with relay.lock:
                snapshot = dict(**relay.receipt, stock=stock, ownerQueue=queue)
            if "heldQueue" in snapshot:
                snapshot["heldCommand"] = snapshot.pop("heldQueue")
            return snapshot

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        cleanup.callback(relay.release_queue.set)
        url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_URL=url,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_USER=guest_id,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_TOKEN=token,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_MUSIC_TRANSPORT_URL=url,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_MUSIC_TRANSPORT_USER=guest_id,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_MUSIC_TRANSPORT_KEY=relay.fixture_key)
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
            assert not relay.receipt["otherWrites"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
