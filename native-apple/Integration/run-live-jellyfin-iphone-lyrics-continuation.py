#!/usr/bin/env python3
"""Verify the iPhone Lyrics sheet across an authorized, natural Jellyfin album transition."""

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
from urllib.parse import urlsplit

NATIVE = Path(__file__).resolve().parents[1]
ARTIST = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-artist-tracks.py"))
TEST = "MoonfinNativeUITests/JellyfinAlbumAccessoryUITests/testStockIPhoneJellyfinLyricsStayOpenAcrossTheExactAlbumTrackChange"
FIRST = "First Tone"
SECOND = "Second Tone"
FIRST_LINES = ["The lamp turns blue.", "Follow the lamp by the door."]
SECOND_LINES = ["The next page is unmarked.", "The porch light stays on."]


def write_sidecars(library):
    first, = library.glob(f"**/*{FIRST}.m4a")
    second, = library.glob(f"**/*{SECOND}.m4a")
    first.with_suffix(".lrc").write_text(f"[00:00.00]{FIRST_LINES[0]}\n[01:19.00]{FIRST_LINES[1]}\n", encoding="utf-8")
    second.with_suffix(".txt").write_text("\n".join(SECOND_LINES) + "\n", encoding="utf-8")


class LyricsRelay(ARTIST["ALBUM"]["AlbumRelay"]):
    def exchange(self):
        if urlsplit(self.path).path == "/fixture/release-lyrics":
            if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            self.server.release_lyrics.set()
            return self.reply(200, json.dumps(self.server.snapshot()).encode())
        return super().exchange()

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path).path
        if self.command == "GET" and route.startswith("/Audio/") and route.endswith("/Lyrics"):
            item = route.split("/")[2]
            if status == 200 and item == self.server.successor and self.authorized():
                with self.server.lock:
                    self.server.receipt["awaitingSuccessorLyrics"] = True
                if not self.server.release_lyrics.wait(timeout=25):
                    return super().reply(503)
            with self.server.lock:
                self.server.receipt["lookups"].append(dict(item=item, status=status, authorized=self.authorized()))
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
        address, admin, viewer, user, password, _, items, version = ARTIST["fixture"](cleanup, prepare_music=write_sidecars)
        first, second = items[FIRST]["Id"], items[SECOND]["Id"]
        detail = viewer.request(f"/Users/{user}/Items/{first}")
        album = detail["AlbumId"]
        assert viewer.request(f"/Users/{user}/Items/{second}")["AlbumId"] == album
        def sidecars_available():
            try:
                timed = viewer.request(f"/Audio/{first}/Lyrics")["Lyrics"]
                untimed = viewer.request(f"/Audio/{second}/Lyrics")["Lyrics"]
            except RuntimeError:
                return False
            return ([row["Text"] for row in timed] == FIRST_LINES and [row.get("Start") for row in timed] == [0, 790_000_000]
                    and [row["Text"].strip() for row in untimed if row["Text"].strip()] == SECOND_LINES
                    and all(row.get("Start") is None for row in untimed))

        if not sidecars_available():
            admin.request("/Library/Refresh", "POST")
            ARTIST["WAIT_FOR"](sidecars_available, "Stock did not finish indexing both authored lyric sidecars.", timeout=45)
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), LyricsRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = user
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens = set()
        relay.lock = Lock()
        relay.successor = second
        relay.release_lyrics = Event()
        relay.receipt = dict(version=version, viewer=ARTIST["VIEWER"], album=album, albumTitle=detail["Album"],
                             tracks=[dict(id=first, title=FIRST, lines=FIRST_LINES),
                                     dict(id=second, title=SECOND, lines=SECOND_LINES)],
                             signedIn=[], lookups=[], awaitingSuccessorLyrics=False, events=[], unexpectedWrites=[])

        def snapshot():
            with relay.lock:
                return json.loads(json.dumps(relay.receipt))

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        cleanup.callback(relay.release_lyrics.set)
        env = dict(os.environ, TEST_RUNNER_MOONFIN_IPHONE_LYRICS_URL=f"http://127.0.0.1:{relay.server_port}",
                   TEST_RUNNER_MOONFIN_IPHONE_LYRICS_PASSWORD=password, TEST_RUNNER_MOONFIN_IPHONE_LYRICS_KEY=relay.fixture_key)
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
