#!/usr/bin/env python3
"""Serve the Plex activity hub, title authorization, playable parts, and timeline."""

import argparse
import json
import re
import runpy
import subprocess
import tempfile
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Lock
from urllib.parse import parse_qs, urlsplit


FIXTURE = runpy.run_path(str(Path(__file__).with_name("run-native-track-fixture.py")))["Fixture"]
TOKEN = "plex-home-activity-viewer-token"
DEVICE = "plex-home-activity"
BASE = "/plex"
DURATION = 45_000

RESUME = {"ratingKey": "41", "title": "Saved Plex Movie", "type": "movie", "duration": DURATION, "viewOffset": 17_000}
ZERO = {"ratingKey": "42", "title": "Plex Explicit Zero", "type": "movie", "duration": DURATION, "viewOffset": 0}
DENIED = {"ratingKey": "43", "title": "Unavailable Plex Movie", "type": "movie", "duration": DURATION, "viewOffset": 8_000}
NEXT = {"ratingKey": "81", "title": "Next Plex Episode", "type": "episode", "duration": DURATION,
        "index": 1, "parentIndex": 1, "parentRatingKey": "71", "grandparentRatingKey": "70", "grandparentTitle": "Plex Harbor"}
SUCCESSOR = {**NEXT, "ratingKey": "82", "title": "Later Plex Episode", "index": 2}
SEASON = {"ratingKey": "71", "type": "season", "title": "Season 1", "index": 1, "parentRatingKey": "70"}
ACTIVITY = [NEXT, RESUME, DENIED, ZERO]
PLAYABLE = {"41": (RESUME, "410"), "81": (NEXT, "810")}
PAGED_RESUME = {"ratingKey": "44", "title": "Paged Plex Film", "type": "movie", "viewOffset": 2000}
PAGED_NEXT = {**NEXT, "ratingKey": "83", "title": "Paged Plex Episode", "index": 3}


def paged_activity():
    fillers = [{**NEXT, "ratingKey": str(key), "grandparentRatingKey": "900", "grandparentTitle": "Hidden Plex Series"}
               for key in range(101, 134)]
    resume = [RESUME, *[{**entry, "viewOffset": 1000} for entry in fillers[:17]], PAGED_RESUME]
    duplicate = {key: value for key, value in RESUME.items() if key != "viewOffset"}
    upcoming = [NEXT, duplicate, *fillers[17:], PAGED_NEXT]
    return upcoming + resume


class PlexHomeActivity(FIXTURE):
    def log_request(self, code="-", size="-"):
        self.log_message('"%s %s" %s', self.command, urlsplit(self.path).path, code)

    def container(self, metadata=(), **fields):
        return self.data({"MediaContainer": {"size": len(metadata), "Metadata": metadata, **fields}})

    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path
        query = parse_qs(route.query)
        if path == BASE + "/fixture/home-activity":
            with self.server.lock:
                return self.data({"playing": self.server.playing, "parts": self.server.parts, "paths": self.server.paths,
                                  "deniedDetails": self.server.denied_details, "unauthorized": self.server.unauthorized})
        part = re.fullmatch(BASE + r"/library/parts/(\d+)/fixture\.mp4", path)
        if part:
            return self.serve_part(part[1], query, path)
        if (self.headers.get("X-Plex-Token") != TOKEN or self.headers.get("X-Plex-Client-Identifier") != DEVICE
                or self.headers.get("Authorization") or self.headers.get("X-Emby-Token")):
            with self.server.lock:
                self.server.unauthorized.append(path)
            return self.reply(401)
        with self.server.lock:
            self.server.paths.append(path)

        if path == BASE + "/hubs/continueWatching/items":
            start = int(query.get("X-Plex-Container-Start", ["0"])[0])
            size = int(query.get("X-Plex-Container-Size", [str(len(self.server.activity))])[0])
            return self.container(self.server.activity[start:start + size], totalSize=len(self.server.activity))
        if path == BASE + "/library/sections":
            return self.container(Directory=[{"key": "5", "type": "show", "title": "Plex Activity Library"}])
        if path == BASE + "/library/metadata/70/children":
            return self.container([SEASON])
        if path == BASE + "/library/metadata/71/children":
            return self.container([NEXT, SUCCESSOR])
        if path == BASE + "/:/timeline":
            return self.timeline(query)
        detail = re.fullmatch(BASE + r"/library/metadata/(\d+)", path)
        if detail:
            item = detail[1]
            if item == "43":
                with self.server.lock:
                    self.server.denied_details.append(item)
                return self.reply(403)
            if item in PLAYABLE:
                title, part_id = PLAYABLE[item]
                return self.container([{**title, "Media": [{"id": int(part_id) + 1, "container": "mp4",
                                        "duration": DURATION, "Part": [{"id": int(part_id), "duration": DURATION,
                                        "key": f"/library/parts/{part_id}/fixture.mp4"}]}]}])
            if item == PAGED_NEXT["ratingKey"]:
                return self.container([PAGED_NEXT])
        if path in (BASE + "/identity", BASE + "/"):
            return self.container(machineIdentifier="plex-home-activity-server")
        return self.container()

    def serve_part(self, part_id, query, path):
        if (query.get("X-Plex-Token") != [TOKEN] or query.get("X-Plex-Client-Identifier") != [DEVICE]
                or part_id not in {"410", "810"}):
            with self.server.lock:
                self.server.unauthorized.append(path)
            return self.reply(403)
        with self.server.lock:
            self.server.parts.append(part_id)
        return self.serve_movie()

    def timeline(self, query):
        item = query.get("ratingKey", [""])[0]
        state = query.get("state", [""])[0]
        if (item not in PLAYABLE or query.get("key") != [f"/library/metadata/{item}"]
                or not query.get("X-Plex-Session-Identifier")):
            with self.server.lock:
                self.server.unauthorized.append(f"timeline:{item}")
            return self.reply(403)
        if state == "playing":
            time = int(query.get("time", ["0"])[0])
            with self.server.lock:
                self.server.playing.setdefault(item, time)
        return self.reply(200, b"{}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--paging", action="store_true", help="Serve two activity pages for the combined shelf.")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="moonfin-plex-home-activity-") as scratch:
        movie = Path(scratch) / "fixture.mp4"
        subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi",
                        "-i", "color=c=navy:s=320x180:r=24", "-f", "lavfi", "-i", "anullsrc=r=44100:cl=stereo",
                        "-t", "45", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac",
                        "-movflags", "+faststart", str(movie)], check=True)
        with ThreadingHTTPServer(("127.0.0.1", 0), PlexHomeActivity) as server:
            server.lock = Lock()
            server.movie = movie.read_bytes()
            server.activity = paged_activity() if args.paging else ACTIVITY
            server.playing = {}
            server.parts = []
            server.paths = []
            server.denied_details = []
            server.unauthorized = []
            print(f"MOONFIN_PLEX_HOME_ACTIVITY_URL=http://127.0.0.1:{server.server_port}{BASE}", flush=True)
            server.serve_forever()
