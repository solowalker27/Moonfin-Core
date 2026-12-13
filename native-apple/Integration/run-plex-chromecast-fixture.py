#!/usr/bin/env python3
"""Exercise an authenticated Plex Cast decision and encoder on loopback."""

import json
import runpy
import subprocess
from http.server import ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Lock
from urllib.parse import parse_qs, urlsplit


ACTIVITY = runpy.run_path(str(Path(__file__).with_name("run-plex-home-activity-fixture.py")))
BASE = ACTIVITY["BASE"]
DEVICE = ACTIVITY["DEVICE"]
TOKEN = ACTIVITY["TOKEN"]
ENCODER = BASE + "/video/:/transcode/universal/"
PART = "410"


class Fixture(ACTIVITY["PlexHomeActivity"]):
    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if route.path == BASE + "/fixture/plex-cast-receipt":
            with self.server.lock:
                return self.data(self.server.receipt)
        if route.path.startswith(ENCODER):
            return self.encoder(route.path.removeprefix(ENCODER), query)
        return super().do_GET()

    def timeline(self, query):
        session = query.get("X-Plex-Session-Identifier", [""])[0]
        item = query.get("ratingKey", [""])[0]
        if item != "41" or not session:
            return self.reply(422)
        with self.server.lock:
            self.server.receipt["localSessions"].append(session)
        return super().timeline(query)

    def plex_authorized(self):
        return (self.headers.get("X-Plex-Token") == TOKEN and self.headers.get("X-Plex-Client-Identifier") == DEVICE
                and not self.headers.get("Authorization"))

    def encoder(self, operation, query):
        token = query.pop("X-Plex-Token", [])
        with self.server.lock:
            receipt = self.server.receipt
            if operation == "start.m3u8":
                if token != [TOKEN] or self.headers.get("X-Plex-Token") or query != self.server.encoder_query:
                    return self.reply(403)
                receipt["receiverReads"] += 1
                return self.reply(200, b"#EXTM3U\n#EXT-X-TARGETDURATION:45\n", "application/vnd.apple.mpegurl")
            if token or not self.plex_authorized():
                return self.reply(401)
            session = query.get("session", [None])[0]
            if operation == "stop":
                if not session or session != receipt["encoderSession"] or query.get("X-Plex-Session-Identifier") != [session]:
                    return self.reply(422)
                receipt["encoderStops"].append(session)
                return self.reply(200)
            if operation != "decision" or query.get("path") != ["/library/metadata/41"]:
                return self.reply(422)
            profile = query.get("X-Plex-Client-Profile-Extra", [""])[0]
            if (query.get("mediaIndex") != ["0"] or query.get("partIndex") != ["0"] or query.get("protocol") != ["hls"]
                    or query.get("maxVideoBitrate") != ["20000"] or query.get("X-Plex-Client-Identifier") != [DEVICE]
                    or "container=mp4&videoCodec=h264&audioCodec=aac,mp3" not in profile
                    or "container=webm&videoCodec=vp8,vp9&audioCodec=vorbis,opus" not in profile
                    or "name=video.level&value=41" not in profile or "name=video.width&value=1920" not in profile
                    or "protocol=hls&container=mpegts&videoCodec=h264&audioCodec=aac,mp3" not in profile):
                return self.reply(422)
            if session is None:
                if receipt["decisions"] or query.get("directPlay") != ["1"] or "X-Plex-Session-Identifier" in query:
                    return self.reply(422)
            else:
                if (receipt["decisions"] != ["probe"] or query.get("directPlay") != ["0"]
                        or query.get("X-Plex-Session-Identifier") != [session] or session in receipt["localSessions"]):
                    return self.reply(422)
                self.server.encoder_query = query
                receipt["encoderSession"] = session
            receipt["decisions"].append("probe" if session is None else session)
            item = {"ratingKey": "41", "Media": [{"id": 411, "Part": [{"id": int(PART), "decision": "transcode"}]}]}
            return self.container([item])

    def do_POST(self):
        route = urlsplit(self.path).path
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or "{}")
        with self.server.lock:
            receipt = self.server.receipt
            if route == BASE + "/fixture/cast-load":
                if (body.get("receiver") != "fixture-receiver" or body.get("contentType") != "application/x-mpegURL"
                        or not receipt["receiverReads"] or body.get("position", 0) < 16):
                    return self.reply(422)
                receipt["loads"].append(body)
            elif route == BASE + "/fixture/cast-command" and receipt["loads"] and body.get("command") in {"pause", "stop"}:
                receipt["commands"].append(body["command"])
            else:
                return self.reply(404)
        return self.reply(204)


if __name__ == "__main__":
    with TemporaryDirectory(prefix="moonfin-plex-chromecast-") as scratch:
        movie = Path(scratch) / "fixture.mp4"
        subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=navy:s=320x180:r=24",
                        "-f", "lavfi", "-i", "anullsrc=r=44100:cl=stereo", "-t", "45", "-c:v", "libx264", "-pix_fmt",
                        "yuv420p", "-c:a", "aac", "-movflags", "+faststart", str(movie)], check=True)
        with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
            server.lock = Lock()
            server.movie = movie.read_bytes()
            server.activity = ACTIVITY["ACTIVITY"]
            server.playing = {}
            server.parts = []
            server.paths = []
            server.denied_details = []
            server.unauthorized = []
            server.encoder_query = None
            server.receipt = {"decisions": [], "encoderSession": None, "encoderStops": [], "receiverReads": 0,
                              "localSessions": [], "loads": [], "commands": []}
            print(f"MOONFIN_PLEX_HOME_ACTIVITY_URL=http://127.0.0.1:{server.server_port}{BASE}", flush=True)
            server.serve_forever()
