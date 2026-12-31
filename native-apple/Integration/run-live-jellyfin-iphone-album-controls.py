#!/usr/bin/env python3
"""Verify iPhone album artwork and exact stock Jellyfin accessory transport."""

import argparse
import base64
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import struct
import subprocess
from threading import Event, Lock, Thread
from urllib.parse import parse_qs, urlsplit
from urllib.request import Request, urlopen
import zlib

NATIVE = Path(__file__).resolve().parents[1]
ACCESSORY = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-album-accessory.py"))
STOP = ACCESSORY["PLAYING"] + "/Stopped"
VIEWER = "album-controls-viewer"
TEST = "MoonfinNativeUITests/JellyfinAlbumAccessoryUITests/testStockAlbumAccessoryShowsExactArtworkAndConfirmsNextAndStop"
MANUAL_TEST = "MoonfinNativeUITests/JellyfinAlbumAccessoryUITests/testStockIPhoneManuallyStepsTheExactOrdinaryAlbumOccurrences"
REPEAT_TEST = "MoonfinNativeUITests/JellyfinAlbumAccessoryUITests/testStockIPhoneRepeatsTheExactOrdinaryAlbumOccurrences"
SLEEP_TEST = "MoonfinNativeUITests/JellyfinAlbumAccessoryUITests/testStockIPhoneMusicSleepTimerHoldsOnlyTheExactFinishedTrack"


def paint_stock_cover(admin, viewer, viewer_id, album, tracks):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    scanlines = (b"\x00" + b"\x44\x6a\x87" * 32) * 32
    cover = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 32, 32, 8, 2, 0, 0, 0))
             + chunk(b"IDAT", zlib.compress(scanlines)) + chunk(b"IEND", b""))
    request = Request(admin.address + f"/Items/{album}/Images/Primary", data=base64.b64encode(cover),
                      headers={"Authorization": admin.authorization, "Content-Type": "image/png"}, method="POST")
    with urlopen(request, timeout=12) as response:
        assert response.status == 204
    album_item = viewer.request(f"/Users/{viewer_id}/Items/{album}")
    tag = album_item["ImageTags"]["Primary"]
    for track in tracks:
        current = viewer.request(f"/Users/{viewer_id}/Items/{track['Id']}")
        assert current["AlbumId"] == album and current["AlbumPrimaryImageTag"] == tag
    return tag


