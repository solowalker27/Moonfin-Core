#!/usr/bin/env python3
"""Verify native Silo episode handoff using signed streams and the bundled video."""
import argparse
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
SHOWS = {901: "Advance This Season", 902: "Close This Season", 903: "Denied Next Episode"}
PLAYABLE = {
    "file-901-1": (22.25, 13.25, 9),
    "file-901-2": (0, 0, 0),
    "file-902-1": (0, 0, 0),
    "file-903-1": (22.25, 13.25, 9),
}


def series(identifier):
    return {"content_id": f"series-imdb-tt{identifier}", "type": "series", "title": SHOWS[identifier],
            "play_content_id": f"episode-imdb-tt{identifier}-1-1", "overview": f"Series detail for {SHOWS[identifier]}."}


def episode(identifier, number, season=1):
    file_id = f"file-{identifier}-{number}"
    return {"content_id": f"episode-imdb-tt{identifier}-{season}-{number}", "type": "episode",
            "title": f"Episode {number} of {SHOWS.get(identifier, 'Other Series')}", "series_id": f"series-imdb-tt{identifier}",
            "season_number": season, "episode_number": number, "versions": [{"file_id": file_id}],
            "user_state": {"played": False, "position_seconds": 5 if number == 2 else PLAYABLE.get(file_id, (0,))[0]}}


class SeasonQueueFixture(BASE["Fixture"]):
    playable = PLAYABLE

    def authorized(self):
        return self.has_profile() and self.headers.get("X-Profile-Id") == "fixture-family"

    def reject(self):
        with self.server.state_lock:
            self.server.unexpected += 1
        self.json({"code": "incorrect_episode_scope"}, 403)

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        path = route.path
        if path == "/fixture/season-queue":
            with self.server.state_lock:
                self.json({"events": self.server.events, "media": self.server.media_by_session,
                           "lookups": self.server.lookups, "seasons": self.server.seasons,
                           "unexpected": self.server.unexpected, "pending_stop": getattr(self.server, "pending_stop", None)})
        elif path == "/api/v2/user/libraries" and self.authorized():
            self.json({"items": [{"id": 1, "name": "Shows", "type": "series"}]})
        elif path == "/api/v2/catalog" and self.authorized():
            self.json({"items": [series(value) for value in SHOWS], "page": {"has_more": False}})
        elif path.startswith("/api/v2/catalog/series/") and path.endswith("/seasons"):
            identifier = path.split("/")[-2]
            if not self.authorized() or query != {"image_size": ["medium"], "include_artwork": ["true"]}:
                self.reject()
                return
            base = identifier.removeprefix("series-")
            self.json({"items": [{"content_id": f"season-{base}-1", "title": "Season 1", "season_number": 1}]})
        elif path.startswith("/api/v2/catalog/items/") and path.endswith("/episodes"):
            identifier = path.split("/")[-2]
            authorized_seasons = {f"season-imdb-tt{value}-1": value for value in (901, 903)}
            if not self.authorized() or identifier not in authorized_seasons or query != {"image_size": ["medium"]}:
                self.reject()
                return
            value = authorized_seasons[identifier]
            with self.server.state_lock:
                self.server.seasons.append(identifier)
            # A real season listing omits the type/series fields. Foreign and duplicate rows are intentional.
            items = [episode(value, 1), episode(value, 1), episode(999, 2), episode(value, 2, season=2),
                     episode(value, 2), episode(value, 3)]
            self.json({"items": [{k: field for k, field in item.items() if k not in ("type", "series_id")} for item in items]})
        elif path.startswith("/api/v2/catalog/items/"):
            identifier = path.rsplit("/", 1)[-1]
            cards = {f"series-imdb-tt{value}": series(value) for value in SHOWS}
            for value, number in ((901, 1), (901, 2), (902, 1), (903, 1), (903, 2)):
                card = episode(value, number)
                cards[card["content_id"]] = card
            if not self.authorized() or query != {"image_size": ["large"]} or identifier not in cards:
                self.reject()
                return
            status = 403 if identifier == "episode-imdb-tt903-1-2" else 200
            with self.server.state_lock:
                self.server.lookups.append({"id": identifier, "status": status})
            self.json(cards[identifier] if status == 200 else {"code": "forbidden"}, status)
        elif path.startswith("/api/v2/stream/"):
            session = path.rsplit("/", 1)[-1]
            if query != {"st": ["queue-fixture"], "token": ["fixture-access"]} or session not in self.server.media_by_session:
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
        if path == "/fixture/release-stop" and getattr(self.server, "held_stop_session", None):
            self.server.stop_release.set()
            self.response(204)
            return
        if path.startswith("/api/v2/playback/") and path.endswith("/progress"):
            session = path.split("/")[-2]
            if not self.authorized() or session not in self.server.media_by_session:
                self.reject()
                return
            self.body()
            self.response(204)
            return
        if path != "/api/v2/playback/start":
            super().do_POST()
            return
        self.start_playback(self.body())

    def start_playback(self, body):
        file_id = body.get("file_id")
        if (not self.authorized() or file_id not in self.playable or body.get("start_position") != self.playable[file_id][0]
                or body.get("profile_id") != "fixture-family" or body.get("installation_id") != "fixture-install"
                or body.get("protocol_version") != 3):
            self.reject()
            return
        session = file_id.removeprefix("file-")
        with self.server.state_lock:
            self.server.events.append({"kind": "start", "session": session, "file": file_id, "position": body["start_position"]})
            self.server.media_by_session[session] = 0
        self.json({"outcome": "playable", "session_id": session, "playback_plan": {
            "delivery": "original_http", "plan_id": session, "effective_media_file_id": file_id,
            "stream": {"url": f"/api/v2/stream/{session}?st=queue-fixture", "container": "mp4"},
            "timeline": {"player_start_seconds": self.playable[file_id][1], "timeline_offset_seconds": self.playable[file_id][2]},
        }}, 201)

    def do_DELETE(self):
        address = urlsplit(self.path)
        session = address.path.rsplit("/", 1)[-1]
        body = self.body()
        if (not self.authorized() or address.path != f"/api/v2/playback/{session}" or not body.get("stop_id")
                or body.get("installation_id") != "fixture-install" or session not in self.server.media_by_session):
            self.reject()
            return
        if session == getattr(self.server, "held_stop_session", None):
            with self.server.state_lock:
                self.server.pending_stop = {"kind": "stop", "session": session, "position": body.get("position")}
            if not self.server.stop_release.wait(timeout=30):
                self.reject()
                return
        with self.server.state_lock:
            self.server.events.append({"kind": "stop", "session": session, "position": body.get("position")})
            if getattr(self.server, "pending_stop", None) is not None and self.server.pending_stop["session"] == session:
                self.server.pending_stop = None
        self.response(204)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8122)
    parser.add_argument("--hold-first-stop", action="store_true")
    parser.add_argument("--media", type=Path, default=Path(__file__).resolve().parents[1] / "Resources" / "Demo.mp4")
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), SeasonQueueFixture) as server:
        server.state_lock = threading.Lock()
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        server.media = args.media.read_bytes()
        server.media_requests = 0
        server.events = []
        server.held_stop_session = "901-1" if args.hold_first_stop else None
        server.pending_stop = None
        server.stop_release = threading.Event()
        server.media_by_session = {}
        server.lookups = []
        server.seasons = []
        server.unexpected = 0
        print(f"MOONFIN_SILO_SEASON_QUEUE_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
