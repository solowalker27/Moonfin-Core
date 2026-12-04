#!/usr/bin/env python3
"""Serve authorized Silo More Like This rows and independent title details."""

import argparse
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
ORIGINAL = "movie-fixture"
MOVIE = {"content_id": "movie-recommended-detail", "type": "movie", "title": "Related Feature", "year": 2025,
         "overview": "The recommended feature has its own authorized detail.",
         "versions": [{"file_id": "related-feature-file", "resolution": "720p"}]}
SERIES = {"content_id": "series-recommended-detail", "type": "series", "title": "Related Series", "year": 2023,
          "overview": "The recommended series still loads without more recommendations."}


class SimilarFixture(BASE["Fixture"]):
    def authorized(self):
        return self.has_profile() and self.headers.get("X-Profile-Id") == "fixture-family"

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        path = route.path
        if path == "/fixture/similar":
            with self.server.state_lock:
                self.json({"requests": self.server.similar_requests, "opened": self.server.opened,
                           "rejections": self.server.rejections})
        elif path.startswith("/api/v2/recommendations/similar/"):
            self.recommend(path.rsplit("/", 1)[-1], query)
        elif path in (f"/api/v2/catalog/items/{MOVIE['content_id']}", f"/api/v2/catalog/items/{SERIES['content_id']}"):
            if not self.authorized() or query != {"image_size": ["large"]}:
                self.reject()
                return
            title = MOVIE if path.endswith(MOVIE["content_id"]) else SERIES
            with self.server.state_lock:
                self.server.opened.append(title["content_id"])
            self.json(title)
        elif path == f"/api/v2/catalog/series/{SERIES['content_id']}/seasons" and self.authorized():
            self.json({"items": []})
        else:
            super().do_GET()

    def reject(self):
        with self.server.state_lock:
            self.server.rejections += 1
        self.json({"code": "recommendations_access_denied"}, 403)

    def recommend(self, identifier, query):
        known = (ORIGINAL, MOVIE["content_id"], SERIES["content_id"])
        if not self.authorized() or identifier not in known or query != {"limit": ["20"]}:
            self.reject()
            return
        with self.server.state_lock:
            self.server.similar_requests.append(identifier)
        if identifier == MOVIE["content_id"]:
            self.json({"code": "recommendations_unavailable"}, 404)
        elif identifier == SERIES["content_id"]:
            self.json({"items": []})
        else:
            self.json({"items": [
                {"content_id": ORIGINAL, "type": "movie", "title": "Self Recommendation"},
                {"content_id": "audiobook-fixture", "type": "audiobook", "title": "Unsupported Book"},
                MOVIE, {**MOVIE, "title": "Duplicate Feature"}, "bad row", SERIES,
            ]})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8114)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), SimilarFixture) as server:
        server.state_lock = threading.Lock()
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        server.similar_requests = []
        server.opened = []
        server.rejections = 0
        print(f"MOONFIN_SILO_SIMILAR_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
