#!/usr/bin/env python3
"""Verify signed Silo Home dismissals, stale context, and unrelated shelves."""
import argparse
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
STALE = "2026-10-14T20:15:00.125Z"
CURRENT = "2026-10-14T20:16:12.500Z"
RESUME = {"content_id": "movie-dismiss-target", "type": "movie", "title": "Dismiss This Movie",
          "position_seconds": 40}
KEEP = {"content_id": "movie-keep", "type": "movie", "title": "Keep Watching This Movie",
        "position_seconds": 120, "progress_updated_at": CURRENT}
NEXT = {"content_id": "episode-imdb-tt0472954-17-1", "type": "episode", "title": "Hide This Episode",
        "series_id": "series-imdb-tt0472954"}
CROSS_SHELF = {**NEXT, "content_id": "episode-imdb-tt0472954-17-2", "title": "Same Show in Continue Watching",
               "position_seconds": 88, "progress_updated_at": CURRENT}
OTHER_NEXT = {"content_id": "episode-imdb-tt1641384-1-2", "type": "episode", "title": "Keep This Next Episode",
              "series_id": "series-imdb-tt1641384"}
CURATED = {"content_id": "movie-curated", "type": "movie", "title": "Keep This Hidden Gem"}


class DismissalFixture(BASE["Fixture"]):
    def authorized(self):
        return self.has_profile() and self.headers.get("X-Profile-Id") == "fixture-family"

    def reject(self):
        with self.server.state_lock:
            self.server.unexpected += 1
        self.json({"code": "incorrect_home_dismissal"}, 403)

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/fixture/home-dismissals":
            with self.server.state_lock:
                self.json({"writes": self.server.writes, "watchReads": self.server.watch_reads,
                           "curatedReads": self.server.curated_reads, "unexpected": self.server.unexpected})
        elif path == "/api/v2/home/layout" and self.authorized():
            self.json({"sections": [
                {"id": "watch", "section_type": "continue_watching", "title": "Continue Watching"},
                {"id": "queue", "section_type": "next_up", "title": "Next Up"},
                {"id": "gems", "section_type": "hidden_gems", "title": "Hidden Gems"},
            ]})
        elif path.startswith("/api/v2/home/sections/") and path.endswith("/items") and self.authorized():
            with self.server.state_lock:
                if path.endswith("/watch/items"):
                    self.server.watch_reads += 1
                    cards = [KEEP]
                    if not self.server.movie_hidden:
                        cards.insert(0, {**RESUME, "progress_updated_at": self.server.presented_timestamp})
                    if not self.server.show_hidden:
                        cards.append(CROSS_SHELF)
                elif path.endswith("/queue/items"):
                    cards = [OTHER_NEXT] if self.server.show_hidden else [NEXT, OTHER_NEXT]
                elif path.endswith("/gems/items"):
                    self.server.curated_reads += 1
                    cards = [CURATED]
                else:
                    self.json({"code": "not_found"}, 404)
                    return
                self.json({"items": cards})
        else:
            super().do_GET()

    def do_PUT(self):
        route = urlsplit(self.path)
        body = self.body()
        movie = "/api/v2/home/dismissals/continue_watching/" + RESUME["content_id"]
        episode = "/api/v2/home/dismissals/next_up/" + NEXT["content_id"]
        if not self.authorized() or route.query or route.path not in (movie, episode):
            self.reject()
            return
        with self.server.state_lock:
            if route.path == movie and body == {"progress_updated_at": STALE} and not self.server.writes:
                status = 409
                self.server.presented_timestamp = CURRENT
            elif (route.path == movie and body == {"progress_updated_at": CURRENT}
                  and self.server.presented_timestamp == CURRENT and not self.server.movie_hidden):
                status = 204
                self.server.movie_hidden = True
            elif route.path == episode and body == {"series_id": NEXT["series_id"]} and not self.server.show_hidden:
                status = 204
                self.server.show_hidden = True
            else:
                self.server.unexpected += 1
                status = 422
            self.server.writes.append({"path": route.path, "body": body, "status": status})
            if status == 204:
                self.response(status)
            else:
                self.json({"code": "stale_progress" if status == 409 else "incorrect_home_dismissal"}, status)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8120)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), DismissalFixture) as server:
        server.state_lock = threading.Lock()
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        server.movie_hidden = False
        server.show_hidden = False
        server.presented_timestamp = STALE
        server.writes = []
        server.watch_reads = 0
        server.curated_reads = 0
        server.unexpected = 0
        print(f"MOONFIN_SILO_HOME_DISMISSALS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
