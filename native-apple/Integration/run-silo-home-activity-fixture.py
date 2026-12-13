#!/usr/bin/env python3
"""Serve authenticated Silo Home cards backed by real synthetic playback."""

import argparse
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


BROWSER = runpy.run_path(str(Path(__file__).with_name("run-silo-episode-browser-fixture.py")))
EpisodeBrowserFixture = BROWSER["EpisodeBrowserFixture"]


class HomeActivityFixture(EpisodeBrowserFixture):
    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/api/v2/home/layout":
            if not self.authorized() or route.query:
                return self.reject()
            return self.json({"sections": [
                {"id": "watch", "section_type": "continue_watching", "title": "Continue Watching"},
                {"id": "next", "section_type": "next_up", "title": "Next Up"},
            ]})
        if route.path in ("/api/v2/home/sections/watch/items", "/api/v2/home/sections/next/items"):
            if not self.authorized() or parse_qs(route.query) != {"image_size": ["medium"]}:
                return self.reject()
            if "/watch/" in route.path:
                # The authorized detail has the newer resume point.
                cards = [{**BROWSER["SECOND"], "position_seconds": 4,
                          "user_state": {"position_seconds": 4, "played": False}}]
            else:
                cards = [{**card, "item_source": "next_up"} for card in (BROWSER["FIRST"], BROWSER["BLOCKED"])]
            return self.json({"items": cards})
        return super().do_GET()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--media", required=True, type=Path, help="Looped synthetic MP4 at least one minute long")
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", 0), HomeActivityFixture) as server:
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
        print(f"MOONFIN_SILO_HOME_ACTIVITY_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