class ControlsRelay(ACCESSORY["AlbumRelay"]):
    def exchange(self):
        path = urlsplit(self.path).path
        if path.startswith("/fixture/"):
            if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            if path == "/fixture/state" and self.command == "GET":
                return self.reply(200, json.dumps(self.server.snapshot()).encode())
            phase = path.rsplit("/", 1)[-1]
            if self.command == "POST" and phase in {"deny", "hold", "allow", "release", "release-denied"}:
                with self.server.lock:
                    if phase == "hold":
                        self.server.refuse_held_stop = False
                        self.server.release_stop.clear()
                    if phase in {"release", "release-denied"}:
                        self.server.refuse_held_stop = phase == "release-denied"
                        self.server.release_stop.set()
                    self.server.phase = "allow" if phase.startswith("release") else phase
                return self.reply(200, json.dumps(self.server.snapshot()).encode())
            return self.reply(404)
        return super().exchange()

    def request_rejection(self, path, query, payload):
        if self.command == "POST" and path == STOP:
            stop = json.loads(payload)
            with self.server.lock:
                phase = self.server.phase
                self.server.receipt["stopAttempts"].append(dict(phase=phase, item=stop.get("ItemId"),
                    session=stop.get("PlaySessionId"), authorized=self.authorized()))
            if phase == "deny":
                self.record(path, stop, 403)
                return 403
            if phase == "hold":
                if not self.server.release_stop.wait(20):
                    self.record(path, stop, 503)
                    return 503
                if self.server.refuse_held_stop:
                    self.record(path, stop, 403)
                    return 403
        return super().request_rejection(path, query, payload)

    def record(self, path, payload, status):
        with self.server.lock:
            self.server.receipt["events"].append(dict(path=path, status=status, authorized=self.authorized(),
                item=payload.get("ItemId"), session=payload.get("PlaySessionId"), ticks=payload.get("PositionTicks"),
                paused=payload.get("IsPaused"), muted=payload.get("IsMuted"), volume=payload.get("VolumeLevel"),
                method=payload.get("PlayMethod"), source=payload.get("MediaSourceId")))

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        parameters = parse_qs(urlsplit(self.path).query)
        if self.command == "GET" and path.endswith("/Images/Primary") and parameters.get("maxHeight") == ["120"]:
            with self.server.lock:
                token = parameters.get("ApiKey", [None])[0]
                self.server.receipt["artwork"].append(dict(path=path, status=status,
                    tag=parameters.get("tag", [None])[0], authorized=self.authorized() or token in self.server.tokens))

    do_GET = do_POST = do_HEAD = do_PUT = do_DELETE = do_PATCH = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    build = parser.add_mutually_exclusive_group(required=True)
    build.add_argument("--derived-data", type=Path)
    build.add_argument("--xctestrun", type=Path, help="Use the already-signed focused iPhone build.")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    scenario = parser.add_mutually_exclusive_group()
    scenario.add_argument("--manual", action="store_true")
    scenario.add_argument("--repeat", action="store_true")
    scenario.add_argument("--sleep-timer", action="store_true")
    args = parser.parse_args()

    with ExitStack() as cleanup:
        selector = SLEEP_TEST if args.sleep_timer else REPEAT_TEST if args.repeat else MANUAL_TEST if args.manual else TEST
        if args.sleep_timer:
            durations = dict(first_track_duration=55, remaining_track_duration=38)
        elif args.repeat:
            durations = dict(first_track_duration=38, remaining_track_duration=16)
        else:
            durations = {}
        ownership = {} if args.sleep_timer else None
        admin, address, viewer, viewer_id, password, _, _, _, album, tracks = ACCESSORY["ALBUM"]["stock"](
            cleanup, VIEWER, resources=ownership, **durations)
        if ownership and (owned := os.environ.get("MOONFIN_TEST_STOCK_RESOURCES")):
            with Path(owned).open("a") as output:
                output.write(json.dumps(ownership) + "\n")
        cover_tag = paint_stock_cover(admin, viewer, viewer_id, album, tracks)
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), ControlsRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = viewer_id
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens = set()
        relay.lock = Lock()
        relay.phase = "allow"
        relay.release_stop = Event()
        relay.refuse_held_stop = False
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], viewer=VIEWER, album=album,
                             coverTag=cover_tag, tracks=[dict(id=row["Id"], title=row["Name"]) for row in tracks],
                             signedIn=[], events=[], artwork=[], stopAttempts=[], unexpectedWrites=[])

        def snapshot():
            with relay.lock:
                return json.loads(json.dumps(relay.receipt))

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        cleanup.callback(relay.release_stop.set)
        relay_url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, TEST_RUNNER_MOONFIN_ALBUM_CONTROLS_URL=relay_url,
                   TEST_RUNNER_MOONFIN_ALBUM_CONTROLS_PASSWORD=password,
                   TEST_RUNNER_MOONFIN_ALBUM_CONTROLS_KEY=relay.fixture_key,
                   TEST_RUNNER_MOONFIN_ALBUM_SLEEP_TIMER="YES" if args.sleep_timer else "NO")
        if args.xctestrun:
            invocation = ["xcodebuild", "test-without-building", "-xctestrun", str(args.xctestrun.resolve())]
        else:
            invocation = ["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                          "-scheme", "MoonfinNative", "-derivedDataPath", str(args.derived_data.resolve()),
                          "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO"]
        try:
            status = subprocess.run(invocation + [
                "-destination", "id=" + args.device, "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "-only-testing:" + selector,
            ], env=env).returncode
        finally:
            args.receipt.write_text(json.dumps(snapshot(), indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                         "--path", str(args.result_bundle.resolve())]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (1, 0, 0)
            assert relay.receipt["signedIn"] == [VIEWER] and not relay.receipt["unexpectedWrites"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
