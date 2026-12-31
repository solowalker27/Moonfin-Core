#!/usr/bin/env python3
"""Verify that a complete private music playlist keeps its exact iPhone playback queue."""

import argparse
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
import tempfile
from threading import Lock, Thread
from urllib.parse import parse_qs, urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
CONTROLS = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-album-controls.py"))
ACCESSORY = CONTROLS["ACCESSORY"]
STOCK = ACCESSORY["ALBUM"]
VIEWER = "music-playlist-viewer"
MUSIC = "Exact Private Music Queue"
MIXED = "Ordinary Mixed Queue"
MOVIE = "Separate Stock Picture"
TEST = "MoonfinNativeUITests/JellyfinAlbumAccessoryUITests/testStockPrivateMusicPlaylistRetainsItsExactRepeatedOccurrences"


def stock_catalog(cleanup, viewer_name=VIEWER, *, track_durations=(150, 150, 150)):
    root = Path(cleanup.enter_context(tempfile.TemporaryDirectory(prefix="moonfin-stock-music-playlist-")))
    album_folder = root / "media" / "music" / STOCK["ARTIST"] / STOCK["ALBUM"]
    album_folder.mkdir(parents=True)
    folder = root / "media" / "films" / (MOVIE + " (2025)")
    folder.mkdir(parents=True)
    (root / "config").mkdir()
    (root / "cache").mkdir()
    tracks = zip(STOCK["TRACKS"], (433, 509, 613), track_durations)
    for index, (title, frequency, duration) in enumerate(tracks, start=1):
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
                        f"sine=frequency={frequency}:duration={duration}", "-metadata", f"title={title}",
                        "-metadata", f"artist={STOCK['ARTIST']}", "-metadata", f"album_artist={STOCK['ARTIST']}",
                        "-metadata", f"album={STOCK['ALBUM']}", "-metadata", f"track={index}/3",
                        "-c:a", "aac", "-b:a", "96k", "-movflags", "+faststart",
                        str(album_folder / f"{index:02d} - {title}.m4a")], check=True)
    (folder / (folder.name + ".nfo")).write_text(f"<movie><title>{MOVIE}</title><year>2025</year></movie>\n")
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
                    "color=c=navy:s=320x180:r=24", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo",
                    "-t", "90", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac",
                    "-movflags", "+faststart", str(folder / (folder.name + ".mp4"))], check=True)
    stock = STOCK["LEAVE"]
    docker = stock["docker"]
    container = docker("run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
                       "--mount", f"type=bind,source={root / 'config'},target=/config",
                       "--mount", f"type=bind,source={root / 'cache'},target=/cache",
                       "--mount", f"type=bind,source={root / 'media'},target=/media,readonly", "ghcr.io/jellyfin/jellyfin:12.4")
    cleanup.callback(docker, "stop", container)
    fixture_ids = os.environ.get("MOONFIN_TEST_STOCK_CONTAINER_IDS")
    if fixture_ids:
        with Path(fixture_ids).open("a") as log:
            log.write(container + "\n")
    address = "http://" + docker("port", container, "8096/tcp")
    admin = stock["LIVE"]["Jellyfin"](address)
    stock["DVR"]["initialize_server"](admin, secrets.token_urlsafe(18))
    admin.add_library(STOCK["MUSIC_LIBRARY"], "music", "/media/music")
    admin.add_library("Separate Stock Films", "movies", "/media/films")
    viewer, user, password = stock["viewer"](admin, address, viewer_name, "JoinGroups")
    admin.request("/Library/Refresh", "POST")
    query = urlencode(dict(Recursive="true", IncludeItemTypes="MusicAlbum,Movie"))

    def visible_titles():
        matches = viewer.request(f"/Users/{user}/Items?{query}")["Items"]
        album = next((row for row in matches if row["Type"] == "MusicAlbum" and row["Name"] == STOCK["ALBUM"]), None)
        movie = next((row for row in matches if row["Type"] == "Movie" and row["Name"] == MOVIE), None)
        if album and movie:
            return album, movie

    wait_for = STOCK["QUEUE"]["wait_for"]
    album, movie = wait_for(visible_titles, "Stock did not index the two authorized fixture libraries.", timeout=45)
    album_id = album["Id"]
    track_query = urlencode(dict(ParentId=album_id, IncludeItemTypes="Audio", SortBy="IndexNumber"))

    def visible_tracks():
        rows = viewer.request(f"/Users/{user}/Items?{track_query}")["Items"]
        return rows if [row["Name"] for row in rows] == list(STOCK["TRACKS"]) else None

    tracks = wait_for(visible_tracks, "Stock did not index the authorized fixture tones.", timeout=30)
    return admin, address, viewer, user, password, album_id, tracks, movie


