#!/usr/bin/env python3
"""Verify Silo segment prompts and skips against the effective file's source clock."""
import argparse
import math
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


QUEUE = runpy.run_path(str(Path(__file__).with_name("run-silo-season-queue-fixture.py")))
TITLE = {"content_id": "movie-marker-fixture", "type": "movie", "title": "Silo Marker Fixture",
         "versions": [{"file_id": "file-marker"}], "user_state": {"played": False, "position_seconds": 34}}
SESSION = "marker"
EFFECTIVE = "marker-effective-alternate"
MARKERS = [
    {"kind": "intro", "start_seconds": 58, "end_seconds": 65},
    {"kind": "recap", "start_seconds": 68, "end_seconds": 82},
    {"kind": "intro", "start_seconds": 38, "end_seconds": 55},
    {"kind": "intro", "start_seconds": 38, "end_seconds": 55},
    {"kind": "intro", "start_seconds": 55.5, "end_seconds": 56},
    {"kind": "preview", "start_seconds": 83, "end_seconds": 92},
]


class MarkerFixture(QUEUE["SeasonQueueFixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        path = route.path
        if path == "/fixture/markers":
            with self.server.state_lock:
                self.json({"events": self.server.events, "media": self.server.media_by_session,
                           "marker_files": self.server.marker_files, "progress": self.server.progress,
                           "unexpected": self.server.unexpected})
        elif path == "/api/v2/catalog" and self.authorized():
            self.json({"items": [TITLE], "page": {"has_more": False}})
        elif path == "/api/v2/user/libraries" and self.authorized():
            self.json({"items": [{"id": 1, "name": "Movies", "type": "movies"}]})
        elif path.startswith("/api/v2/catalog/items/"):
            if not self.authorized() or path != "/api/v2/catalog/items/movie-marker-fixture" or query != {"image_size": ["large"]}:
                return self.reject()
            self.json(TITLE)
        elif path.startswith("/api/v2/markers/"):
            with self.server.state_lock:
                playing = bool(self.server.events and self.server.events[-1]["kind"] == "start")
            if not self.authorized() or path != f"/api/v2/markers/files/{EFFECTIVE}" or query or not playing:
                return self.reject()
            with self.server.state_lock:
                self.server.marker_files.append(EFFECTIVE)
            self.json({"file_id": EFFECTIVE, "marker_segments": MARKERS,
                       "intro": {"start_seconds": 34, "end_seconds": 100}})
        else:
            super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == f"/api/v2/playback/{SESSION}/progress":
            body = self.body()
            position = body.get("position")
            if not self.authorized() or body.get("installation_id") != "fixture-install" or not isinstance(position, (int, float)) or not math.isfinite(position):
                return self.reject()
            with self.server.state_lock:
                self.server.progress.append(position)
            self.response(204)
        else:
            super().do_POST()

    def start_playback(self, body):
        if (not self.authorized() or body.get("file_id") != "file-marker" or body.get("start_position") != 34
                or body.get("profile_id") != "fixture-family" or body.get("installation_id") != "fixture-install"
                or body.get("protocol_version") != 3):
            return self.reject()
        with self.server.state_lock:
            self.server.events.append({"kind": "start", "session": SESSION, "file": "file-marker", "position": 34})
            self.server.media_by_session[SESSION] = 0
        self.json({"outcome": "playable", "session_id": SESSION, "playback_plan": {
            "delivery": "original_http", "plan_id": "marker-plan", "requested_media_file_id": "file-marker",
            "effective_media_file_id": EFFECTIVE,
            "stream": {"url": f"/api/v2/stream/{SESSION}?st=queue-fixture", "container": "mp4"},
            "timeline": {"player_start_seconds": 2, "timeline_offset_seconds": 32},
        }}, 201)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8126)
    parser.add_argument("--media", required=True, type=Path)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), MarkerFixture) as server:
        server.state_lock = threading.Lock()
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        server.media = args.media.read_bytes()
        server.media_requests = 0
        server.events = []
        server.media_by_session = {}
        server.marker_files = []
        server.progress = []
        server.unexpected = 0
        print(f"MOONFIN_SILO_MARKER_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
