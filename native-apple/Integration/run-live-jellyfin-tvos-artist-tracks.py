#!/usr/bin/env python3
"""Verify Apple TV Artist Details and continued stock Jellyfin listening through Siri navigation."""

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
ARTIST = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-artist-tracks.py"))
ALBUM = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-album-browsing.py"))
TEST = "MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/testAppleTVArtistPlayAllRetainsExactCreditedTracks"
SHUFFLE = "MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/testAppleTVArtistShuffleRetainsEveryCreditedTrack"


class ArtistBrowsingRelay(ARTIST["ArtistRelay"]):
    def record(self, path, payload, status):
        return ALBUM["BrowsingRelay"].record(self, path, payload, status)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--shuffle", action="store_true", help="Run the Apple TV Artist Shuffle selector.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()

    with ExitStack() as cleanup:
        address, _, viewer, user, _, _, items, version = ARTIST["fixture"](cleanup)
        artist_id = items[ARTIST["ARTIST"]]["Id"]
        def ordered_credits():
            raw = ARTIST["page"](viewer, user, artist_id, 0, 100)["Items"]
            credited = [row for row in raw if any(credit["Id"] == artist_id for credit in row.get("ArtistItems", []))]
            if ([row["Name"] for row in credited] == ARTIST["ORDER"]
                    and [row["Name"] for row in raw if row not in credited] == ["Album Credit Only Tone"]
                    and all(row["MediaType"] == "Audio" and row["Type"] == "Audio"
                            and row.get("MediaSources") for row in credited)):
                return credited

        credited = ARTIST["WAIT_FOR"](ordered_credits, "Stock did not index the exact Artist credits and order.", timeout=45)
        first = credited[0]
        source = Request(viewer.address + f"/Audio/{first['Id']}/stream.m4a?Static=true",
                         headers={"Authorization": viewer.authorization})
        with urlopen(source, timeout=12) as response:
            assert response.status == 200
            measure = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-hls-audio.py"))["frequency"]
            stock_tone = measure(response.read())
        expected_tone = next(track[-1] for track in ARTIST["TRACKS"] if track[4] == first["Name"])
        assert abs(stock_tone - expected_tone) <= 5
        token = re.search(r'\bToken="([^"]+)"', viewer.authorization)[1]
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), ArtistBrowsingRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = user
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens = {token}
        relay.lock = Lock()
        relay.receipt = dict(version=version, artist=artist_id, artistTitle=ARTIST["ARTIST"], album=credited[0]["Album"],
                             tracks=[dict(id=row["Id"], title=row["Name"]) for row in credited],
                             albumCreditOnly=items["Album Credit Only Tone"]["Id"], stockToneHz=stock_tone,
                             signedIn=[], eligibilityReads=[], trackReads=[], events=[], unexpectedWrites=[])

        def snapshot():
            with relay.lock:
                return json.loads(json.dumps(relay.receipt))

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        relay_url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, TEST_RUNNER_MOONFIN_TV_ARTIST_PLAY_URL=relay_url,
                   TEST_RUNNER_MOONFIN_TV_ARTIST_PLAY_USER=user, TEST_RUNNER_MOONFIN_TV_ARTIST_PLAY_KEY=relay.fixture_key,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_URL=relay_url, TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_USER=user,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_TOKEN=token)
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + ALBUM["SEED"], "-only-testing:" + (SHUFFLE if args.shuffle else TEST),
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
