#!/usr/bin/env python3
"""Serve a Plex profile's season catalog, separate video parts and timeline on loopback."""

import argparse
import json
import re
import runpy
import signal
import tempfile
import time
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Lock
from urllib.parse import parse_qs, urlsplit

SHARED = runpy.run_path(str(Path(__file__).with_name("run-native-track-fixture.py")))
MEDIA = runpy.run_path(str(Path(__file__).with_name("run-episode-browser-fixture.py")))
BASE = "/plex"
DEVICE = "plex-episode-browser"
TOKEN = "plex-episode-viewer-token"
DURATION = 120_000


def season(identifier, index, show="70"):
    return {"ratingKey": identifier, "title": f"Season {index}", "type": "season", "index": index, "parentRatingKey": show}


def episode(identifier, title, season_id, season_number, index, view_offset=0, show="70"):
    return {"ratingKey": identifier, "title": title, "type": "episode", "index": index, "parentIndex": season_number,
            "parentRatingKey": season_id, "grandparentRatingKey": show, "grandparentTitle": "Marin Station",
            "duration": DURATION, "viewOffset": view_offset}


OPEN = episode("81", "First Signal", "71", 1, 1, 2_000)
PICK = episode("92", "Station Echo", "72", 2, 2, 7_000)
DENIED = episode("93", "Closed Frequency", "72", 2, 1)
WRONG = episode("94", "Different Series", "72", 2, 3, show="99")
EXTERNAL_SPECIAL = episode("95", "Different Season", "79", 0, 1)


def playable(item, media_id, part_id, stream_id, language, title):
    part = {"id": part_id, "key": f"/library/parts/{part_id}/clip.mp4", "duration": DURATION,
            "Stream": [{"id": stream_id, "index": 4 if stream_id == 902 else 2, "streamType": 3, "format": "srt", "languageCode": language,
                        "displayTitle": title, "selected": True, "key": f"/library/streams/{stream_id}"}]}
    return {**item, "Media": [{"id": media_id, "container": "mp4", "duration": DURATION, "Part": [part]}]}


class PlexEpisodes(SHARED["Fixture"]):
    def authorized(self):
        return self.headers.get("X-Plex-Token") == TOKEN and self.headers.get("X-Plex-Client-Identifier") == DEVICE

    def record(self, kind, item=None, **fields):
        with self.server.lock:
            self.server.events.append({"kind": kind, "item": item, **fields})

    def container(self, *entries):
        return self.data({"MediaContainer": {"size": len(entries), "Metadata": entries}})

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if route.path == f"{BASE}/fixture/state":
            with self.server.lock:
                return self.data({"events": self.server.events})
        part = re.fullmatch(r"/plex/library/parts/(\d+)/clip\.mp4", route.path)
        if part:
            if query.get("X-Plex-Token") != [TOKEN] or query.get("X-Plex-Client-Identifier") != [DEVICE]:
                return self.reply(401)
            identifier = int(part[1])
            if identifier not in self.server.media:
                self.record("unavailable-part", str(identifier))
                return self.reply(403)
            self.record("part", str(identifier))
            return self.serve_movie(self.server.media[identifier])
        if not self.authorized():
            return self.reply(401)
        if route.path == f"{BASE}/:/timeline":
            return self.timeline(query)
        clip = re.fullmatch(r"/plex/library/streams/(\d+)", route.path)
        if clip:
            cues = {"801": "Captions from First Signal", "902": "Captions from Station Echo"}
            if clip[1] not in cues:
                return self.reply(403)
            self.record("caption", clip[1])
            return self.reply(200, f"1\n00:00:00,000 --> 00:01:30,000\n{cues[clip[1]]}\n".encode(), "application/x-subrip")
        catalog = re.fullmatch(r"/plex/library/metadata/(\d+)(/children)?", route.path)
        if not catalog:
            return self.reply(404)
        if catalog[2]:
            self.record("children", catalog[1])
            if catalog[1] == "70":
                return self.container(season("71", 1), season("72", 2), season("97", 3, show="99"))
            if catalog[1] == "71":
                return self.container(OPEN)
            if catalog[1] == "72":
                return self.container(DENIED, PICK, WRONG, EXTERNAL_SPECIAL)
            return self.reply(403)
        if catalog[1] == OPEN["ratingKey"]:
            self.record("resolve", "81")
            return self.container(playable(OPEN, 800, 810, 801, "eng", "English"))
        if catalog[1] == DENIED["ratingKey"]:
            self.record("deny", "93")
            return self.reply(403)
        if catalog[1] == PICK["ratingKey"]:
            with self.server.lock:
                old_stopped = self.server.old_stopped
                self.server.target_details += 1
                first = self.server.target_details == 1
            self.record("preflight" if first else "resolve", "92", oldStopped=old_stopped)
            if not first and not old_stopped:
                return self.reply(409)
            if first:
                # The authorized bookmark is stable. The renewed playback plan supplies the actual part.
                return self.container(playable(PICK, 900, 920, 901, "fra", "French"))
            return self.container(playable(PICK, 900, 921, 902, "spa", "Spanish"))
        return self.reply(403)

    def timeline(self, query):
        item = query.get("ratingKey", [None])[0]
        state = query.get("state", [None])[0]
        session = query.get("X-Plex-Session-Identifier", [None])[0]
        if item not in ["81", "92"] or not session or query.get("key") != [f"/library/metadata/{item}"]:
            return self.reply(403)
        if state == "stopped" and item == "81":
            time.sleep(0.35)
            with self.server.lock:
                self.server.old_stopped = True
        self.record(state, item, session=session, time=int(query.get("time", ["0"])[0]))
        return self.reply(200)


def main():
    def stop(signum, _):
        raise SystemExit(signum)

    signal.signal(signal.SIGTERM, stop)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="moonfin-plex-episodes-") as scratch:
        folder = Path(scratch)
        original = MEDIA["generate_movie"](folder / "first.mp4", multitrack=True)
        replacement = MEDIA["generate_movie"](folder / "second.mp4", multitrack=True, languages=("jpn", "deu"))
        with ThreadingHTTPServer(("127.0.0.1", args.port), PlexEpisodes) as server:
            server.lock = Lock()
            server.events = []
            server.media = {810: original, 921: replacement}
            server.old_stopped = False
            server.target_details = 0
            print(f"MOONFIN_PLEX_EPISODE_BROWSER_FIXTURE_URL=http://127.0.0.1:{server.server_port}{BASE}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
