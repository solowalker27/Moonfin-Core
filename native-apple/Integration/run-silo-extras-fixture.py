#!/usr/bin/env python3
"""Play authorized local Silo extras independently of their parent feature."""

import argparse
import re
import runpy
import subprocess
import tempfile
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
PARENT = {**BASE["TITLE"], "user_data": {"position_seconds": 24, "is_favorite": True},
          "user_state": {"is_favorite": True}, "versions": [
              {"file_id": "parent-original", "edition_raw": "Theatrical", "resolution": "720p"},
              {"file_id": "parent-extended", "edition_raw": "Extended Cut", "resolution": "1080p"},
          ], "extras": [
              {"content_id": "trailer-local", "file_id": 71, "title": "Local Trailer", "kind": "trailer", "duration_seconds": 16},
              {"content_id": "feature-local", "file_id": 92, "title": "On the Set", "kind": "behind_the_scenes", "duration_seconds": 16},
              {"content_id": "teaser-missing", "title": "Unavailable Local Teaser", "kind": "teaser"},
          ]}
FILES = {"71": "trailer", "92": "feature", "parent-extended": "parent"}


class ExtrasFixture(BASE["Fixture"]):
    def authorized(self):
        return self.has_profile() and self.headers.get("X-Profile-Id") == "fixture-family"

    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path
        if path == "/fixture/extras":
            with self.server.state_lock:
                self.json({"starts": self.server.starts, "media": sorted(self.server.media_reads),
                           "stops": self.server.stops, "childDetails": self.server.child_details,
                           "watchUpdates": self.server.watch_updates})
        elif path == "/api/v2/playback/capabilities" and self.authorized():
            self.json({"allowed": True, "protocol_versions": [3], "installation_id": "fixture-install",
                       "features": ["fixed_media_file_v1"]})
        elif path == "/api/v2/catalog/items/movie-fixture" and self.authorized():
            self.json(PARENT)
        elif path.startswith("/api/v2/catalog/items/") and any(extra in path for extra in ("trailer-local", "feature-local")):
            with self.server.state_lock:
                self.server.child_details += 1
            self.json({"code": "not_found"}, 404)
        elif path.startswith("/api/v2/stream/"):
            self.child_media(path, parse_qs(route.query))
        elif path.startswith("/fixture/extras/probe/"):
            clip = path.rsplit("/", 1)[-1]
            with self.server.state_lock:
                admitted = clip in self.server.media_reads
            if admitted:
                self.response(200, self.server.clips[clip], "video/mp4")
            else:
                self.json({"code": "no_player_request"}, 404)
        else:
            super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/api/v2/playback/start":
            self.start()
        elif re.fullmatch(r"/api/v2/playback/(trailer|feature|parent)-session/progress", path):
            self.body()
            if self.authorized():
                self.response(204)
            else:
                self.json({"code": "profile_verification_required"}, 403)
        elif path.startswith(("/api/v2/user-state/", "/api/v2/user/")):
            self.watch_update()
        else:
            super().do_POST()

    def do_PUT(self):
        if urlsplit(self.path).path.startswith(("/api/v2/user-state/", "/api/v2/user/")):
            self.watch_update()
        else:
            super().do_PUT()

    def watch_update(self):
        self.body()
        with self.server.state_lock:
            self.server.watch_updates += 1
        self.json({"code": "unrelated_watch_update"}, 422)

    def do_DELETE(self):
        path = urlsplit(self.path).path
        if path.startswith(("/api/v2/user-state/", "/api/v2/user/")):
            self.watch_update()
            return
        result = re.fullmatch(r"/api/v2/playback/(trailer|feature|parent)-session", path)
        body = self.body()
        if not result or not self.authorized() or not body.get("stop_id"):
            self.json({"code": "invalid_stop"}, 422)
            return
        with self.server.state_lock:
            self.server.stops.append({"clip": result[1], "position": body.get("position")})
        self.response(204)

    def start(self):
        body = self.body()
        if not self.authorized():
            self.json({"code": "profile_verification_required"}, 403)
            return
        file = str(body.get("file_id"))
        clip = FILES.get(file)
        position = 24 if clip == "parent" else 0
        if (not clip or body.get("protocol_version") != 3 or body.get("profile_id") != "fixture-family"
                or body.get("start_position") != position
                or body.get("allow_alternate_versions") is not (False if clip == "parent" else None)):
            self.json({"code": "invalid_file_selection"}, 422)
            return
        with self.server.state_lock:
            self.server.starts.append({"file": file, "position": position})
        self.json({"outcome": "playable", "session_id": f"{clip}-session", "playback_plan": {
            "delivery": "original_http", "effective_media_file_id": int(file) if file.isdigit() else file,
            "stream": {"url": f"/api/v2/stream/{clip}-session/stream.mp4?st={clip}-signed", "container": "mp4"},
            "timeline": {"player_start_seconds": position, "timeline_offset_seconds": 0},
        }}, 201)

    def child_media(self, path, query):
        result = re.fullmatch(r"/api/v2/stream/(trailer|feature|parent)-session/stream\.mp4", path)
        if not result or query != {"st": [f"{result[1]}-signed"], "token": ["fixture-access"]}:
            self.json({"code": "invalid_token"}, 401)
            return
        clip = result[1]
        data = self.server.clips[clip]
        headers = {"Accept-Ranges": "bytes"}
        requested = self.headers.get("Range")
        status = 200
        if requested:
            match = re.fullmatch(r"bytes=(\d+)-(\d*)", requested)
            if not match:
                self.response(416, headers={"Content-Range": f"bytes */{len(data)}"})
                return
            start = int(match[1])
            end = min(int(match[2]) if match[2] else len(data) - 1, len(data) - 1)
            if end < start:
                self.response(416, headers={"Content-Range": f"bytes */{len(data)}"})
                return
            headers["Content-Range"] = f"bytes {start}-{end}/{len(data)}"
            data = data[start:end + 1]
            status = 206
        if self.command == "GET":
            with self.server.state_lock:
                self.server.media_reads.add(clip)
        self.response(status, data, "video/mp4", headers)


def make_clip(path, color, frequency, duration):
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", f"color=c={color}:s=320x240:r=25",
        "-f", "lavfi", "-i", f"sine=frequency={frequency}:sample_rate=48000", "-t", str(duration),
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "ultrafast", "-c:a", "aac", "-movflags", "+faststart", str(path),
    ], check=True)
    return path.read_bytes()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8111)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="silo-extras-media-") as directory:
        base = Path(directory)
        clips = {clip: make_clip(base / f"{clip}.mp4", color, frequency, duration)
                 for clip, color, frequency, duration in [("trailer", "navy", 440, 16), ("feature", "teal", 660, 16),
                                                           ("parent", "maroon", 880, 60)]}
        with ThreadingHTTPServer(("127.0.0.1", args.port), ExtrasFixture) as server:
            server.clips = clips
            server.state_lock = threading.Lock()
            server.enable_subtitles = False
            server.enable_remote_subtitles = False
            server.library_navigation = False
            server.starts = []
            server.stops = []
            server.media_reads = set()
            server.child_details = 0
            server.watch_updates = 0
            print(f"MOONFIN_SILO_EXTRAS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
