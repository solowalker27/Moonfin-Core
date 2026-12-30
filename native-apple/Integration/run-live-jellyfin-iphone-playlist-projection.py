#!/usr/bin/env python3
"""Verify iPhone playlist display and playback projections against ordinary stock Jellyfin."""

import argparse
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from threading import Lock, Thread
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
PLAYLIST = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-music-playlist.py"))
VIEWER = "playlist-viewer"
TITLE = "Exact Mixed Playlist View"
UI_TEST = "MoonfinNativeUITests/JellyfinAlbumAccessoryUITests/testStockPrivatePlaylistUsesTheSameFilteredOccurrencesForPlayback"
PROJECTION_TESTS = "MoonfinNativeTests/ContainerPlaybackTests/testJellyfinPlaylistProjectionMatchesPinnedSortsAndFilters"
FIELDS = "Overview,Genres,SortName,DateCreated,UserData,MediaSources"


def arrange(viewer, user, tracks, movie):
    alpha, beta, gamma = tracks
    ids = [item["Id"] for item in (beta, movie, alpha, gamma, alpha)]
    for item, favorite, played, progress, count in (
        (alpha, True, True, 0, 5), (beta, False, True, 0, 3),
        (gamma, True, False, 0, 1), (movie, False, False, 40_000_000, 0),
    ):
        viewer.request(f"/UserItems/{item['Id']}/UserData", "POST",
                       dict(IsFavorite=favorite, Played=played, PlaybackPositionTicks=progress, PlayCount=count))
    playlist = viewer.request("/Playlists", "POST", dict(Name=TITLE, Ids=ids[:1], UserId=user, IsPublic=False))["Id"]
    for item in ids[1:]:
        viewer.request(f"/Playlists/{playlist}/Items?{urlencode(dict(Ids=item))}", "POST")
    path = f"/Playlists/{playlist}"
    metadata = viewer.request(path)
    assert metadata.get("OpenAccess", metadata.get("IsPublic")) is False and metadata["ItemIds"] == ids
    viewer.request(path + "/Users")

    def page(start, limit):
        query = urlencode(dict(UserId=user, StartIndex=start, Limit=limit, EnableTotalRecordCount="true", Fields=FIELDS))
        return viewer.request(path + "/Items?" + query)

    def read():
        first = page(0, 2)
        count = first["TotalRecordCount"]
        assert first["StartIndex"] == 0
        rows = first["Items"]
        while len(rows) < count:
            offset = len(rows)
            extra = page(offset, 2)
            assert extra["StartIndex"] == offset and extra["TotalRecordCount"] == count and extra["Items"]
            rows.extend(extra["Items"])
        assert len(rows) == count
        return rows

    original = read()
    assert [row["Id"] for row in original] == ids
    assert [row["Type"] for row in original] == ["Audio", "Movie", "Audio", "Audio", "Audio"]
    assert original[2]["PlaylistItemId"] == original[4]["PlaylistItemId"]
    assert all(row["PlaylistItemId"] and row.get("SortName") and row.get("DateCreated") and row.get("MediaSources") for row in original)
    assert [row["UserData"]["PlayCount"] for row in original] == [3, 0, 5, 1, 5]
    assert [row["UserData"]["IsFavorite"] for row in original] == [False, False, True, True, True]
    assert [row["UserData"]["Played"] for row in original] == [True, False, True, False, True]
    assert original[1]["UserData"]["PlaybackPositionTicks"] == 40_000_000
    return playlist, ids, original, read


def occurrence(row):
    data = row["UserData"]
    return dict(id=row["Id"], title=row["Name"], type=row["Type"], entry=row["PlaylistItemId"],
                favorite=data["IsFavorite"], played=data["Played"], playCount=data["PlayCount"],
                position=data["PlaybackPositionTicks"], sortName=row["SortName"], dateCreated=row["DateCreated"])


class ProjectionRelay(PLAYLIST["PlaylistRelay"]):
    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if self.command == "GET" and path == f"/Playlists/{self.server.receipt['playlist']}/Items":
            with self.server.lock:
                if self.server.receipt["updated"]:
                    self.server.receipt["postChangeReads"] += 1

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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", nargs="?")
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--probe", action="store_true")
    parser.add_argument("--ui-only", action="store_true", help="Reuse a verified model contract during a UI-only retry.")
    parser.add_argument("--stale-only", action="store_true", help="Verify the UI refusal and reset without starting media.")
    args = parser.parse_args()
    if not args.probe and not all((args.device, args.derived_data, args.result_bundle)):
        parser.error("the signed test needs a simulator, derived data and result bundle")
    with ExitStack() as cleanup:
        admin, address, viewer, user, password, _, tracks, movie = PLAYLIST["stock_catalog"](cleanup, VIEWER)
        playlist, ids, original, read = arrange(viewer, user, tracks, movie)
        directory, = [row["Id"] for row in viewer.request(f"/Users/{user}/Views")["Items"]
                      if row.get("CollectionType") == "playlists"]
        receipt = dict(version=admin.request("/System/Info/Public")["Version"], viewer=VIEWER, playlist=playlist,
                       playlistTitle=TITLE, playlistLibrary=directory, original=[occurrence(row) for row in original],
                       updated=[], postChangeReads=0, signedIn=[], events=[], unexpectedWrites=[], playlistReads=[], artwork=[])
        if args.probe:
            args.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
            return 0

        def append_suffix():
            viewer.request(f"/Playlists/{playlist}/Items?{urlencode(dict(Ids=tracks[2]['Id']))}", "POST")
            updated = read()
            assert [row["Id"] for row in updated] == ids + [tracks[2]["Id"]]
            return [occurrence(row) for row in updated]

        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), ProjectionRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = user
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens = set()
        relay.lock = Lock()
        relay.fixture_lock = Lock()
        relay.append_suffix = append_suffix
        relay.receipt = receipt

        def snapshot():
            with relay.lock:
                return json.loads(json.dumps(receipt))

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        env = dict(os.environ, TEST_RUNNER_MOONFIN_PLAYLIST_PROJECTION_URL=f"http://127.0.0.1:{relay.server_port}",
                   TEST_RUNNER_MOONFIN_PLAYLIST_PROJECTION_PASSWORD=password,
                   TEST_RUNNER_MOONFIN_PLAYLIST_PROJECTION_KEY=relay.fixture_key)
        if args.stale_only:
            env["TEST_RUNNER_MOONFIN_PLAYLIST_PROJECTION_STALE_ONLY"] = "1"
        selectors = (UI_TEST,) if args.ui_only or args.stale_only else (PROJECTION_TESTS, UI_TEST)
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNative",
                "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data.resolve()),
                "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *("-only-testing:" + test for test in selectors),
            ], env=env).returncode
        finally:
            args.receipt.write_text(json.dumps(snapshot(), indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                         "--path", str(args.result_bundle.resolve())]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(selectors), 0, 0)
            assert receipt["signedIn"] == [VIEWER] and not receipt["unexpectedWrites"]
            assert [row["Id"] for row in read()] == ids + [tracks[2]["Id"]]
            assert receipt["postChangeReads"] >= 2
            reads = [row for row in receipt["playlistReads"] if row["path"] == f"/Playlists/{playlist}/Items" and row["start"] is not None]
            assert reads and all(row["status"] == 200 and row["authorized"] and row["exactViewer"] for row in reads)
        return status


if __name__ == "__main__":
    raise SystemExit(main())
