"""Verify native iPhone Artist Details playback against stock Jellyfin track credits."""

import argparse
from contextlib import ExitStack
import os
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
import secrets
import subprocess
import tempfile
from threading import Lock, Thread
from urllib.parse import parse_qsl, urlencode, urlsplit

SOURCE = Path(__file__).resolve().parents[1]
STOCK = runpy.run_path(str(SOURCE / "Integration/run-live-jellyfin-iphone-syncplay-leave.py"))
DOCKER = STOCK["docker"]
WAIT_FOR = runpy.run_path(str(SOURCE / "Integration/run-live-jellyfin-iphone-syncplay-queue.py"))["wait_for"]
ARTIST = "Exact Artist Finch"
NEIGHBOR = "Neighbor Artist Lark"
ORDER = ["First Tone", "Second Tone", "Third Disc Tone", "Guest Credit Tone"]
TRACKS = [
    ("music", "01 First Sounds", ARTIST, ARTIST, "First Tone", 1, 1, 431),
    ("music", "01 First Sounds", ARTIST, ARTIST, "Second Tone", 1, 2, 521),
    ("music", "01 First Sounds", ARTIST, ARTIST, "Third Disc Tone", 2, 1, 619),
    ("music", "01 First Sounds", ARTIST, NEIGHBOR, "Album Credit Only Tone", 2, 2, 659),
    ("music", "02 Guest Sounds", NEIGHBOR, ARTIST, "Guest Credit Tone", 1, 1, 719),
    ("music", "02 Guest Sounds", NEIGHBOR, NEIGHBOR, "Neighbor Tone", 1, 2, 809),
    ("hidden", "03 Private Sounds", ARTIST, ARTIST, "Hidden Tone", 1, 1, 919),
]
LIBRARY = "Exact Artist Music"
VIEWER = "artist-music-viewer"
ALBUM = runpy.run_path(str(SOURCE / "Integration/run-live-jellyfin-iphone-album-accessory.py"))
TEST = "MoonfinNativeUITests/JellyfinAlbumAccessoryUITests/testStockArtistPlayAllRetainsExactCreditedTracks"
SHUFFLE = "MoonfinNativeUITests/JellyfinAlbumAccessoryUITests/testStockArtistShuffleRetainsEveryCreditedTrack"

def fixture(cleanup, *, prepare_music=None):
    root = Path(cleanup.enter_context(tempfile.TemporaryDirectory(prefix="moonfin-stock-artist-tracks-")))
    (root / "config").mkdir()
    (root / "cache").mkdir()
    for library, album, album_artist, artist, title, disc, track, frequency in TRACKS:
        folder = root / "media" / library / album_artist / album
        folder.mkdir(parents=True, exist_ok=True)
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
                        f"sine=frequency={frequency}:duration=90", "-metadata", f"title={title}",
                        "-metadata", f"artist={artist}", "-metadata", f"album_artist={album_artist}",
                        "-metadata", f"album={album}", "-metadata", f"track={track}", "-metadata", f"disc={disc}",
                        "-c:a", "aac", "-b:a", "96k", "-movflags", "+faststart",
                        str(folder / f"{disc}-{track} - {title}.m4a")], check=True)
    folder = root / "media" / "movies" / "Separate Picture (2025)"
    folder.mkdir(parents=True)
    (folder / (folder.name + ".nfo")).write_text("<movie><title>Separate Picture</title><year>2025</year></movie>\n")
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
                    "color=c=navy:s=320x180:r=24", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo",
                    "-t", "2", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac",
                    "-movflags", "+faststart", str(folder / (folder.name + ".mp4"))], check=True)
    container = DOCKER("run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
                       "--mount", f"type=bind,source={root / 'config'},target=/config",
                       "--mount", f"type=bind,source={root / 'cache'},target=/cache",
                       "--mount", f"type=bind,source={root / 'media'},target=/media,readonly", "ghcr.io/jellyfin/jellyfin:12.4")
    cleanup.callback(DOCKER, "stop", container)
    if registry := os.environ.get("MOONFIN_TEST_STOCK_CONTAINER_IDS"):
        with Path(registry).open("a") as receipt:
            receipt.write(container + "\n")
    address = "http://" + DOCKER("port", container, "8096/tcp")
    admin = STOCK["LIVE"]["Jellyfin"](address)
    STOCK["DVR"]["initialize_server"](admin, secrets.token_urlsafe(18))
    info = admin.request("/System/Info")
    for name, kind, location in [(LIBRARY, "music", "music"), ("Hidden Artist Music", "music", "hidden"),
                                 ("Separate Pictures", "movies", "movies")]:
        admin.add_library(name, kind, f"/media/{location}")
    views = {row["Name"]: row["ItemId"] for row in admin.request("/Library/VirtualFolders")}
    viewer, user, password = STOCK["viewer"](admin, address, VIEWER, "JoinGroups")
    policy = admin.request("/Users/" + user)["Policy"]
    policy.update(EnableAllFolders=False, EnabledFolders=[views[LIBRARY], views["Separate Pictures"]])
    admin.request("/Users/" + user + "/Policy", "POST", policy)
    admin.request("/Library/Refresh", "POST")

    def visible():
        result = viewer.request(f"/Users/{user}/Items?" + urlencode(dict(Recursive="true", IncludeItemTypes="MusicArtist,Audio,Movie")))
        items = {r["Name"]: r for r in result["Items"]}
        if {ARTIST, NEIGHBOR, *ORDER, "Separate Picture", "Neighbor Tone", "Album Credit Only Tone"} <= items.keys():
            return items

    items = WAIT_FOR(visible, "Stock did not index the ordinary viewer's artist, tracks and separate movie.", timeout=60)
    if prepare_music is not None:
        prepare_music(root / "media" / "music")
        admin.request("/Library/Refresh", "POST")
    return address, admin, viewer, user, password, views, items, info["Version"]

