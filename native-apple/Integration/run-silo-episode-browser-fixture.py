#!/usr/bin/env python3
"""Exercise the native Silo episode browser during real authenticated MP4 playback."""
import argparse
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


QUEUE = runpy.run_path(str(Path(__file__).with_name("run-silo-season-queue-fixture.py")))
SERIES = "series-imdb-tt921"
CURRENT = "episode-imdb-tt921-1-1"
DENIED = "episode-imdb-tt921-2-1"
TARGET = "episode-imdb-tt921-2-2"
FORBIDDEN_PLAN = "episode-imdb-tt921-2-3"
PLAYABLE = {"file-browser-current": (0, 0, 0), "file-browser-target": (9.5, 4.25, 5.25)}


def episode(identifier, title, file_id, position=0, **fields):
    return {"content_id": identifier, "type": "episode", "title": title,
            "versions": [{"file_id": file_id}], "user_state": {"played": False, "position_seconds": position},
            **fields}


SHOW = {"content_id": SERIES, "type": "series", "title": "Browse While Playing", "play_content_id": CURRENT}
FIRST = episode(CURRENT, "Currently Playing", "file-browser-current")
BLOCKED = episode(DENIED, "Unavailable at Selection", "file-browser-denied")
SECOND = episode(TARGET, "Saved Episode", "file-browser-target", 9.5)
LATER = episode(FORBIDDEN_PLAN, "Unavailable Playback Plan", "file-browser-forbidden")
FUTURE = episode("episode-imdb-tt921-1-2", "Unaired Episode", "file-browser-future", air_date="2099-01-01")
FOREIGN = episode("episode-imdb-tt999-1-1", "Foreign Episode", "file-browser-foreign")
WRONG_SEASON = episode("episode-imdb-tt921-3-1", "Wrong Season", "file-browser-wrong-season")


class EpisodeBrowserFixture(QUEUE["SeasonQueueFixture"]):
    playable = PLAYABLE

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        path = route.path
        if path == "/fixture/episode-browser":
            with self.server.state_lock:
                self.json({"events": self.server.events, "media": self.server.media_by_session,
                           "lookups": self.server.lookups, "seasons": self.server.seasons,
                           "unexpected": self.server.unexpected, "season_lists": self.server.season_lists})
        elif path == "/api/v2/catalog" and self.authorized():
            self.json({"items": [SHOW], "page": {"has_more": False}})
        elif path.startswith("/api/v2/catalog/series/") and path.endswith("/seasons"):
            if (not self.authorized() or path != f"/api/v2/catalog/series/{SERIES}/seasons"
                    or query != {"image_size": ["medium"], "include_artwork": ["true"]}):
                return self.reject()
            with self.server.state_lock:
                playing = bool(self.server.events)
                outage = playing and not self.server.season_lists
                if playing:
                    self.server.season_lists.append(503 if outage else 200)
            if outage:
                return self.json({"code": "temporarily_unavailable"}, 503)
            self.json({"items": [{"content_id": f"season-imdb-tt921-{number}", "title": f"Season {number}",
                                  "season_number": number} for number in (2, 1)]
                                + [{"content_id": "season-imdb-tt999-7", "title": "Foreign Season", "season_number": 7}]})
        elif path.startswith("/api/v2/catalog/items/") and path.endswith("/episodes"):
            identifier = path.split("/")[-2]
            cards = {"season-imdb-tt921-1": [FUTURE, FOREIGN, FIRST, WRONG_SEASON],
                     "season-imdb-tt921-2": [SECOND, BLOCKED, LATER]}
            if not self.authorized() or identifier not in cards or query != {"image_size": ["medium"]}:
                return self.reject()
            with self.server.state_lock:
                self.server.seasons.append(identifier)
            self.json({"items": [{k: v for k, v in item.items() if k != "type"} for item in cards[identifier]]})
        elif path.startswith("/api/v2/catalog/items/"):
            identifier = path.rsplit("/", 1)[-1]
            cards = {item["content_id"]: item for item in (SHOW, FIRST, BLOCKED, SECOND, LATER)}
            if not self.authorized() or query != {"image_size": ["large"]} or identifier not in cards:
                return self.reject()
            status = 403 if identifier == DENIED else 200
            with self.server.state_lock:
                self.server.lookups.append({"id": identifier, "status": status})
            self.json(cards[identifier] if status == 200 else {"code": "forbidden"}, status)
        else:
            super().do_GET()


    def start_playback(self, body):
        if body.get("file_id") != "file-browser-forbidden":
            return super().start_playback(body)
        if (not self.authorized() or body.get("start_position") != 0
                or body.get("profile_id") != "fixture-family" or body.get("installation_id") != "fixture-install"
                or body.get("protocol_version") != 3):
            return self.reject()
        with self.server.state_lock:
            self.server.events.append({"kind": "denied", "session": "browser-forbidden", "position": 0})
        self.json({"code": "forbidden"}, 403)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8124)
    parser.add_argument("--media", required=True, type=Path, help="Looped fixture MP4, at least one minute long")
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), EpisodeBrowserFixture) as server:
        server.state_lock = threading.Lock()
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        server.media = args.media.read_bytes()
        server.media_requests = 0
        server.events = []
        server.media_by_session = {}
        server.lookups = []
        server.seasons = []
        server.season_lists = []
        server.unexpected = 0
        print(f"MOONFIN_SILO_EPISODE_BROWSER_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
