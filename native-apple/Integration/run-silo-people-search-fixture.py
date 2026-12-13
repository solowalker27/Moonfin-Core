#!/usr/bin/env python3
"""Serve Silo title, people and optional person-initiated Requests searches."""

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
        if self.server.person_requests and path == "/fixture/person-requests":
            with self.server.state_lock:
                self.json({"people": self.server.people_reads, "statusChecks": self.server.requests_status_checks,
                           "queries": self.server.request_queries, "details": self.server.request_details,
                           "rejections": self.server.rejections, "writes": self.server.request_writes})
        elif self.server.person_requests and path.startswith("/api/v2/requests/"):
            self.read_person_requests(path, query)
        elif path == "/fixture/people-search":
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

    def do_POST(self):
        path = urlsplit(self.path).path
        if self.server.person_requests and path == "/fixture/person-requests/revoke":
            with self.server.state_lock:
                self.server.requests_allowed = False
                self.response(204)
        elif self.server.person_requests and (path == "/api/v2/requests" or path.startswith("/api/v2/requests/")):
            with self.server.state_lock:
                self.server.request_writes += 1
                self.json({"code": "unexpected_request_write"}, 422)
        else:
            super().do_POST()

    def read_person_requests(self, path, query):
        if not self.authorized():
            self.reject_people()
            return
        with self.server.state_lock:
            if path == "/api/v2/requests/status" and not query:
                self.server.requests_status_checks.append(self.server.requests_allowed)
                return self.json({"requests_enabled": True, "allowed": self.server.requests_allowed})
            if not self.server.requests_allowed:
                self.server.rejections += 1
                return self.json({"code": "unexpected_request_after_revocation"}, 403)
            titles = [{"media_type": kind, "tmdb_id": 949, "title": "Expedition"}
                      for kind in ("movie", "series")]
            if path == "/api/v2/requests/search" and query == {"q": ["Alex Vale"], "media_type": ["all"], "page": ["1"]}:
                self.server.request_queries.append(query["q"][0])
                return self.json({"page": 1, "total_pages": 1, "results": titles})
            if path == "/api/v2/requests/detail/series/949" and not query:
                self.server.request_details.append("series:949")
                return self.json({**titles[1], "overview": "The exact matching series in Requests."})
            self.server.rejections += 1
            return self.json({"code": "unexpected_person_requests_call"}, 422)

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
            people = [{"id": int(PERSON), "name": "Alex Vale"},
                      {"id": PERSON, "name": "Duplicate Person"}, {"name": "Missing Identity"}]
            if self.server.person_requests:
                people.append({"id": "123005", "name": "Alex Vale"})
            self.json({"items": people})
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
    parser.add_argument("--person-requests", action="store_true")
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
        server.person_requests = args.person_requests
        server.requests_allowed = True
        server.requests_status_checks = []
        server.request_queries = []
        server.request_details = []
        server.request_writes = 0
        server.release_search = threading.Event()
        server.stale_response = threading.Event()
        print(f"MOONFIN_SILO_PEOPLE_SEARCH_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
