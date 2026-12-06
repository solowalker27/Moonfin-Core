#!/usr/bin/env python3
"""Verify exact Silo credit skip progress, played state and successor ordering."""
import argparse
import math
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


QUEUE = runpy.run_path(str(Path(__file__).with_name("run-silo-season-queue-fixture.py")))
SERIES = "series-imdb-tt951"
SEASON = "season-imdb-tt951-1"
FIRST = "episode-imdb-tt951-1-1"
SECOND = "episode-imdb-tt951-1-2"
SOURCES = {
    "partial": ("movie-credit-partial", "Partial Credits", 34, 32, 58),
    "progress-denied": ("movie-credit-progress-denied", "Credit Progress Denied", 34, 32, 58),
    "watched-denied": ("movie-credit-watched-denied", "Credit Watch Denied", 34, 32, 58),
    "solo-finale": ("movie-credit-terminal", "Credits End Here", 34, 32, None),
    "finale": (FIRST, "Credits Finale", 34, 32, None),
    "next": (SECOND, "Authorized Next Episode", 0, 0, None),
}


def episode(session):
    content, title, position, _, _ = SOURCES[session]
    return {"content_id": content, "title": title,
            "versions": [{"file_id": "file-" + session}],
            "user_state": {"played": False, "position_seconds": position}}


SHOW = {"content_id": SERIES, "type": "series", "title": "Credits To Next Episode", "play_content_id": FIRST}
DETAILS = {detail["content_id"]: detail for detail in [SHOW, *(episode(key) for key in SOURCES)]}


class CreditFixture(QUEUE["SeasonQueueFixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        path = route.path
        if path == "/fixture/credits":
            with self.server.state_lock:
                self.json({"events": self.server.events, "media": self.server.media_by_session,
                           "markers": self.server.markers, "progress": self.server.progress,
                           "watched": self.server.watched, "unexpected": self.server.unexpected})
        elif path == "/api/v2/user/libraries" and self.authorized():
            self.json({"items": [{"id": "1", "name": "Credits", "type": "mixed"}]})
        elif path == "/api/v2/catalog" and self.authorized():
            self.json({"items": [episode(key) for key in ("partial", "progress-denied", "watched-denied", "solo-finale")] + [SHOW],
                       "page": {"has_more": False}})
        elif path == f"/api/v2/catalog/series/{SERIES}/seasons" and self.authorized():
            if query != {"image_size": ["medium"], "include_artwork": ["true"]}:
                return self.reject()
            self.json({"items": [{"content_id": SEASON, "title": "Season 1", "season_number": 1}]})
        elif path == f"/api/v2/catalog/items/{SEASON}/episodes" and self.authorized():
            if query != {"image_size": ["medium"]}:
                return self.reject()
            self.json({"items": [episode("finale"), episode("next")]})
        elif path.startswith("/api/v2/catalog/items/"):
            identifier = path.rsplit("/", 1)[-1]
            if not self.authorized() or query != {"image_size": ["large"]} or identifier not in DETAILS:
                return self.reject()
            self.json(DETAILS[identifier])
        elif path.startswith("/api/v2/markers/files/"):
            file = path.rsplit("/", 1)[-1]
            session = file.removeprefix("effective-")
            if not self.authorized() or query or session not in SOURCES or file != f"effective-{session}":
                return self.reject()
            _, _, _, _, end = SOURCES[session]
            marker = {"kind": "credits", "start_seconds": 38, "end_seconds": end}
            with self.server.state_lock:
                self.server.markers.append(file)
            self.json({"file_id": file, "marker_segments": [] if session == "next" else [marker]})
        else:
            super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path.startswith("/api/v2/playback/") and path.endswith("/progress"):
            session = path.split("/")[-2]
            body = self.body()
            position = body.get("position")
            if (not self.authorized() or session not in SOURCES or body.get("installation_id") != "fixture-install"
                    or not isinstance(position, (int, float)) or not math.isfinite(position)):
                return self.reject()
            status = 403 if session == "progress-denied" and 57.5 <= position <= 58.5 else 204
            with self.server.state_lock:
                self.server.progress.append({"session": session, "position": position, "status": status})
            self.response(status)
        elif path.startswith("/api/v2/watched/"):
            self.body()
            item = path.rsplit("/", 1)[-1]
            session = next((key for key, fields in SOURCES.items() if fields[0] == item), None)
            if not self.authorized() or session not in ("partial", "watched-denied", "solo-finale", "finale"):
                return self.reject()
            target = 157 if session in ("solo-finale", "finale") else 58
            with self.server.state_lock:
                accepted = any(row["session"] == session and row["status"] == 204
                               and abs(row["position"] - target) < 0.75 for row in self.server.progress)
                if session in ("solo-finale", "finale"):
                    accepted = accepted and self.server.events[-1]["kind"] == "stop" and self.server.events[-1]["session"] == session
                if accepted:
                    status = 403 if session == "watched-denied" else 204
                    self.server.watched.append({"item": item, "session": session, "status": status})
                    self.server.events.append({"kind": "watched", "session": session, "position": None})
            if not accepted:
                return self.reject()
            self.response(status)
        else:
            super().do_POST()

    def start_playback(self, body):
        session = (body.get("file_id") or "").removeprefix("file-")
        expected_start = SOURCES[session][2] if session in SOURCES else None
        if (not self.authorized() or expected_start is None or body.get("start_position") != expected_start
                or body.get("profile_id") != "fixture-family" or body.get("installation_id") != "fixture-install"
                or body.get("protocol_version") != 3 or body.get("file_id") != f"file-{session}"):
            return self.reject()
        with self.server.state_lock:
            previous = [entry for entry in self.server.events if entry["session"] == "finale"]
            can_open = session != "next" or ([event["kind"] for event in previous] == ["start", "stop", "watched"])
            if can_open:
                self.server.events.append({"kind": "start", "session": session, "file": body["file_id"], "position": expected_start})
                self.server.media_by_session[session] = 0
        if not can_open:
            return self.reject()
        offset = SOURCES[session][3]
        self.json({"outcome": "playable", "session_id": session, "playback_plan": {
            "delivery": "original_http", "plan_id": session, "effective_media_file_id": f"effective-{session}",
            "stream": {"url": f"/api/v2/stream/{session}?st=queue-fixture", "container": "mp4"},
            "timeline": {"player_start_seconds": expected_start - offset, "timeline_offset_seconds": offset},
        }}, 201)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8127)
    parser.add_argument("--media", type=Path, required=True)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), CreditFixture) as server:
        server.state_lock = threading.Lock()
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        server.media = args.media.read_bytes()
        server.media_requests = 0
        server.events = []
        server.media_by_session = {}
        server.progress = []
        server.watched = []
        server.markers = []
        server.unexpected = 0
        print(f"MOONFIN_SILO_CREDIT_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
