#!/usr/bin/env python3
"""Serve same-ID Home titles on two authenticated Jellyfin profiles."""

import json
import re
import runpy
import subprocess
import tempfile
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Lock
from urllib.parse import parse_qs, urlsplit


INTEGRATION = Path(__file__).parent
CatalogFixture = runpy.run_path(str(INTEGRATION / "run-federated-search-fixture.py"))["FixtureHandler"]
VideoFixture = runpy.run_path(str(INTEGRATION / "run-native-track-fixture.py"))["Fixture"]
RUNTIME = 450_000_000
RESUME = {"alpha": 170_000_000, "beta": 240_000_000}


class ActivityFixture(CatalogFixture):
    combined_home_activity = True
    starts = {}
    start_counts = {}
    streams = []
    denied_details = []
    unexpected = []
    lock = Lock()
    video_reply = VideoFixture.reply

    def log_request(self, code="-", size="-"):
        self.log_message('"%s %s" %s', self.command, urlsplit(self.path).path, code)

    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/federated-activity/state":
            with self.lock:
                return self.reply({"starts": self.starts, "startCounts": self.start_counts, "streams": self.streams,
                                   "deniedDetails": self.denied_details, "unexpected": self.unexpected})
        if route.path.count("/") == 4 and route.path.endswith("/stream"):
            return self.serve_video(route)
        if re.fullmatch(r"/(alpha|beta)/Items/[^/]+/Images/.+", route.path):
            server = route.path.split("/")[1]
            if parse_qs(route.query).get("ApiKey") != [f"{server}-fixture-token"]:
                return self.reject(f"image:{server}")
            return self.send_error(404)
        return super().do_GET()

    def do_HEAD(self):
        return self.do_GET()

    def authorized(self, server):
        if super().authorized(server):
            return True
        with self.lock:
            self.unexpected.append(f"unauthorized:{self.command}:{urlsplit(self.path).path}")
        return False

    def movie(self, server, label):
        return {"Id": "resume-shared", "Type": "Movie", "Name": f"{server.title()} Resume {label}",
                "RunTimeTicks": RUNTIME, "UserData": {"PlaybackPositionTicks": RESUME[server],
                "LastPlayedDate": "2026-12-02T20:00:00Z" if server == "alpha" else "2026-12-01T20:00:00Z"}}

    def serve_combined_home_activity(self, server, path):
        if server in RESUME and path == "/UserItems/Resume":
            self.page([self.movie(server, "Film")])
        elif server in RESUME and path in ("/Users/fixture/Items/resume-shared", "/Items/resume-shared"):
            self.reply(self.movie(server, "Details"))
        elif server == "beta" and path in ("/Users/fixture/Items/next-shared", "/Items/next-shared"):
            with self.lock:
                self.denied_details.append("beta:next-shared")
            self.send_error(403)
        else:
            return super().serve_combined_home_activity(server, path)
        return True

    def serve_video(self, route):
        _, server, _, item, _ = route.path.split("/")
        query = parse_qs(route.query)
        if (server != "alpha" or item != "resume-shared" or query.get("api_key") != ["alpha-fixture-token"]
                or query.get("MediaSourceId") != ["alpha-source"] or query.get("PlaySessionId") != ["alpha-playback"]
                or query.get("Static") != ["true"]):
            return self.reject(f"stream:{server}:{item}")
        with self.lock:
            self.streams.append(f"{server}:{item}")
        data = self.server.movie
        requested = self.headers.get("Range")
        match = re.fullmatch(r"bytes=(\d+)-(\d*)", requested or "")
        if not match:
            return self.video_reply(200, data, "video/mp4", {"Accept-Ranges": "bytes"})
        start = int(match[1])
        end = min(int(match[2]) if match[2] else len(data) - 1, len(data) - 1)
        if start > end:
            return self.video_reply(416, headers={"Content-Range": f"bytes */{len(data)}"})
        return self.video_reply(206, data[start:end + 1], "video/mp4",
                                {"Accept-Ranges": "bytes", "Content-Range": f"bytes {start}-{end}/{len(data)}"})

    def do_POST(self):
        path = urlsplit(self.path).path
        if not (path.endswith("/PlaybackInfo") or "/Sessions/Playing" in path):
            return super().do_POST()
        target = self.target()
        if target is None:
            return
        server, route, query = target
        if not self.authorized(server):
            return
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
        if route.endswith("/PlaybackInfo"):
            if (server != "alpha" or route != "/Items/resume-shared/PlaybackInfo"
                    or query.get("userId") != ["fixture"] or body.get("UserId") != "fixture"
                    or body.get("EnableDirectPlay") is not True):
                return self.reject(f"prepare:{server}:{route}")
            return self.reply({"PlaySessionId": "alpha-playback", "MediaSources": [{
                "Id": "alpha-source", "Container": "mp4", "SupportsDirectPlay": True, "RunTimeTicks": RUNTIME,
            }]})
        if (server != "alpha" or body.get("ItemId") != "resume-shared" or body.get("MediaSourceId") != "alpha-source"
                or body.get("PlaySessionId") != "alpha-playback" or body.get("PlayMethod") != "DirectPlay"):
            return self.reject(f"report:{server}:{body.get('ItemId')}")
        if route == "/Sessions/Playing":
            with self.lock:
                key = f"{server}:{body['ItemId']}"
                self.starts[key] = body.get("PositionTicks")
                self.start_counts[key] = self.start_counts.get(key, 0) + 1
        self.send_response(204)
        self.end_headers()

    def reject(self, description):
        with self.lock:
            self.unexpected.append(description)
        self.send_error(403)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="moonfin-federated-activity-") as scratch:
        movie = Path(scratch) / "fixture.mp4"
        subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi",
                        "-i", "color=c=navy:s=320x180:r=24", "-f", "lavfi", "-i", "anullsrc=r=44100:cl=stereo",
                        "-t", "45", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac",
                        "-movflags", "+faststart", str(movie)], check=True)
        with ThreadingHTTPServer(("127.0.0.1", 0), ActivityFixture) as server:
            server.movie = movie.read_bytes()
            print(f"MOONFIN_FEDERATED_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()
