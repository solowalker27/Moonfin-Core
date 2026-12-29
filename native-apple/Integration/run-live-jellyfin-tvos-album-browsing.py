#!/usr/bin/env python3
"""Verify exact Apple TV Jellyfin album playback while browsing and reopening Now Playing."""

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
from urllib.request import Request, urlopen

NATIVE = Path(__file__).resolve().parents[1]
ACCESSORY = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-album-accessory.py"))
SUITE = "MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/testAppleTVReturnsToTheSamePlayingAlbumFromNowPlaying"
SEED = "MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVJellyfinSyncPlayGuest"
VIEWER = "sync-guest"


class BrowsingRelay(ACCESSORY["AlbumRelay"]):
    def record(self, path, payload, status):
        with self.server.lock:
            self.server.receipt["events"].append(dict(path=path, status=status, authorized=self.authorized(),
                item=payload.get("ItemId"), session=payload.get("PlaySessionId"), ticks=payload.get("PositionTicks"),
                paused=payload.get("IsPaused"), muted=payload.get("IsMuted"), volume=payload.get("VolumeLevel")))


def exact_stock_tone(viewer, item):
    request = Request(viewer.address + f"/Audio/{item}/stream.m4a?Static=true",
                      headers={"Authorization": viewer.authorization})
    with urlopen(request, timeout=12) as response:
        assert response.status == 200
        media = response.read()
    measure = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-hls-audio.py"))["frequency"]
    tone = measure(media)
    assert abs(tone - 433) <= 2
    return tone


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()

    with ExitStack() as cleanup:
        album_fixture = ACCESSORY["ALBUM"]
        admin, address, viewer, viewer_id, _, _, _, library, album, tracks = album_fixture["stock"](cleanup, VIEWER)
        tone = exact_stock_tone(viewer, tracks[0]["Id"])
        token = re.search(r'\bToken="([^"]+)"', viewer.authorization)[1]
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), BrowsingRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = viewer_id
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens = {token}
        relay.lock = Lock()
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], viewer=VIEWER, album=album,
                             albumTitle=album_fixture["ALBUM"], library=library, stockToneHz=tone,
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
        env = dict(os.environ, TEST_RUNNER_MOONFIN_TV_ALBUM_BROWSING_URL=relay_url,
                   TEST_RUNNER_MOONFIN_TV_ALBUM_BROWSING_USER=viewer_id, TEST_RUNNER_MOONFIN_TV_ALBUM_BROWSING_KEY=relay.fixture_key,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_URL=relay_url, TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_USER=viewer_id,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_TOKEN=token)
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + SEED, "-only-testing:" + SUITE,
            ], env=env).returncode
        finally:
            args.receipt.write_text(json.dumps(snapshot(), indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                         "--path", str(args.result_bundle.resolve())]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
            assert not relay.receipt["unexpectedWrites"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
