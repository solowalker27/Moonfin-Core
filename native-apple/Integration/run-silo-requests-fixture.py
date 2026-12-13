#!/usr/bin/env python3
"""Serve the authenticated, read-only Silo Requests search and detail contract."""

import argparse
import runpy
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Lock
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
MOVIE = {"media_type": "movie", "tmdb_id": 949, "title": "Heat", "year": 1995}
SERIES = {"media_type": "series", "tmdb_id": 949, "title": "Heat: The Series",
          "request": {"state": "pending"}, "overview": "Details of the exact series."}
OWNED = {"media_type": "movie", "tmdb_id": 312, "title": "Owned Heat", "library_content_id": "movie-owned"}


class RequestsFixture(BASE["Fixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/fixture/requests":
            with self.server.requests_lock:
                return self.json(self.server.requests_state)
        if not route.path.startswith("/api/v2/requests/"):
            return super().do_GET()
        with self.server.requests_lock:
            return self.handle_requests_read(route)

    def handle_requests_read(self, route):
        state = self.server.requests_state
        if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
            state["rejections"] += 1
            return self.json({"code": "permission_denied"}, 403)
        query = parse_qs(route.query)
        if route.path == "/api/v2/requests/status" and not query:
            state["statusChecks"] += 1
            return self.json({"state": "enabled", "requests_enabled": True, "allowed": self.server.requests_allowed})
        if not self.server.requests_allowed:
            state["rejections"] += 1
            return self.json({"code": "permission_denied"}, 403)
        if route.path == "/api/v2/requests/search":
            if query == {"q": ["Heat & Smoke"], "media_type": ["all"], "page": ["1"]}:
                state["searchPages"].append(1)
                return self.json({"page": 1, "total_pages": 2, "results": [MOVIE, SERIES, OWNED]})
            if query == {"q": ["Heat & Smoke"], "media_type": ["all"], "page": ["2"]}:
                state["searchPages"].append(2)
                return self.json({"page": 2, "total_pages": 2, "results": [
                    MOVIE, {"media_type": "movie", "tmdb_id": 71, "title": "Other Heat"},
                ]})
        if route.path == "/api/v2/requests/detail/series/949" and not query:
            state["details"].append("series:949")
            return self.json(SERIES)
        state["rejections"] += 1
        return self.json({"code": "unexpected_requests_call"}, 422)

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/fixture/deny-requests":
            with self.server.requests_lock:
                self.server.requests_allowed = False
                return self.response(204, b"", "text/plain")
        if path.startswith("/api/v2/requests/"):
            with self.server.requests_lock:
                self.server.requests_state["writes"] += 1
            return self.json({"code": "unexpected_requests_write"}, 422)
        return super().do_POST()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), RequestsFixture) as server:
        server.requests_lock = Lock()
        server.requests_allowed = True
        server.requests_state = dict(statusChecks=0, searchPages=[], details=[], rejections=0, writes=0)
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        print(f"MOONFIN_SILO_REQUESTS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
