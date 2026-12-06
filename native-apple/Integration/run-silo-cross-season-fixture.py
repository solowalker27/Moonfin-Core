#!/usr/bin/env python3
"""Verify native cross-season autoplay against authenticated, actual MP4 sessions."""
import argparse
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


QUEUE = runpy.run_path(str(Path(__file__).with_name("run-silo-season-queue-fixture.py")))
SHOWS = {911: "Next Season", 912: "Empty Next Season", 913: "Denied Next Season", 914: "Close Season Finale"}
PLAYABLE = {f"file-{value}-1": (22.25, 13.25, 9) for value in SHOWS} | {
    "file-911-2-1": (0, 0, 0), "file-914-1": (0, 0, 0),
}


def series(value):
    return {"content_id": f"series-imdb-tt{value}", "type": "series", "title": SHOWS[value],
            "play_content_id": f"episode-imdb-tt{value}-1-1"}


def episode(value, season, number):
    file_id = f"file-{value}-1" if season == 1 else f"file-{value}-{season}-{number}"
    return {"content_id": f"episode-imdb-tt{value}-{season}-{number}", "type": "episode",
            "title": f"Season {season} Episode {number}", "series_id": f"series-imdb-tt{value}",
            "season_number": season, "episode_number": number, "versions": [{"file_id": file_id}],
            "user_state": {"played": False, "position_seconds": PLAYABLE[file_id][0] if season == 1 else 5}}


class CrossSeasonFixture(QUEUE["SeasonQueueFixture"]):
    playable = PLAYABLE

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        path = route.path
        if path == "/api/v2/catalog" and self.authorized():
            self.json({"items": [series(value) for value in SHOWS], "page": {"has_more": False}})
        elif path.startswith("/api/v2/catalog/series/") and path.endswith("/seasons"):
            identifier = path.split("/")[-2]
            if (not self.authorized() or identifier not in {series(value)["content_id"] for value in SHOWS}
                    or query != {"image_size": ["medium"], "include_artwork": ["true"]}):
                return self.reject()
            base = identifier.removeprefix("series-")
            self.json({"items": [{"content_id": f"season-{base}-{number}", "title": f"Season {number}",
                                  "season_number": number} for number in (3, 0, 2, 1)]})
        elif path.startswith("/api/v2/catalog/items/") and path.endswith("/episodes"):
            identifier = path.split("/")[-2]
            scopes = {f"season-imdb-tt{value}-{number}": (value, number) for value in (911, 912, 913) for number in (1, 2)}
            if not self.authorized() or identifier not in scopes or query != {"image_size": ["medium"]}:
                return self.reject()
            value, number = scopes[identifier]
            with self.server.state_lock:
                self.server.seasons.append(identifier)
            items = ([episode(value, 1, 1)] if number == 1 else
                     [] if value == 912 else [episode(value, 2, 2), episode(value, 2, 1)])
            self.json({"items": [{k: v for k, v in item.items() if k not in ("type", "series_id")} for item in items]})
        elif path.startswith("/api/v2/catalog/items/"):
            identifier = path.rsplit("/", 1)[-1]
            cards = {item["content_id"]: item for value in SHOWS
                     for item in (series(value), episode(value, 1, 1), episode(value, 2, 1))}
            if not self.authorized() or query != {"image_size": ["large"]} or identifier not in cards:
                return self.reject()
            status = 403 if identifier == "episode-imdb-tt913-2-1" else 200
            with self.server.state_lock:
                self.server.lookups.append({"id": identifier, "status": status})
            self.json(cards[identifier] if status == 200 else {"code": "forbidden"}, status)
        else:
            super().do_GET()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8123)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), CrossSeasonFixture) as server:
        server.state_lock = threading.Lock()
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        server.media = (Path(__file__).resolve().parents[1] / "Resources" / "Demo.mp4").read_bytes()
        server.media_requests = 0
        server.events = []
        server.media_by_session = {}
        server.lookups = []
        server.seasons = []
        server.unexpected = 0
        print(f"MOONFIN_SILO_CROSS_SEASON_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