def page(client, user, artist, index, limit):
    fields = "MediaSources,MediaStreams,Path"
    query = urlencode(dict(Recursive="true", IncludeItemTypes="Audio", ArtistIds=artist,
                           SortBy="Album,ParentIndexNumber,IndexNumber,SortName", SortOrder="Ascending",
                           Fields=fields, StartIndex=index, Limit=limit, EnableTotalRecordCount="true"))
    return client.request(f"/Users/{user}/Items?{query}")

class ArtistRelay(ALBUM["AlbumRelay"]):
    def records_tracks(self, path, query):
        return (self.command == "GET" and path == f"/Users/{self.server.viewer_id}/Items"
                and "artistids" in query and query.get("includeitemtypes") == "Audio")

    def catalog_rejection(self, path, query):
        if self.records_tracks(path, query) and query.get("limit") != "2" and not self.server.receipt["trackReads"]:
            return 403
        return super().catalog_rejection(path, query)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        query = {key.lower(): value for key, value in parse_qsl(route.query)}
        if self.records_tracks(route.path, query):
            payload = json.loads(body) if status == 200 else {}
            # The two-track read only determines whether to expose Shuffle.
            reads = "eligibilityReads" if query.get("limit") == "2" else "trackReads"
            with self.server.lock:
                self.server.receipt.setdefault(reads, []).append(dict(
                    artist=query.get("artistids"), authorized=self.authorized(), status=status, limit=query.get("limit"),
                    start=query.get("startindex"), order=query.get("sortby"), recursive=query.get("recursive"),
                    total=payload.get("TotalRecordCount"), items=[row["Id"] for row in payload.get("Items", [])]))
        return super().reply(status, body, content_type, headers)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--shuffle", action="store_true", help="Run the iPhone Artist Shuffle selector.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()

    with ExitStack() as cleanup:
        address, _, viewer, viewer_id, password, _, items, version = fixture(cleanup)
        artist_id = items[ARTIST]["Id"]
        def ordered_credits():
            raw = page(viewer, viewer_id, artist_id, 0, 100)["Items"]
            credited = [row for row in raw if any(credit["Id"] == artist_id for credit in row.get("ArtistItems", []))]
            if ([row["Name"] for row in credited] == ORDER
                    and [row["Name"] for row in raw if row not in credited] == ["Album Credit Only Tone"]
                    and all(row["MediaType"] == "Audio" and row["Type"] == "Audio"
                            and row.get("MediaSources") for row in credited)):
                return credited

        credited = WAIT_FOR(ordered_credits, "Stock did not finish indexing the exact Artist credits and order.", timeout=45)
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), ArtistRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = viewer_id
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens = set()
        relay.lock = Lock()
        relay.receipt = dict(version=version, viewer=VIEWER, artist=artist_id, artistTitle=ARTIST,
                             album=credited[0]["Album"], tracks=[dict(id=row["Id"], title=row["Name"]) for row in credited],
                             albumCreditOnly=items["Album Credit Only Tone"]["Id"], signedIn=[], eligibilityReads=[], trackReads=[], events=[],
                             unexpectedWrites=[])

        def snapshot():
            with relay.lock:
                return json.loads(json.dumps(relay.receipt))

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        env = dict(os.environ, TEST_RUNNER_MOONFIN_ARTIST_PLAY_URL=f"http://127.0.0.1:{relay.server_port}",
                   TEST_RUNNER_MOONFIN_ARTIST_PLAY_PASSWORD=password, TEST_RUNNER_MOONFIN_ARTIST_PLAY_KEY=relay.fixture_key)
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(SOURCE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNative", "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + (SHUFFLE if args.shuffle else TEST),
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
