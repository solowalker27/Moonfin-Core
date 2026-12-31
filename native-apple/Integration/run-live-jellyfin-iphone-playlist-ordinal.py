#!/usr/bin/env python3
"""Verify selected and shuffled stock Jellyfin music playback from iPhone Playlist Details."""

import argparse
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from threading import Event, Lock, Thread
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
PLAYLIST = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-music-playlist.py"))
VIEWER = "playlist-ordinal-viewer"
TEST = "MoonfinNativeUITests/JellyfinAlbumAccessoryUITests/testStockPrivateMusicPlaylistStartsAtTheExactSelectedRepeat"
SHUFFLE = "MoonfinNativeUITests/JellyfinAlbumAccessoryUITests/testStockPrivateMusicPlaylistShuffleRetainsEveryOccurrence"
REPEAT = "MoonfinNativeUITests/JellyfinAlbumAccessoryUITests/testStockIPhoneRepeatsExactPrivateMusicPlaylistOccurrences"
REPEAT_ACCESSORY = "MoonfinNativeUITests/JellyfinAlbumAccessoryUITests/testStockPrivateMusicPlaylistAccessoryNextHonorsRepeat"


def ordered_rows(viewer, user, playlist, count):
    query = urlencode(dict(UserId=user, StartIndex=0, Limit=10, EnableTotalRecordCount="true"))
    page = viewer.request(f"/Playlists/{playlist}/Items?{query}")
    assert page["StartIndex"] == 0 and page["TotalRecordCount"] == count
    return [dict(id=row["Id"], title=row["Name"], entry=row["PlaylistItemId"]) for row in page["Items"]]


class OrdinalRelay(PLAYLIST["PlaylistRelay"]):
    def exchange(self):
        if urlsplit(self.path).path != "/fixture/append-suffix":
            return super().exchange()
        if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
            return self.reply(404)
        with self.server.fixture_lock:
            if not self.server.receipt["updated"]:
                updated = self.server.append_suffix()
                with self.server.lock:
                    self.server.receipt["updated"] = updated
        return self.reply(200, json.dumps(self.server.snapshot()).encode())

    do_GET = do_POST = do_HEAD = do_PUT = do_DELETE = do_PATCH = exchange


class RepeatRelay(PLAYLIST["CONTROLS"]["ControlsRelay"]):
    def record(self, path, payload, status):
        with self.server.lock:
            self.server.receipt["events"].append(dict(path=path, status=status, authorized=self.authorized(),
                item=payload.get("ItemId"), source=payload.get("MediaSourceId"), session=payload.get("PlaySessionId"),
                ticks=payload.get("PositionTicks"), method=payload.get("PlayMethod")))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    scenario = parser.add_mutually_exclusive_group()
    scenario.add_argument("--shuffle", action="store_true")
    scenario.add_argument("--repeat", action="store_true")
    scenario.add_argument("--repeat-accessory", action="store_true")
    args = parser.parse_args()
    verifies_repeat = args.repeat or args.repeat_accessory

    with ExitStack() as cleanup:
        durations = dict(track_durations=(43, 70, 150)) if verifies_repeat else {}
        admin, address, viewer, user, password, album, tracks, movie = PLAYLIST["stock_catalog"](cleanup, VIEWER, **durations)
        catalog = PLAYLIST["seed_playlists"](admin, viewer, user, album, tracks, movie, duplicate_tail=verifies_repeat)
        playlist = catalog["music"]["id"]
        third_track_id = tracks[2]["Id"]
        original = ordered_rows(viewer, user, playlist, 3)
        order = (1, 0, 0) if verifies_repeat else (0, 0, 1)
        assert [row["id"] for row in original] == [tracks[index]["Id"] for index in order]
        duplicate_index = 1 if verifies_repeat else 0
        assert original[duplicate_index] == original[duplicate_index + 1]
        playlist_library, = [item["Id"] for item in viewer.request(f"/Users/{user}/Views")["Items"]
                             if item.get("CollectionType") == "playlists"]

        def append_suffix():
            viewer.request(f"/Playlists/{playlist}/Items?{urlencode(dict(Ids=third_track_id))}", "POST")
            updated = ordered_rows(viewer, user, playlist, 4)
            assert updated[:3] == original and updated[3]["id"] == third_track_id
            return updated

        handler = RepeatRelay if verifies_repeat else OrdinalRelay
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), handler))
        relay.upstream = urlsplit(address)
        relay.viewer_id = user
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens = set()
        relay.lock = Lock()
        relay.fixture_lock = Lock()
        relay.append_suffix = append_suffix
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], viewer=VIEWER, playlist=playlist,
                             playlistTitle=catalog["music"]["title"], playlistLibrary=playlist_library,
                             original=original, updated=[], mixed=catalog["mixed"], signedIn=[], events=[],
                             unexpectedWrites=[], playlistReads=[], artwork=[])
        if verifies_repeat:
            relay.phase = "allow"
            relay.refuse_held_stop = False
            relay.release_stop = Event()
            relay.receipt["stopAttempts"] = []

        def snapshot():
            with relay.lock:
                return json.loads(json.dumps(relay.receipt))

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        if verifies_repeat:
            cleanup.callback(relay.release_stop.set)
        relay_url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, TEST_RUNNER_MOONFIN_PLAYLIST_ORDINAL_URL=relay_url,
                   TEST_RUNNER_MOONFIN_PLAYLIST_ORDINAL_PASSWORD=password, TEST_RUNNER_MOONFIN_PLAYLIST_ORDINAL_KEY=relay.fixture_key)
        target = REPEAT_ACCESSORY if args.repeat_accessory else REPEAT if args.repeat else SHUFFLE if args.shuffle else TEST
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNative", "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + target,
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
