#!/usr/bin/env python3
"""Exercise authenticated uninterrupted Silo episode playback and Still Watching."""
import argparse
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-season-queue-fixture.py")))
EPISODES = range(1, 6)
PLAYABLE = {
    f"file-901-{number}": (2.25, 0.25, 2) if number == 1 else (0, 0, 0)
    for number in EPISODES
}


def episode(number):
    item = BASE["episode"](901, number)
    item["user_state"]["position_seconds"] = PLAYABLE[f"file-901-{number}"][0]
    return item


class StillWatchingFixture(BASE["SeasonQueueFixture"]):
    playable = PLAYABLE

    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path
        query = parse_qs(route.query)
        if path == "/fixture/season-queue":
            with self.server.state_lock:
                self.json({"events": self.server.events, "media": self.server.media_by_session,
                           "lookups": self.server.lookups, "seasons": self.server.seasons,
                           "unexpected": self.server.unexpected, "pending_stop": self.server.pending_stop,
                           "paused_samples": self.server.paused_samples})
            return
        if path == "/api/v2/catalog" and self.authorized():
            self.json({"items": [BASE["series"](901)], "page": {"has_more": False}})
            return
        if path == "/api/v2/catalog/items/season-imdb-tt901-1/episodes":
            if not self.authorized() or query != {"image_size": ["medium"]}:
                self.reject()
                return
            with self.server.state_lock:
                self.server.seasons.append("season-imdb-tt901-1")
            self.json({"items": [episode(number) for number in EPISODES]})
            return
        if path.startswith("/api/v2/catalog/items/episode-"):
            identifier = path.rsplit("/", 1)[-1]
            items = {item["content_id"]: item for item in map(episode, EPISODES)}
            if not self.authorized() or identifier not in items or query != {"image_size": ["large"]}:
                self.reject()
                return
            with self.server.state_lock:
                self.server.lookups.append({"id": identifier, "status": 200})
            self.json(items[identifier])
            return
        super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path.startswith("/api/v2/playback/") and path.endswith("/progress"):
            session = path.split("/")[-2]
            if not self.authorized() or session not in self.server.media_by_session:
                self.reject()
                return
            sample = self.body()
            if sample.get("is_paused") is True:
                with self.server.state_lock:
                    self.server.paused_samples.append({"kind": "pause", "session": session,
                                                       "position": sample.get("position")})
            self.response(204)
            return
        super().do_POST()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--media", type=Path, required=True)
    parser.add_argument("--hold-second-stop", action="store_true")
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), StillWatchingFixture) as server:
        server.state_lock = threading.Lock()
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        server.media = args.media.read_bytes()
        server.media_requests = 0
        server.events = []
        server.held_stop_session = "901-2" if args.hold_second_stop else None
        server.pending_stop = None
        server.paused_samples = []
        server.stop_release = threading.Event()
        server.media_by_session = {}
        server.lookups = []
        server.seasons = []
        server.unexpected = 0
        print(f"MOONFIN_SILO_STILL_WATCHING_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
