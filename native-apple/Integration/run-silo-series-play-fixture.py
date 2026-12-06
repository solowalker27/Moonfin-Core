#!/usr/bin/env python3
"""Verify series episode selection and real signed AVPlayer playback."""
import argparse
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
RESUME_ID = "episode-imdb-tt800-1-3"
FIRST_ID = "episode-imdb-tt800-1-1"
WATCHED_ID = "episode-imdb-tt801-1-2"
DENIED_ID = "episode-imdb-tt802-1-3"
RESUME_AT = 4.25
PLAYABLE = {"episode-resume-file": RESUME_AT, "episode-first-file": 0.0}


def series(number, name, episode):
    return {"content_id": f"series-imdb-tt{number}", "type": "series", "title": name, "play_content_id": episode,
            "overview": f"Series detail for {name}."}


ACTIVE = series(800, "Resume This Series", RESUME_ID)
WATCHED = series(801, "Watched Candidate Series", WATCHED_ID)
DENIED = series(802, "Denied Candidate Series", DENIED_ID)


def episode(identifier, number, name, file_id, position=0, played=False):
    return {"content_id": identifier, "type": "episode", "title": name, "series_id": f"series-imdb-tt{number}",
            "season_number": 1, "episode_number": int(identifier.rsplit("-", 1)[-1]),
            "user_state": {"played": played, "position_seconds": position},
            "versions": [{"file_id": file_id, "resolution": "720p"}]}


EPISODES = {
    RESUME_ID: episode(RESUME_ID, 800, "S1E3 Saved Episode", "episode-resume-file", RESUME_AT),
    FIRST_ID: episode(FIRST_ID, 800, "S1E1 Beginning", "episode-first-file"),
    WATCHED_ID: episode(WATCHED_ID, 801, "Already Watched", "episode-watched-file", 16, played=True),
}


class SeriesPlayFixture(BASE["Fixture"]):
    def authorized(self):
        return self.has_profile() and self.headers.get("X-Profile-Id") == "fixture-family"

    def reject(self):
        with self.server.state_lock:
            self.server.unexpected += 1
        self.json({"code": "incorrect_series_playback_scope"}, 403)

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        path = route.path
        if path == "/fixture/series-play":
            with self.server.state_lock:
                self.json({"starts": self.server.starts, "stops": self.server.stops, "media": self.server.media_by_session,
                           "lookups": self.server.lookups, "seasonReads": self.server.season_reads,
                           "unexpected": self.server.unexpected})
        elif path == "/api/v2/user/libraries" and self.authorized():
            self.json({"items": [{"id": 1, "name": "Shows", "type": "series"}]})
        elif path == "/api/v2/catalog" and self.authorized():
            self.json({"items": [ACTIVE, WATCHED, DENIED], "page": {"has_more": False}})
        elif path.startswith("/api/v2/catalog/series/") and path.endswith("/seasons"):
            identifier = path.split("/")[-2]
            if (not self.authorized() or identifier not in (ACTIVE["content_id"], WATCHED["content_id"], DENIED["content_id"])
                    or query != {"image_size": ["medium"], "include_artwork": ["true"]}):
                self.reject()
                return
            base = identifier.removeprefix("series-")
            self.json({"items": [{"content_id": f"season-{base}-{i}", "title": f"Season {i}", "season_number": i}
                                 for i in (2, 1)]})
        elif path.startswith("/api/v2/catalog/items/") and path.endswith("/episodes"):
            identifier = path.split("/")[-2]
            if not self.authorized() or identifier != "season-imdb-tt800-1" or query != {"image_size": ["medium"]}:
                self.reject()
                return
            with self.server.state_lock:
                self.server.season_reads.append(identifier)
            # This endpoint omits type and series fields and its first row is not the pilot.
            self.json({"items": [{k: v for k, v in EPISODES[item].items() if k not in ("series_id", "type")}
                                 for item in (RESUME_ID, FIRST_ID)]})
        elif path.startswith("/api/v2/catalog/items/"):
            identifier = path.rsplit("/", 1)[-1]
            records = {**EPISODES, ACTIVE["content_id"]: ACTIVE, WATCHED["content_id"]: WATCHED, DENIED["content_id"]: DENIED}
            if not self.authorized() or query != {"image_size": ["large"]} or identifier not in (*records, DENIED_ID):
                self.reject()
                return
            status = 403 if identifier == DENIED_ID else 200
            with self.server.state_lock:
                self.server.lookups.append({"id": identifier, "status": status})
            self.json(records.get(identifier, {"code": "forbidden"}), status)
        elif path.startswith("/api/v2/stream/"):
            session = path.rsplit("/", 1)[-1]
            if query != {"st": ["series-fixture"], "token": ["fixture-access"]} or session not in self.server.media_by_session:
                self.reject()
                return
            if self.command == "GET":
                with self.server.state_lock:
                    self.server.media_by_session[session] += 1
            self.media()
        else:
            super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path != "/api/v2/playback/start":
            super().do_POST()
            return
        body = self.body()
        file_id = body.get("file_id")
        if (not self.authorized() or file_id not in PLAYABLE or body.get("start_position") != PLAYABLE[file_id]
                or body.get("profile_id") != "fixture-family" or body.get("installation_id") != "fixture-install"
                or body.get("protocol_version") != 3):
            self.reject()
            return
        session = f"series-{len(self.server.starts) + 1}"
        with self.server.state_lock:
            self.server.starts.append({"session": session, "file": file_id, "start": PLAYABLE[file_id]})
            self.server.media_by_session[session] = 0
        self.json({"outcome": "playable", "session_id": session, "playback_plan": {
            "delivery": "original_http", "plan_id": session, "effective_media_file_id": file_id,
            "stream": {"url": f"/api/v2/stream/{session}?st=series-fixture", "container": "mp4"},
            "timeline": {"player_start_seconds": PLAYABLE[file_id], "timeline_offset_seconds": 0},
        }}, 201)

    def do_DELETE(self):
        address = urlsplit(self.path)
        session = address.path.rsplit("/", 1)[-1]
        body = self.body()
        if (not self.authorized() or address.path != f"/api/v2/playback/{session}" or not body.get("stop_id")
                or body.get("installation_id") != "fixture-install" or session not in self.server.media_by_session):
            self.reject()
            return
        with self.server.state_lock:
            self.server.stops.append({"session": session, "position": body.get("position")})
        self.response(204)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8121)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), SeriesPlayFixture) as server:
        server.state_lock = threading.Lock()
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        server.media = (Path(__file__).resolve().parents[1] / "Resources" / "Demo.mp4").read_bytes()
        server.media_requests = 0
        server.starts = []
        server.stops = []
        server.media_by_session = {}
        server.lookups = []
        server.season_reads = []
        server.unexpected = 0
        print(f"MOONFIN_SILO_SERIES_PLAY_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
