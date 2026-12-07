#!/usr/bin/env python3
"""Serve two authorized seasons and real MP4 bytes for native episode browsing."""

import argparse
import json
import re
import runpy
import subprocess
import tempfile
import time
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Lock
from urllib.parse import parse_qs, urlsplit

BASE = runpy.run_path(str(Path(__file__).with_name("run-media-bar-preview-fixture.py")))
CatalogFixture = BASE["CatalogFixture"]
SERIES = "gallery-first"
USER = "fixture"
RUNTIME = 1_200_000_000


def season(number):
    return {"Id": f"season-{number}", "Name": f"Season {number}", "Type": "Season",
            "IndexNumber": number, "ParentId": SERIES, "SeriesId": SERIES}


def episode(item_id, name, season_number, number, ticks=0, **metadata):
    return {"Id": item_id, "Name": name, "Type": "Episode", "SeriesId": SERIES, "SeriesName": "Tide Lines",
            "SeasonId": f"season-{season_number}", "ParentIndexNumber": season_number, "IndexNumber": number,
            "RunTimeTicks": RUNTIME, "Overview": f"What happens in {name}.",
            "UserData": {"PlaybackPositionTicks": ticks, "Played": False}, **metadata}


CURRENT = episode("episode-current", "The First Light", 1, 1, 20_000_000)
MID = episode("episode-mid", "A Later Tide", 1, 2)
DENIED = episode("episode-denied", "Unlisted Crossing", 2, 1)
PICKED = episode("episode-picked", "Deep Water", 2, 2, 70_000_000)
NEXT = episode("episode-next", "Outer Harbor", 2, 3)
PLAN_DENIED = episode("episode-plan-denied", "Storm Warning", 2, 4)
MISSING = episode("episode-missing", "Missing Episode", 2, 5, LocationType="Virtual")
UNAIRED = episode("episode-unaired", "Unreleased Episode", 2, 6, PremiereDate="2999-01-01T00:00:00Z")
FOREIGN = dict(episode("foreign-episode", "Foreign Episode", 2, 7), SeriesId="another-series")
ROWS = {item["Id"]: item for item in [CURRENT, MID, DENIED, PICKED, NEXT, PLAN_DENIED, MISSING, UNAIRED, FOREIGN]}


