#!/usr/bin/env python3
"""Exercise signed, scoped Silo collection removals without a real server."""
import argparse
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
COLLECTIONS = "/api/v2/collections"
TARGET = BASE["TITLE"]
SURVIVOR = {**TARGET, "content_id": "movie-kept", "title": "Keep This Film"}
PROFILE = "fixture-family"


def card(identifier, name, count, creator=PROFILE):
    return {"id": identifier, "name": name, "collection_type": "manual",
            "creator_profile_id": creator, "item_count": count}


class CollectionRemovalFixture(BASE["Fixture"]):
    def authorized(self):
        return self.has_profile() and self.headers.get("X-Profile-Id") == PROFILE

    def reject(self):
        with self.server.state_lock:
            self.server.unexpected += 1
        self.json({"code": "incorrect_collection_scope"}, 403)

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if route.path == "/fixture/collection-removal":
            with self.server.state_lock:
                self.json({"writes": self.server.writes, "pages": self.server.pages,
                           "unexpected": self.server.unexpected})
        elif (route.path == COLLECTIONS and self.authorized()
              and query == {"contains_item": [TARGET["content_id"]]}):
            self.json({"items": []})
        elif route.path == COLLECTIONS:
            if not self.authorized() or query:
                self.reject()
                return
            with self.server.state_lock:
                self.json({"items": [card("owned", "Weekend Films", 1 if self.server.removed else 2),
                                     card("shared", "Shared Films", 1, "fixture-open")]})
        elif route.path == "/api/v2/library/1/collections":
            if not self.authorized() or query:
                self.reject()
                return
            self.json({"library_id": "1", "collections": [card("owned", "Studio Films", 1)]})
        elif route.path == "/api/v2/catalog" and "collection_id" in query:
            self.members(query)
        else:
            super().do_GET()

    def members(self, query):
        source = query.get("source", [None])[0]
        selected = query.get("collection_id", [None])[0]
        cursor = query.pop("cursor", [])
        expected = {"source": [source], "collection_id": [selected], "image_size": ["medium"], "limit": ["100"]}
        if source == "library_collection":
            expected["library_id"] = ["1"]
        combination = (source, selected)
        valid = {("library_collection", "owned"), ("user_collection", "owned"), ("user_collection", "shared")}
        if (not self.authorized() or combination not in valid or query != expected
                or cursor not in ([], ["second"]) or (cursor and combination != ("user_collection", "owned"))):
            self.reject()
            return
        with self.server.state_lock:
            self.server.pages.append({"source": source, "collection": selected, "cursor": cursor[0] if cursor else None})
            if combination != ("user_collection", "owned"):
                self.json({"items": [TARGET], "page": {"has_more": False}})
            elif self.server.removed or cursor:
                self.json({"items": [SURVIVOR], "page": {"has_more": False}})
            else:
                self.json({"items": [TARGET], "page": {"has_more": True, "next_cursor": "second"}})

    def do_DELETE(self):
        route = urlsplit(self.path)
        expected = f"{COLLECTIONS}/owned/items/{TARGET['content_id']}"
        if not self.authorized() or route.path != expected or route.query or self.body():
            self.reject()
            return
        with self.server.state_lock:
            if not self.server.writes:
                self.server.writes.append({"collection": "owned", "title": TARGET["content_id"], "status": 409})
                self.json({"code": "collection_not_manual"}, 409)
            elif self.server.removed:
                self.server.unexpected += 1
                self.json({"code": "repeated_remove"}, 409)
            else:
                self.server.removed = True
                self.server.writes.append({"collection": "owned", "title": TARGET["content_id"], "status": 204})
                self.response(204)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8117)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), CollectionRemovalFixture) as server:
        server.state_lock = threading.Lock()
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        server.removed = False
        server.pages = []
        server.writes = []
        server.unexpected = 0
        print(f"MOONFIN_SILO_COLLECTION_REMOVAL_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