def seed_playlists(admin, viewer, user, album, tracks, movie, *, duplicate_tail=False):
    cover = CONTROLS["paint_stock_cover"](admin, viewer, user, album, tracks)

    def playlist(name, items):
        contents = [item["Id"] for item in items]
        playlist_id = viewer.request("/Playlists", "POST", {
            "Name": name, "Ids": contents[:1], "UserId": user, "IsPublic": False,
        })["Id"]
        for item in contents[1:]:
            viewer.request(f"/Playlists/{playlist_id}/Items?{urlencode(dict(Ids=item))}", "POST")
        metadata = viewer.request(f"/Playlists/{playlist_id}")
        assert metadata.get("OpenAccess", metadata.get("IsPublic")) is False
        viewer.request(f"/Playlists/{playlist_id}/Users")
        fields = "Overview,Genres,Path,MediaSources,ParentId"
        occurrences = []
        for offset in range(len(contents)):
            query = urlencode(dict(UserId=user, StartIndex=offset, Limit=1, EnableTotalRecordCount="true", Fields=fields))
            page = viewer.request(f"/Playlists/{playlist_id}/Items?{query}")
            assert page["StartIndex"] == offset and page["TotalRecordCount"] == len(contents)
            row, = page["Items"]
            occurrences.append(dict(id=row["Id"], title=row["Name"], entry=row["PlaylistItemId"],
                                    type=row["Type"], mediaType=row.get("MediaType"), location=row.get("LocationType"),
                                    album=row.get("AlbumId"), albumTag=row.get("AlbumPrimaryImageTag"),
                                    hasMediaSource=bool(row.get("MediaSources"))))
        assert [row["id"] for row in occurrences] == metadata["ItemIds"] == contents
        return dict(id=playlist_id, title=name, occurrences=occurrences)

    first, second, unused = tracks
    music = playlist(MUSIC, [second, first, first] if duplicate_tail else [first, first, second])
    # Keep ordinary Play All's first-unwatched choice independent of the earlier music test.
    mixed = playlist(MIXED, [unused, movie])
    duplicates = music["occurrences"][-2:] if duplicate_tail else music["occurrences"][:2]
    assert duplicates[0]["entry"] == duplicates[1]["entry"]
    assert all(row["type"] == row["mediaType"] == "Audio" and row["albumTag"] == cover for row in music["occurrences"])
    assert [row["type"] for row in mixed["occurrences"]] == ["Audio", "Movie"]
    return dict(music=music, mixed=mixed, coverTag=cover)


class PlaylistRelay(ACCESSORY["AlbumRelay"]):
    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        parameters = parse_qs(urlsplit(self.path).query)
        if self.command != "GET":
            return
        if path.startswith("/Playlists/"):
            with self.server.lock:
                self.server.receipt["playlistReads"].append(dict(path=path, status=status,
                    authorized=self.authorized(), exactViewer=parameters.get("UserId") == [self.server.viewer_id],
                    start=parameters.get("StartIndex", [None])[0]))
        if path.endswith("/Images/Primary") and parameters.get("maxHeight") == ["120"]:
            with self.server.lock:
                token = parameters.get("ApiKey", [None])[0]
                self.server.receipt["artwork"].append(dict(path=path, status=status,
                    tag=parameters.get("tag", [None])[0], authorized=self.authorized() or token in self.server.tokens))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", nargs="?")
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--probe", action="store_true")
    args = parser.parse_args()
    if not args.probe and not all((args.device, args.derived_data, args.result_bundle)):
        parser.error("a simulator, derived data and test result are required for the signed test")

    with ExitStack() as cleanup:
        admin, address, viewer, viewer_id, password, album, tracks, movie = stock_catalog(cleanup)
        catalog = seed_playlists(admin, viewer, viewer_id, album, tracks, movie)
        receipt = dict(version=admin.request("/System/Info/Public")["Version"], viewer=VIEWER, album=album,
                       **catalog, signedIn=[], events=[], unexpectedWrites=[], playlistReads=[], artwork=[])
        if args.probe:
            args.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
            return 0

        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), PlaylistRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = viewer_id
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens = set()
        relay.lock = Lock()
        relay.receipt = receipt

        def snapshot():
            with relay.lock:
                return json.loads(json.dumps(receipt))

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        relay_url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, TEST_RUNNER_MOONFIN_MUSIC_PLAYLIST_URL=relay_url,
                   TEST_RUNNER_MOONFIN_MUSIC_PLAYLIST_PASSWORD=password, TEST_RUNNER_MOONFIN_MUSIC_PLAYLIST_KEY=relay.fixture_key)
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNative", "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + TEST,
            ], env=env).returncode
        finally:
            args.receipt.write_text(json.dumps(snapshot(), indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                         "--path", str(args.result_bundle.resolve())]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (1, 0, 0)
            assert receipt["signedIn"] == [VIEWER] and not receipt["unexpectedWrites"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