class EpisodesFixture(CatalogFixture):
    media_bar_layout = True

    @staticmethod
    def gallery_film(key):
        item = CatalogFixture.gallery_film(key)
        return {**item, "Name": "Tide Lines", "Type": "Series", "ChildCount": 2} if key == "first" else item

    def record(self, event, item, **fields):
        with self.server.event_lock:
            self.server.events.append({"event": event, "item": item, **fields})

    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path
        if path == "/episode-browser-state":
            with self.server.event_lock:
                self.reply({"events": list(self.server.events)})
            return
        if path == f"/scope/Shows/{SERIES}/Seasons":
            if not self.authorized("scope"):
                return
            if parse_qs(route.query).get("UserId") != [USER]:
                return self.send_error(422)
            self.record("seasons", SERIES)
            if self.server.deny_seasons:
                return self.send_error(403)
            self.page([season(1), season(2)])
            return
        if path == f"/scope/Shows/{SERIES}/Episodes":
            if not self.authorized("scope"):
                return
            query = parse_qs(route.query)
            if query.get("UserId") != [USER]:
                return self.send_error(422)
            selected = query.get("SeasonId", [None])[0]
            self.record("episodes", selected or "all")
            if selected == "season-1":
                self.page([MID, CURRENT])
            elif selected == "season-2":
                self.page([NEXT, DENIED, FOREIGN, MISSING, PICKED, UNAIRED, PLAN_DENIED])
            elif selected is None:
                self.page([CURRENT, MID, PICKED, NEXT])
            else:
                self.send_error(404)
            return
        details = re.fullmatch(r"/scope/Users/fixture/Items/(episode-[a-z-]+|foreign-episode)", path)
        if details:
            if not self.authorized("scope"):
                return
            item = details[1]
            self.record("details", item)
            if item == DENIED["Id"]:
                return self.send_error(403)
            if item in ROWS:
                self.reply(ROWS[item])
            else:
                self.send_error(404)
            return
        media = re.fullmatch(r"/scope/Videos/([^/]+)/stream", path)
        if media:
            return self.stream(media[1], parse_qs(route.query), headers_only=False)
        return super().do_GET()

    def do_HEAD(self):
        route = urlsplit(self.path)
        media = re.fullmatch(r"/scope/Videos/([^/]+)/stream", route.path)
        if media:
            return self.stream(media[1], parse_qs(route.query), headers_only=True)
        self.send_error(404)

    def do_POST(self):
        route = urlsplit(self.path)
        negotiation = re.fullmatch(r"/scope/Items/([^/]+)/PlaybackInfo", route.path)
        if not negotiation and not route.path.startswith("/scope/Sessions/Playing"):
            return super().do_POST()
        if not self.authorized("scope"):
            return
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
        if negotiation:
            item = negotiation[1]
            self.record("negotiate", item)
            if item == PLAN_DENIED["Id"]:
                return self.send_error(403)
            if (item not in (CURRENT["Id"], MID["Id"], PICKED["Id"], NEXT["Id"])
                    or body.get("UserId") != USER or not body.get("EnableDirectPlay")
                    or parse_qs(route.query).get("userId") != [USER]):
                return self.send_error(422)
            self.reply({"PlaySessionId": f"session-{item}", "MediaSources": [
                {"Id": f"source-{item}", "Container": "mp4", "SupportsDirectPlay": True, "RunTimeTicks": RUNTIME}
            ]})
            return
        item = body.get("ItemId")
        if body.get("PlaySessionId") != f"session-{item}" or body.get("MediaSourceId") != f"source-{item}":
            return self.send_error(422)
        if route.path.endswith("/Stopped"):
            # A fast speculative next PlaybackInfo would arrive during this deliberately held Stop.
            time.sleep(0.4)
            self.record("stop", item, ticks=body.get("PositionTicks"))
        elif route.path == "/scope/Sessions/Playing":
            self.record("start", item, ticks=body.get("PositionTicks"))
        self.reply({})

    def stream(self, item, query, headers_only):
        if (item not in ROWS or query.get("api_key") != ["scope-fixture-token"] or query.get("Static") != ["true"]
                or query.get("MediaSourceId") != [f"source-{item}"] or query.get("PlaySessionId") != [f"session-{item}"]):
            return self.send_error(403)
        size = len(self.server.video)
        start, end = 0, size - 1
        interval = self.headers.get("Range")
        if interval:
            match = re.fullmatch(r"bytes=(\d+)-(\d*)", interval)
            if not match:
                return self.send_error(416)
            start = int(match[1])
            if match[2]:
                end = min(end, int(match[2]))
            if start > end:
                return self.send_error(416)
        self.send_response(206 if interval else 200)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Content-Length", str(end - start + 1))
        self.send_header("Accept-Ranges", "bytes")
        if interval:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        if not headers_only:
            try:
                self.wfile.write(self.server.video[start:end + 1])
            except (BrokenPipeError, ConnectionResetError):
                pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--deny-seasons", action="store_true")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="moonfin-episode-browser-") as scratch:
        movie = Path(scratch) / "episode.mp4"
        subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=teal:s=320x180:r=24",
                        "-f", "lavfi", "-i", "anullsrc=r=44100:cl=stereo", "-t", "120",
                        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac",
                        "-movflags", "+faststart", str(movie)], check=True)
        with ThreadingHTTPServer(("127.0.0.1", args.port), EpisodesFixture) as server:
            server.video = movie.read_bytes()
            server.deny_seasons = args.deny_seasons
            server.events = []
            server.event_lock = Lock()
            print(f"MOONFIN_EPISODE_BROWSER_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
