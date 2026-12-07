#!/usr/bin/env python3
"""Serve source-scoped Emby chapter markers and authenticated Plex markers on real media."""

import argparse
import json
import re
import runpy
import signal
import subprocess
import tempfile
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Lock
from urllib.parse import parse_qs, urlsplit

SCRIPTS = Path(__file__).parent
PLEX = runpy.run_path(str(SCRIPTS / "run-plex-episode-browser-fixture.py"))
EMBY = runpy.run_path(str(SCRIPTS / "run-episode-browser-fixture.py"))
PLEX_MARKERS = [
    {"type": "intro", "startTimeOffset": 16_000, "endTimeOffset": 25_000},
    {"type": "credits", "startTimeOffset": 29_000, "endTimeOffset": 34_000},
    {"type": "credits", "startTimeOffset": 35_000, "endTimeOffset": 40_000, "final": True},
    {"type": "commercial", "startTimeOffset": 26_000, "endTimeOffset": 29_000},
    {"type": "intro", "startTimeOffset": 4_000, "endTimeOffset": 5_000},
    {"type": "bookmark", "startTimeOffset": 0, "endTimeOffset": 15_000},
    {"type": "credits", "startTimeOffset": 0, "endTimeOffset": "malformed"},
    {"type": "intro", "startTimeOffset": -123, "endTimeOffset": 9_000},
    {"type": "intro", "startTimeOffset": 34_500, "endTimeOffset": 34_455},
]


class PlexMarkers(PLEX["PlexEpisodes"]):
    def do_GET(self):
        route = urlsplit(self.path)
        match = re.fullmatch(r"/plex/library/metadata/(81|82|83|84)", route.path)
        if not match:
            return super().do_GET()
        if not self.authorized():
            return self.reply(401)
        item = match[1]
        query = parse_qs(route.query)
        if query.get("includeMarkers") == ["1"]:
            self.record("markers", item)
            if item == "82":
                return self.reply(403)
            if item == "84":
                return self.container({"ratingKey": item})
            marker_item = item if item == "81" else "999"
            return self.container({"ratingKey": marker_item, "Marker": PLEX_MARKERS})
        if "includeMarkers" in query:
            return self.reply(422)
        self.record("resolve", item)
        titles = {"81": "Selected Plex Multipart", "82": "Plex Marker Permission Denied",
                  "83": "Plex Marker Metadata Belongs To A Different Title", "84": "Plex Without Markers"}
        return self.container({
            "ratingKey": item, "title": titles[item], "type": "movie", "duration": 40_000,
            "Media": [{"id": 800, "container": "mp4", "duration": 40_000, "Part": [
                {"id": 810, "key": "/library/parts/810/clip.mp4", "duration": 20_000},
                {"id": 811, "key": "/library/parts/811/clip.mp4", "duration": 20_000},
            ]}],
        })

    def timeline(self, query):
        item = query.get("ratingKey", [None])[0]
        state = query.get("state", [None])[0]
        session = query.get("X-Plex-Session-Identifier", [None])[0]
        if item not in ["81", "82", "83"] or not session or query.get("key") != [f"/library/metadata/{item}"]:
            return self.reply(403)
        self.record(state, item, session=session, time=int(query.get("time", ["0"])[0]))
        return self.reply(200)


def chapter(ticks, marker=None):
    return {"Name": "Fixture chapter", "StartPositionTicks": ticks, "MarkerType": marker}


class EmbyMarkers(EMBY["EpisodesFixture"]):
    def do_POST(self):
        route = urlsplit(self.path)
        if route.path != "/scope/Items/episode-current/PlaybackInfo":
            return super().do_POST()
        if not self.authorized("scope"):
            return
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
        selected = body.get("MediaSourceId")
        if (selected not in [None, "source-episode-current"] or body.get("UserId") != EMBY["USER"]
                or parse_qs(route.query).get("userId") != [EMBY["USER"]] or not body.get("EnableDirectPlay")):
            return self.send_error(422)
        source = {"Id": "source-episode-current", "Container": "mp4", "SupportsDirectPlay": True,
                  "RunTimeTicks": EMBY["RUNTIME"]}
        sources = [source] if selected is None else [{**source, "Id": "earlier-unselected-version"}, source]
        self.record("negotiate", "episode-current", source=selected)
        return self.reply({"PlaySessionId": "session-episode-current", "MediaSources": sources})

    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/scope/Users/fixture/Items/episode-current":
            if not self.authorized("scope"):
                return
            query = parse_qs(route.query)
            fields = query.get("Fields", [""])[0].split(",")
            if "Chapters" in fields:
                self.record("markers", EMBY["CURRENT"]["Id"], fields=fields)
                if self.server.deny_markers:
                    return self.send_error(403)
                runtime = EMBY["RUNTIME"]
                if self.server.flat_markers:
                    return self.reply({**EMBY["CURRENT"], "Chapters": [
                        chapter(20_000_000, "IntroStart"), chapter(110_000_000, "introEnd"),
                        chapter(1_110_000_000, "CreditsStart"),
                    ]})
                return self.reply({
                    **EMBY["CURRENT"],
                    "Chapters": [chapter(0, "IntroStart"), chapter(190_000_000, "IntroEnd")],
                    "MediaSources": [
                        {"Id": "earlier-unselected-version", "RunTimeTicks": runtime,
                         "Chapters": [chapter(0, "IntroStart"), chapter(190_000_000, "IntroEnd")]},
                        {"Id": "source-episode-current", "RunTimeTicks": runtime,
                         "Chapters": [chapter(-10_000_000, "IntroStart"), chapter(20_000_000, 1),
                                      chapter("malformed", "IntroEnd"), chapter(80_000_000, "Chapter"),
                                      chapter(1_110_000_000, 3)]},
                    ],
                })
        return super().do_GET()


def generate_part(path, color, frequency):
    subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi",
                    "-i", f"color={color}:s=320x180:r=12", "-f", "lavfi",
                    "-i", f"sine=frequency={frequency}:sample_rate=44100", "-t", "20",
                    "-c:v", "libx264", "-c:a", "aac", "-movflags", "+faststart", str(path)], check=True)
    return path.read_bytes()


def main():
    def stop(signum, _):
        raise SystemExit(signum)

    signal.signal(signal.SIGTERM, stop)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--provider", choices=("plex", "emby"), required=True)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--deny-markers", action="store_true")
    mode.add_argument("--flat-markers", action="store_true")
    args = parser.parse_args()
    handler = PlexMarkers if args.provider == "plex" else EmbyMarkers
    with tempfile.TemporaryDirectory(prefix="moonfin-provider-marker-") as scratch:
        folder = Path(scratch)
        with ThreadingHTTPServer(("127.0.0.1", args.port), handler) as server:
            server.events = []
            server.lock = Lock()
            server.event_lock = server.lock
            if args.provider == "plex":
                server.media = {810: generate_part(folder / "first.mp4", "teal", 450),
                                811: generate_part(folder / "second.mp4", "navy", 880)}
                suffix = "PLEX"
            else:
                server.video = EMBY["generate_movie"](folder / "episode.mp4")
                server.reordered_video = None
                server.deny_seasons = False
                server.track_carry = False
                server.different_audio_default = False
                server.deny_markers = args.deny_markers
                server.flat_markers = args.flat_markers
                suffix = "EMBY_DENIED" if args.deny_markers else "EMBY_FLAT" if args.flat_markers else "EMBY"
            print(f"MOONFIN_PROVIDER_MARKER_{suffix}_URL=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
