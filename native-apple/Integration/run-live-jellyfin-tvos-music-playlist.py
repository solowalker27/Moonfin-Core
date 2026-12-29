#!/usr/bin/env python3
"""Verify Apple TV native Now Playing reentry for an exact private stock Jellyfin music playlist."""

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
PLAYLIST = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-music-playlist.py"))
ALBUM = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-album-browsing.py"))
SEED = ALBUM["SEED"]
TEST = "MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/testAppleTVReopensTheSamePrivateMusicPlaylistWithItsRepeatedOccurrence"


class PlaylistBrowsingRelay(PLAYLIST["PlaylistRelay"]):
    def record(self, path, payload, status):
        return ALBUM["BrowsingRelay"].record(self, path, payload, status)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()

    with ExitStack() as cleanup:
        viewer_name = ALBUM["VIEWER"]
        admin, address, viewer, user, _, album, tracks, movie = PLAYLIST["stock_catalog"](cleanup, viewer_name)
        catalog = PLAYLIST["seed_playlists"](admin, viewer, user, album, tracks, movie)
        playlist_library, = [item["Id"] for item in viewer.request(f"/Users/{user}/Views")["Items"]
                             if item.get("CollectionType") == "playlists"]
        tone_hz = ALBUM["exact_stock_tone"](viewer, catalog["music"]["occurrences"][0]["id"])
        token = re.search(r'\bToken="([^"]+)"', viewer.authorization)[1]
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), PlaylistBrowsingRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = user
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens = {token}
        relay.lock = Lock()
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], viewer=viewer_name, album=album,
                             playlistLibrary=playlist_library,
                             stockToneHz=tone_hz, **catalog, signedIn=[], events=[], unexpectedWrites=[], playlistReads=[], artwork=[])

        def snapshot():
            with relay.lock:
                return json.loads(json.dumps(relay.receipt))

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        relay_url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, TEST_RUNNER_MOONFIN_TV_MUSIC_PLAYLIST_URL=relay_url,
                   TEST_RUNNER_MOONFIN_TV_MUSIC_PLAYLIST_USER=user, TEST_RUNNER_MOONFIN_TV_MUSIC_PLAYLIST_KEY=relay.fixture_key,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_URL=relay_url, TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_USER=user,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_TOKEN=token)
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + SEED, "-only-testing:" + TEST,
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
