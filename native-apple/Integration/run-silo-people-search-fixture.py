#!/usr/bin/env python3
"""Serve separate Silo title and people searches with one stale people response."""

import argparse
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


PEOPLE = runpy.run_path(str(Path(__file__).with_name("run-silo-people-fixture.py")))
PERSON = PEOPLE["PERSON"]


class SearchFixture(PEOPLE["PeopleFixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path
        query = parse_qs(route.query)
        if path == "/fixture/people-search":
            with self.server.state_lock:
                self.json({"queries": self.server.search_queries, "titleQueries": self.server.title_queries,
                           "people": self.server.people_reads, "cursors": self.server.filmography_cursors,
                           "rejections": self.server.rejections})
        elif path == "/fixture/people-search/release":
            self.server.release_search.set()
            self.response(204 if self.server.stale_response.wait(timeout=3) else 409)
        elif path == "/api/v2/catalog/search/capabilities":
            if not self.authorized():
                self.reject_people()
                return
            self.json({"allowed": True, "state": "available", "people_media_scope": True,
                       "video_with_episodes_scope": True})
        elif path == "/api/v2/catalog/people":
            self.search_people(query)
        elif path == "/api/v2/catalog" and "q" in query:
            self.search_titles(query)
        else:
            super().do_GET()

    def search_people(self, query):
        terms = query.pop("q", [])
        if (not self.authorized() or query != {"limit": ["24"], "media_scope": ["video_with_episodes"]}
                or len(terms) != 1):
            self.reject_people()
            return
        term = terms[0]
        with self.server.state_lock:
            self.server.search_queries.append(term)
        if term == "blocked":
            self.json({"code": "not_found"}, 404)
            return
        if term == "ale":
            self.server.release_search.wait(timeout=8)
            self.json({"items": [{"id": 999, "name": "Stale Search Credit"}]})
            self.server.stale_response.set()
            return
        if term == "alex":
            self.json({"items": [{"id": int(PERSON), "name": "Alex Vale"},
                                 {"id": PERSON, "name": "Duplicate Person"}, {"name": "Missing Identity"}]})
            return
        self.json({"items": []})

    def search_titles(self, query):
        terms = query.pop("q", [])
        if not self.authorized() or query != {"image_size": ["medium"], "limit": ["100"], "type": ["video_with_episodes"]} or len(terms) != 1:
            self.reject_people()
            return
        term = terms[0]
        with self.server.state_lock:
            self.server.title_queries.append(term)
        self.json({"items": [{"content_id": "movie-blocked-title", "type": "movie", "title": "Blocked Search Film"}] if term == "blocked" else [],
                   "page": {"has_more": False}})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8113)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), SearchFixture) as server:
        server.state_lock = threading.Lock()
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        server.people_reads = []
        server.filmography_cursors = []
        server.opened_titles = []
        server.rejections = 0
        server.search_queries = []
        server.title_queries = []
        server.release_search = threading.Event()
        server.stale_response = threading.Event()
        print(f"MOONFIN_SILO_PEOPLE_SEARCH_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
