#!/usr/bin/env python3
"""Exercise Silo's optional Home shelf with profile and library collection scopes."""
import argparse
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
PERSONAL = {"content_id": "movie-home-personal", "type": "movie", "title": "Personal Shelf Film",
            "overview": "The Home shelf used the personal collection scope."}
CURATED = {"content_id": "movie-home-curated", "type": "movie", "title": "Curated Shelf Film",
           "overview": "The Home shelf kept the curated library scope."}
IDENTIFIER = "same-home-id"


class HomeCollectionsFixture(BASE["Fixture"]):
    def authorized(self):
        return self.has_profile() and self.headers.get("X-Profile-Id") == "fixture-family"

    def reject(self):
        with self.server.state_lock:
            self.server.unexpected += 1
        self.json({"code": "incorrect_collection_scope"}, 403)

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        path = route.path
        if path == "/fixture/home-collections":
            with self.server.state_lock:
                self.json({"collections": self.server.collection_reads, "members": self.server.member_reads,
                           "unexpected": self.server.unexpected})
        elif path == "/api/v2/user/libraries" and self.authorized():
            self.json({"items": [{"id": identifier, "name": name, "type": "movies"} for identifier, name
                                in [(1, "Movies"), (2, "Unavailable Library"), (3, "Hidden Library")]]})
        elif path == "/api/v2/settings/values/effective" and self.authorized():
            self.json({"items": [{"key": "ui.library_order", "value": [2, 3, 1]},
                                 {"key": "ui.disabled_library_ids", "value": [3]}]})
        elif (path == "/api/v2/collections" and self.authorized()
              and query in ({"contains_item": [PERSONAL["content_id"]]}, {"contains_item": [CURATED["content_id"]]})):
            self.json({"items": []})
        elif path == "/api/v2/collections" or path.startswith("/api/v2/library/") and path.endswith("/collections"):
            if not self.authorized() or query:
                self.reject()
                return
            with self.server.state_lock:
                self.server.collection_reads.append(path)
            if path == "/api/v2/collections":
                self.json({"items": [{"id": IDENTIFIER, "name": "Personal Home Collection", "item_count": 1}]})
            elif path == "/api/v2/library/1/collections":
                self.json({"library_id": 1, "collections": [{"id": IDENTIFIER, "title": "Curated Home Collection",
                                                            "item_count": 1}]})
            elif path == "/api/v2/library/2/collections":
                self.json({"code": "collection_source_unavailable"}, 503)
            else:
                self.reject()
        elif path == "/api/v2/catalog" and "collection_id" in query:
            source = query.get("source", [None])[0]
            expected = {"source": [source], "collection_id": [IDENTIFIER], "image_size": ["medium"], "limit": ["100"]}
            if source == "library_collection":
                expected["library_id"] = ["1"]
            if not self.authorized() or source not in ("library_collection", "user_collection") or query != expected:
                self.reject()
                return
            with self.server.state_lock:
                self.server.member_reads.append(source)
            card = PERSONAL if source == "user_collection" else CURATED
            self.json({"items": [card], "page": {"has_more": False}})
        elif path in (f"/api/v2/catalog/items/{PERSONAL['content_id']}", f"/api/v2/catalog/items/{CURATED['content_id']}"):
            if not self.authorized() or query != {"image_size": ["large"]}:
                self.reject()
                return
            self.json(PERSONAL if path.endswith(PERSONAL["content_id"]) else CURATED)
        else:
            super().do_GET()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8118)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), HomeCollectionsFixture) as server:
        server.state_lock = threading.Lock()
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        server.collection_reads = []
        server.member_reads = []
        server.unexpected = 0
        print(f"MOONFIN_SILO_HOME_COLLECTIONS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
