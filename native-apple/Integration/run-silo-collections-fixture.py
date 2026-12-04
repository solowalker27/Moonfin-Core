#!/usr/bin/env python3
"""Serve scoped personal and library Silo collections with distinct members."""

import argparse
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
COLLECTION = "same-collection"
FIRST = {"content_id": "movie-personal-first", "type": "movie", "title": "Personal First Film"}
SECOND = {"content_id": "movie-personal-next", "type": "movie", "title": "Personal Paged Film",
          "overview": "A personal collection member opens its authorized title detail.",
          "versions": [{"file_id": "personal-member-file"}]}
LIBRARY = {"content_id": "movie-library-first", "type": "movie", "title": "Curated Library Film",
           "overview": "This curated collection member belongs to the selected library.",
           "versions": [{"file_id": "library-member-file"}]}


class CollectionsFixture(BASE["Fixture"]):
    def authorized(self):
        return self.has_profile() and self.headers.get("X-Profile-Id") == "fixture-family"

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        path = route.path
        if path == "/fixture/collections":
            with self.server.state_lock:
                self.json({"lists": self.server.collection_lists, "pages": self.server.collection_pages,
                           "opened": self.server.opened_titles, "rejections": self.server.rejections})
        elif (path == "/api/v2/collections" and self.authorized()
              and query in ({"contains_item": [SECOND["content_id"]]}, {"contains_item": [LIBRARY["content_id"]]})):
            self.json({"items": []})
        elif path in ("/api/v2/collections", "/api/v2/library/1/collections"):
            self.collections(path, query)
        elif path == "/api/v2/catalog" and "collection_id" in query:
            self.members(query)
        elif path in (f"/api/v2/catalog/items/{SECOND['content_id']}", f"/api/v2/catalog/items/{LIBRARY['content_id']}"):
            if not self.authorized() or query != {"image_size": ["large"]}:
                self.reject()
                return
            item = SECOND if path.endswith(SECOND["content_id"]) else LIBRARY
            with self.server.state_lock:
                self.server.opened_titles.append(item["content_id"])
            self.json(item)
        else:
            super().do_GET()

    def reject(self):
        with self.server.state_lock:
            self.server.rejections += 1
        self.json({"code": "collection_access_denied"}, 403)

    def collections(self, path, query):
        if not self.authorized() or query:
            self.reject()
            return
        scope = "personal" if path == "/api/v2/collections" else "library"
        with self.server.state_lock:
            self.server.collection_lists.append(scope)
        if scope == "personal":
            self.json({"items": [{"id": COLLECTION, "name": "Weekend Films", "item_count": 2,
                                  "description": "A personal list for the household profile."}], "groups": []})
        else:
            self.json({"library_id": "1", "collections": [{"id": COLLECTION, "title": "Studio Collection", "item_count": 1,
                       "description": "A collection curated for this library."}], "groups": []})

    def members(self, query):
        source = query.get("source", [None])[0]
        cursor = query.pop("cursor", None)
        expected = {"source": [source], "collection_id": [COLLECTION], "image_size": ["medium"], "limit": ["100"]}
        if source == "library_collection":
            expected["library_id"] = ["1"]
        if (not self.authorized() or source not in ("user_collection", "library_collection") or query != expected
                or cursor not in (None, ["personal-next"]) or (source == "library_collection" and cursor)):
            self.reject()
            return
        with self.server.state_lock:
            self.server.collection_pages.append({"source": source, "id": COLLECTION,
                                                 "library": query.get("library_id", [None])[0], "cursor": cursor[0] if cursor else None})
        if source == "library_collection":
            self.json({"items": [LIBRARY], "page": {"has_more": False}})
        elif cursor is None:
            self.json({"items": [FIRST], "page": {"has_more": True, "next_cursor": "personal-next"}})
        else:
            self.json({"items": [FIRST, SECOND], "page": {"has_more": True, "next_cursor": "personal-next"}})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8115)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), CollectionsFixture) as server:
        server.state_lock = threading.Lock()
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        server.collection_lists = []
        server.collection_pages = []
        server.opened_titles = []
        server.rejections = 0
        print(f"MOONFIN_SILO_COLLECTIONS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
