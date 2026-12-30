#!/usr/bin/env python3
"""Verify Apple TV Siri and Now Playing retention for one authorized stock Music leaf."""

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
SONG = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-single-song.py"))
ARTIST = SONG["ARTIST"]
ALBUM = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-album-browsing.py"))
TEST = "MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/testAppleTVStandaloneSongDetailsRetainsOnlyTheExactMusicTrack"


class SongBrowsingRelay(SONG["SongRelay"]):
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
        address, _, viewer, user, _, _, items, version = ARTIST["fixture"](cleanup)
        title = SONG["TITLE"]
        song = items[title]["Id"]
        music, = [row["Id"] for row in viewer.request(f"/Users/{user}/Views")["Items"]
                  if row["Name"] == ARTIST["LIBRARY"] and row.get("CollectionType") == "music"]
        ancestors_path = f"/Items/{song}/Ancestors"

        def authorized_ancestors():
            ancestors = viewer.request(f"{ancestors_path}?UserId={user}")
            if [row["Id"] for row in ancestors if row.get("CollectionType") == "music"] == [music]:
                return ancestors

        ARTIST["WAIT_FOR"](authorized_ancestors, "Stock did not index the exact Song's Music ancestry.", timeout=45)
        token = re.search(r'\bToken="([^"]+)"', viewer.authorization)[1]
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), SongBrowsingRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = user
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens = {token}
        relay.lock = Lock()
        relay.leaf_path = f"/Users/{user}/Items/{song}"
        relay.ancestors_path = ancestors_path
        relay.refuse_next_leaf = False
        relay.receipt = dict(version=version, song=song, title=title, musicLibrary=music,
                             signedIn=[], leafReads=[], navigationReads=[], ancestorReads=[], events=[], unexpectedWrites=[])

        def snapshot():
            with relay.lock:
                return json.loads(json.dumps(relay.receipt))

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        relay_url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, TEST_RUNNER_MOONFIN_TV_SINGLE_SONG_URL=relay_url,
                   TEST_RUNNER_MOONFIN_TV_SINGLE_SONG_USER=user, TEST_RUNNER_MOONFIN_TV_SINGLE_SONG_KEY=relay.fixture_key,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_URL=relay_url, TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_USER=user,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_TOKEN=token)
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + ALBUM["SEED"], "-only-testing:" + TEST,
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
