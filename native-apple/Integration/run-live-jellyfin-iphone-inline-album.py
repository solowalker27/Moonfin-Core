#!/usr/bin/env python3
"""Verify the collapsed native iPhone album menu after real stock library scrolling."""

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
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
ACCESSORY = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-album-accessory.py"))
VIEWER = "inline-album-viewer"
BROWSE_ARTISTS = 38
TEST = "MoonfinNativeUITests/JellyfinAlbumAccessoryUITests/testStockAlbumUsesTheInlineMenuAfterScrollingAnIPhoneLibrary"


def browse_listing(admin, viewer, viewer_id, library):
    root, = Path(tempfile.gettempdir()).glob("moonfin-stock-syncplay-album-*")
    for index in range(1, BROWSE_ARTISTS + 1):
        artist = f"Browse Artist {index:02}"
        title = f"Browse Album {index:02}"
        album = root / "media" / artist / title
        album.mkdir(parents=True)
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
                        "anullsrc=r=44100:cl=mono", "-t", "1", "-metadata", f"title={title}",
                        "-metadata", f"artist={artist}", "-metadata", f"album_artist={artist}",
                        "-metadata", f"album={title}", "-metadata", "track=1/1", "-c:a", "aac",
                        str(album / "01 - Catalog fixture.m4a")], check=True)
    admin.request("/Library/Refresh", "POST")
    query = urlencode(dict(ParentId=library, StartIndex=0, Limit=60, SortBy="SortName", SortOrder="Ascending"))

    def authorized_page():
        page = viewer.request(f"/Users/{viewer_id}/Items?{query}")["Items"]
        browse = [row for row in page if row["Type"] == "MusicArtist" and row["Name"].startswith("Browse Artist ")]
        if len(browse) == BROWSE_ARTISTS:
            return [dict(id=row["Id"], title=row["Name"]) for row in browse]

    return ACCESSORY["ALBUM"]["QUEUE"]["wait_for"](authorized_page, "Stock did not index the full scroll fixture.", timeout=45)


class InlineRelay(ACCESSORY["AlbumRelay"]):
    def exchange(self):
        path = urlsplit(self.path).path
        if path == "/fixture/seed-browse":
            if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            with self.server.seed_lock:
                if not self.server.receipt["browse"]:
                    listing = self.server.seed_browse()
                    with self.server.lock:
                        self.server.receipt["browse"] = listing
            return self.reply(200, json.dumps(self.server.snapshot()).encode())
        return super().exchange()

    do_GET = do_POST = do_HEAD = do_PUT = do_DELETE = do_PATCH = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()

    with ExitStack() as cleanup:
        stock = ACCESSORY["ALBUM"]
        admin, address, viewer, viewer_id, password, _, _, library, album, tracks = stock["stock"](cleanup, VIEWER)
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), InlineRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = viewer_id
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens = set()
        relay.lock = Lock()
        relay.seed_lock = Lock()
        relay.seed_browse = lambda: browse_listing(admin, viewer, viewer_id, library)
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], viewer=VIEWER, album=album,
                             library=library, libraryTitle=stock["MUSIC_LIBRARY"], browse=[],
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
        env = dict(os.environ, TEST_RUNNER_MOONFIN_INLINE_ALBUM_URL=relay_url,
                   TEST_RUNNER_MOONFIN_INLINE_ALBUM_PASSWORD=password, TEST_RUNNER_MOONFIN_INLINE_ALBUM_KEY=relay.fixture_key)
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
            assert relay.receipt["signedIn"] == [VIEWER] and not relay.receipt["unexpectedWrites"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
