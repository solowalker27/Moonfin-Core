#!/usr/bin/env python3
"""Serve a Plex viewer's generated video and on-demand subtitle contract on loopback."""

import argparse
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import parse_qs, urlsplit


SHARED = run_path(Path(__file__).with_name("run-native-track-fixture.py"))
TOKEN = "plex-subtitle-token"
DEVICE = "fixture-client"
BASE = "/plex"
ITEM = f"{BASE}/library/metadata/77"
REMOTE = f"{ITEM}/subtitles"
STREAM = "/library/streams/105"
TRACK = {"id": 105, "index": 3, "streamType": 3, "format": "srt", "languageCode": "eng",
         "displayTitle": "English", "selected": True, "key": STREAM}
EXISTING = {"id": 104, "index": 2, "streamType": 3, "codec": "subrip", "languageCode": "eng",
            "displayTitle": "English", "key": "/library/streams/104"}
DECOY = {**TRACK, "key": "/library/streams/66"}


def part(identifier, streams=()):
    return {"id": identifier, "key": f"/library/parts/{identifier}/fixture.mp4",
            "duration": 18000, "Stream": streams}


class Fixture(SHARED["Fixture"]):
    def authorized(self):
        return self.headers.get("X-Plex-Token") == TOKEN and self.headers.get("X-Plex-Client-Identifier") == DEVICE

    def do_GET(self):
        address = urlsplit(self.path)
        query = parse_qs(address.query)
        path = address.path
        if path == f"{BASE}/fixture/state":
            with self.server.lock:
                return self.data({
                    "downloads": self.server.downloads, "captionStreams": self.server.captions,
                    "searchLanguages": self.server.languages, "playingParts": sorted(self.server.playing_parts),
                    "reportingSessions": sorted(self.server.reporting_sessions),
                })
        if path.startswith(f"{BASE}/library/parts/"):
            if (path != f"{BASE}/library/parts/22/fixture.mp4" or query.get("X-Plex-Token") != [TOKEN]
                    or query.get("X-Plex-Client-Identifier") != [DEVICE]):
                return self.reply(403)
            with self.server.lock:
                self.server.playing_parts.add(22)
            return self.serve_movie()
        if not self.authorized():
            return self.reply(401)
        if path == BASE + "/":
            return self.data({"MediaContainer": {"allowSync": False, "machineIdentifier": "fixture-plex"}})
        if path == ITEM:
            with self.server.lock:
                if self.server.downloads:
                    self.server.refreshes += 1
                ready = self.server.refreshes >= 2
            return self.data({"MediaContainer": {"Metadata": [{
                "ratingKey": "77", "title": "Plex Subtitle Fixture", "type": "movie", "duration": 36000,
                "Media": [
                    {"id": 1, "duration": 18000, "Part": [part(17, [DECOY])]},
                    {"id": 2, "duration": 36000, "Part": [part(21, [DECOY]), part(22, [EXISTING, TRACK] if ready else [EXISTING])]},
                ],
            }]}})
        if path == REMOTE:
            if query != {"language": ["en"]}:
                return self.reply(422)
            with self.server.lock:
                self.server.languages.append("en")
            return self.data({"MediaContainer": {"Stream": [
                {"id": 901, "title": "Fixture English", "languageCode": "eng", "format": "srt", "providerTitle": "OpenSubtitles"},
            ]}})
        if path == f"{BASE}{STREAM}":
            with self.server.lock:
                if self.server.refreshes < 2:
                    return self.reply(422)
                self.server.captions.append(STREAM)
            return self.reply(200, b"1\n00:00:00,250 --> 00:00:12,000\nCaption from the selected Plex part\n", "application/x-subrip")
        if path == f"{BASE}/:/timeline":
            if query.get("ratingKey") != ["77"] or not query.get("X-Plex-Session-Identifier"):
                return self.reply(422)
            with self.server.lock:
                self.server.reporting_sessions.update(query["X-Plex-Session-Identifier"])
            return self.reply(200)
        self.reply(404)

    def do_PUT(self):
        if not self.authorized():
            return self.reply(401)
        address = urlsplit(self.path)
        query = parse_qs(address.query)
        key = query.get("key", [""])[0]
        if address.path != REMOTE or query != {"key": ["/library/streams/901"]}:
            return self.reply(422)
        with self.server.lock:
            self.server.downloads.append(key)
        self.reply(204)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    media = (Path(__file__).resolve().parents[1] / "Resources" / "Demo.mp4").read_bytes()
    with ThreadingHTTPServer(("127.0.0.1", args.port), Fixture) as server:
        server.movie = media
        server.lock = Lock()
        server.downloads = []
        server.captions = []
        server.languages = []
        server.playing_parts = set()
        server.reporting_sessions = set()
        server.refreshes = 0
        print(f"MOONFIN_PLEX_REMOTE_SUBTITLE_FIXTURE_URL=http://127.0.0.1:{server.server_port}{BASE}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
