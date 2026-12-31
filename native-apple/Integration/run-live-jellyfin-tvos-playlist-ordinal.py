#!/usr/bin/env python3
"""Verify Siri Remote playback from selected or shuffled stock Jellyfin playlist occurrences."""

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
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
ORDINAL = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-playlist-ordinal.py"))
ALBUM = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-album-browsing.py"))
PLAYLIST = ORDINAL["PLAYLIST"]
SEED = ALBUM["SEED"]
TEST = "MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/testAppleTVRetainsTheExactSelectedPlaylistOccurrence"
SHUFFLE = "MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/testAppleTVShuffleRetainsEveryVerifiedMusicPlaylistOccurrence"
REPEAT = "MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/testAppleTVRepeatsTheExactPrivateMusicPlaylistOccurrences"


class PlaylistOrdinalRelay(ORDINAL["OrdinalRelay"]):
    def record(self, path, payload, status):
        ALBUM["BrowsingRelay"].record(self, path, payload, status)


class PlaylistRepeatRelay(PlaylistOrdinalRelay):
    def exchange(self):
        if urlsplit(self.path).path != "/fixture/release-playlist-repeat-stop":
            return super().exchange()
        if (self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key
                or self.server.receipt.get("heldPlaylistRepeatStop") is None):
            return self.reply(404)
        self.server.release_repeat_stop.set()
        return self.reply(204)

    do_GET = do_POST = do_HEAD = do_PUT = do_DELETE = do_PATCH = exchange

    def request_rejection(self, path, query, body):
        rejected = super().request_rejection(path, query, body)
        if rejected is not None:
            return rejected
        if (path == ALBUM["STOP"] and self.command == "POST" and self.authorized()
                and not self.server.release_repeat_stop.is_set()):
            report = json.loads(body or b"{}")
            if report.get("ItemId") == self.server.repeat_stop_item:
                with self.server.lock:
                    self.server.receipt["heldPlaylistRepeatStop"] = dict(
                        item=report["ItemId"], session=report["PlaySessionId"])
                if not self.server.release_repeat_stop.wait(timeout=20):
                    self.record(path, report, 504)
                    return 504
        return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    scenario = parser.add_mutually_exclusive_group()
    scenario.add_argument("--shuffle", action="store_true")
    scenario.add_argument("--repeat", action="store_true")
    args = parser.parse_args()

    with ExitStack() as cleanup:
        viewer_name = ALBUM["VIEWER"]
        durations = dict(track_durations=(43, 70, 150)) if args.repeat else {}
        admin, address, viewer, user, _, album, tracks, movie = PLAYLIST["stock_catalog"](cleanup, viewer_name, **durations)
        catalog = PLAYLIST["seed_playlists"](admin, viewer, user, album, tracks, movie, duplicate_tail=args.repeat)
        playlist = catalog["music"]["id"]
        ordered_rows = ORDINAL["ordered_rows"]
        original = ordered_rows(viewer, user, playlist, 3)
        order = (1, 0, 0) if args.repeat else (0, 0, 1)
        assert [row["id"] for row in original] == [tracks[index]["Id"] for index in order]
        duplicates = original[-2:] if args.repeat else original[:2]
        assert duplicates[0] == duplicates[1]
        playlist_library, = [item["Id"] for item in viewer.request(f"/Users/{user}/Views")["Items"]
                             if item.get("CollectionType") == "playlists"]

        def append_suffix():
            gamma = tracks[2]["Id"]
            viewer.request(f"/Playlists/{playlist}/Items?{urlencode(dict(Ids=gamma))}", "POST")
            updated = ordered_rows(viewer, user, playlist, 4)
            assert updated[:3] == original and updated[3]["id"] == gamma
            return updated

        token = re.search(r'\bToken="([^"]+)"', viewer.authorization)[1]
        handler = PlaylistRepeatRelay if args.repeat else PlaylistOrdinalRelay
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), handler))
        relay.upstream = urlsplit(address)
        relay.viewer_id = user
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens = {token}
        relay.lock = Lock()
        relay.fixture_lock = Lock()
        relay.append_suffix = append_suffix
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], viewer=viewer_name, playlist=playlist,
                             playlistTitle=catalog["music"]["title"], playlistLibrary=playlist_library, mixed=catalog["mixed"],
                             stockToneHz=ALBUM["exact_stock_tone"](viewer, duplicates[0]["id"]), original=original, updated=[],
                             signedIn=[], events=[], unexpectedWrites=[], playlistReads=[], artwork=[])
        if args.repeat:
            relay.repeat_stop_item = original[-1]["id"]
            relay.release_repeat_stop = Event()
            relay.receipt.update(heldPlaylistRepeatStop=None,
                                 fixtureStockPort=urlsplit(address).port, fixtureRelayPort=relay.server_port)

        def snapshot():
            with relay.lock:
                return json.loads(json.dumps(relay.receipt))

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        relay_url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, TEST_RUNNER_MOONFIN_TV_PLAYLIST_ORDINAL_URL=relay_url,
                   TEST_RUNNER_MOONFIN_TV_PLAYLIST_ORDINAL_USER=user, TEST_RUNNER_MOONFIN_TV_PLAYLIST_ORDINAL_KEY=relay.fixture_key,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_URL=relay_url, TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_USER=user,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_TOKEN=token)
        if args.repeat:
            env["TEST_RUNNER_MOONFIN_TV_PRIVATE_PLAYLIST_REPEAT"] = "1"
        target = REPEAT if args.repeat else SHUFFLE if args.shuffle else TEST
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + SEED, "-only-testing:" + target,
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
