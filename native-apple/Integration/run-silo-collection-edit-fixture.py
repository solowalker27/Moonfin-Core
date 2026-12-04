#!/usr/bin/env python3
"""Verify Silo title collection writes and authorized read-back."""
import argparse
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
COLLECTIONS = "/api/v2/collections"
TITLE = BASE["TITLE"]
PROFILE = "fixture-family"


def card(identifier, name, kind="manual", creator=PROFILE, count=0):
    return {"id": identifier, "name": name, "collection_type": kind,
            "creator_profile_id": creator, "item_count": count}


class CollectionEditFixture(BASE["Fixture"]):
    def authorized(self):
        return self.has_profile() and self.headers.get("X-Profile-Id") == PROFILE

    def reject(self):
        with self.server.state_lock:
            self.server.unexpected += 1
        self.json({"code": "incorrect_collection_scope"}, 403)

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if route.path == "/fixture/collection-edit":
            with self.server.state_lock:
                self.json({"writes": self.server.writes, "readBack": self.server.read_back,
                           "unexpected": self.server.unexpected})
        elif route.path == COLLECTIONS:
            if not self.authorized() or query not in ({}, {"contains_item": [TITLE["content_id"]]}):
                self.reject()
                return
            with self.server.state_lock:
                cards = [card("owned-open", "Weekend Movies", count=len(self.server.members["owned-open"])),
                         card("owned-locked", "Locked by Server"),
                         card("smart", "Smart Picks", kind="smart"),
                         card("imported", "Imported Picks", kind="mdblist"),
                         card("shared", "Shared Picks", creator="fixture-open")]
                if self.server.created:
                    cards.append(card("created", self.server.created, count=len(self.server.members["created"])))
                if query:
                    for entry in cards:
                        entry["contains"] = TITLE in self.server.members.get(entry["id"], [])
                self.json({"items": cards, "groups": []})
        elif route.path == "/api/v2/library/1/collections":
            self.reject()
        elif route.path == "/api/v2/catalog" and "collection_id" in query:
            selected = query.get("collection_id", [None])[0]
            if (not self.authorized() or selected not in self.server.members
                    or query != {"source": ["user_collection"], "collection_id": [selected],
                                 "image_size": ["medium"], "limit": ["100"]}):
                self.reject()
                return
            with self.server.state_lock:
                self.server.read_back.append(selected)
                self.json({"items": self.server.members[selected], "page": {"has_more": False}})
        else:
            super().do_GET()

    def do_POST(self):
        if self.path != COLLECTIONS:
            super().do_POST()
            return
        body = self.body()
        if not self.authorized() or body != {"name": "Rainy Night", "collection_type": "manual"}:
            self.reject()
            return
        with self.server.state_lock:
            self.server.writes.append({"method": "POST", "collection": "created", "status": 201})
            if not self.server.created:
                self.server.created = body["name"]
                self.json(card("created", body["name"]), 201)
            else:
                self.server.unexpected += 1
                self.json({"code": "duplicate_create"}, 409)

    def do_PUT(self):
        body = self.body()
        route = urlsplit(self.path)
        pieces = route.path.split("/")
        if (not self.authorized() or route.query or len(pieces) != 7 or not route.path.startswith(COLLECTIONS + "/")
                or pieces[5] != "items" or pieces[6] != TITLE["content_id"] or body != {"position": 0}):
            self.reject()
            return
        selected = pieces[4]
        if selected not in ("owned-open", "owned-locked", "created") or (selected == "created" and not self.server.created):
            self.reject()
            return
        status = 409 if selected == "owned-locked" else 204
        with self.server.state_lock:
            self.server.writes.append({"method": "PUT", "collection": selected, "status": status})
            if status == 204:
                self.server.members[selected] = [TITLE]
                self.response(204)
            else:
                self.json({"code": "collection_not_manual"}, status)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8116)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), CollectionEditFixture) as server:
        server.state_lock = threading.Lock()
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        server.created = None
        server.members = {"owned-open": [], "created": []}
        server.writes = []
        server.read_back = []
        server.unexpected = 0
        print(f"MOONFIN_SILO_COLLECTION_EDIT_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
