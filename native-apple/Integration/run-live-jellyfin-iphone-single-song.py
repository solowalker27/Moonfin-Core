#!/usr/bin/env python3
"""Verify the iPhone accessory for a single authorized stock Jellyfin Music leaf."""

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
from urllib.parse import parse_qs, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
ARTIST = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-artist-tracks.py"))
TEST = "MoonfinNativeUITests/JellyfinAlbumAccessoryUITests/testStockStandaloneSongDetailsRetainsOnlyTheExactMusicTrack"
TITLE = "Second Tone"


class SongRelay(ARTIST["ALBUM"]["AlbumRelay"]):
    def exchange(self):
        if urlsplit(self.path).path == "/fixture/deny-leaf":
            if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            with self.server.lock:
                self.server.refuse_next_leaf = True
            return self.reply(200, json.dumps(self.server.snapshot()).encode())
        return super().exchange()

    def reads_leaf_details(self, path, query):
        # The player fetches Chapters and MediaSources on the same route after negotiation.
        fields = set(query.get("fields", "").lower().split(","))
        return self.command == "GET" and path == self.server.leaf_path and {"parentid", "mediasources"} <= fields

    def catalog_rejection(self, path, query):
        if self.reads_leaf_details(path, query):
            with self.server.lock:
                if self.server.refuse_next_leaf:
                    self.server.refuse_next_leaf = False
                    return 403
        return super().catalog_rejection(path, query)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        query = {key.lower(): value[0] for key, value in parse_qs(route.query).items()}
        if self.command == "GET" and route.path == self.server.leaf_path:
            reads = "leafReads" if self.reads_leaf_details(route.path, query) else "navigationReads"
            with self.server.lock:
                self.server.receipt[reads].append(dict(status=status, authorized=self.authorized()))
        if self.command == "GET" and route.path == self.server.ancestors_path:
            ancestors = json.loads(body) if status == 200 else []
            music = [row["Id"] for row in ancestors if row.get("CollectionType") == "music"]
            with self.server.lock:
                self.server.receipt["ancestorReads"].append(dict(status=status, authorized=self.authorized(),
                    exactViewer=query.get("userid") == self.server.viewer_id, musicLibraries=music))
        return super().reply(status, body, content_type, headers)

    do_POST = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()

    with ExitStack() as cleanup:
        address, _, viewer, user, password, _, items, version = ARTIST["fixture"](cleanup)
        song = items[TITLE]["Id"]
        music, = [row["Id"] for row in viewer.request(f"/Users/{user}/Views")["Items"]
                  if row["Name"] == ARTIST["LIBRARY"] and row.get("CollectionType") == "music"]
        ancestors_path = f"/Items/{song}/Ancestors"

        def authorized_ancestors():
            ancestors = viewer.request(f"{ancestors_path}?UserId={user}")
            if [row["Id"] for row in ancestors if row.get("CollectionType") == "music"] == [music]:
                return ancestors

        ARTIST["WAIT_FOR"](authorized_ancestors, "Stock did not index the exact Song's Music ancestry.", timeout=45)
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), SongRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = user
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens = set()
        relay.lock = Lock()
        relay.leaf_path = f"/Users/{user}/Items/{song}"
        relay.ancestors_path = ancestors_path
        relay.refuse_next_leaf = False
        relay.receipt = dict(version=version, viewer=ARTIST["VIEWER"], song=song, title=TITLE, musicLibrary=music,
                             signedIn=[], leafReads=[], navigationReads=[], ancestorReads=[], events=[], unexpectedWrites=[])

        def snapshot():
            with relay.lock:
                return json.loads(json.dumps(relay.receipt))

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        env = dict(os.environ, TEST_RUNNER_MOONFIN_SINGLE_SONG_URL=f"http://127.0.0.1:{relay.server_port}",
                   TEST_RUNNER_MOONFIN_SINGLE_SONG_PASSWORD=password, TEST_RUNNER_MOONFIN_SINGLE_SONG_KEY=relay.fixture_key)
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
            assert relay.receipt["signedIn"] == [ARTIST["VIEWER"]] and not relay.receipt["unexpectedWrites"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
