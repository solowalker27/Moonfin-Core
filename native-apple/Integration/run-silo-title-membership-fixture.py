#!/usr/bin/env python3
"""Verify authenticated Silo collection membership from a native title."""
import argparse
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
TITLE = BASE["TITLE"]
SIBLING = {**TITLE, "content_id": "movie-membership-sibling", "title": "Another Club Film",
           "overview": "The title membership link used the authorized personal collection."}
UNAVAILABLE = {**TITLE, "content_id": "movie-membership-unavailable", "title": "Membership Unavailable",
               "overview": "The details remain available when Silo cannot check memberships."}
PROFILE = "fixture-family"


class MembershipFixture(BASE["Fixture"]):
    def authorized(self):
        return self.has_profile() and self.headers.get("X-Profile-Id") == PROFILE

    def reject(self):
        with self.server.state_lock:
            self.server.unexpected += 1
        self.json({"code": "incorrect_membership_scope"}, 403)

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        path = route.path
        if path == "/fixture/title-memberships":
            with self.server.state_lock:
                self.json({"lookups": self.server.lookups, "members": self.server.members,
                           "unexpected": self.server.unexpected})
        elif path == "/api/v2/collections":
            title = query.get("contains_item", [None])[0]
            if (not self.authorized() or query != {"contains_item": [title]}
                    or title not in (TITLE["content_id"], SIBLING["content_id"], UNAVAILABLE["content_id"])):
                self.reject()
                return
            status = 503 if title == UNAVAILABLE["content_id"] else 200
            with self.server.state_lock:
                self.server.lookups.append({"title": title, "status": status})
            if status == 503:
                self.json({"code": "collections_unavailable"}, status)
            elif title == SIBLING["content_id"]:
                self.json({"items": [{"id": "unchecked", "name": "Other Collection", "contains": False}]})
            else:
                owned = {"id": "movie-club", "name": "Movie Club", "item_count": 2,
                         "creator_profile_id": PROFILE, "contains": True}
                self.json({"items": [
                    "invalid",
                    {"id": "movie-club", "name": "Foreign Duplicate", "creator_profile_id": "fixture-open", "contains": True},
                    owned,
                    owned,
                    {"id": "legacy-list", "name": "Older Personal Collection", "contains": True},
                    {"id": "missing-check", "name": "Missing Membership"},
                    {"id": "false-check", "name": "False Membership", "contains": False},
                    {"id": "string-check", "name": "Inexact Membership", "contains": "true"},
                    {"id": "foreign-owner", "name": "Foreign Collection", "creator_profile_id": "fixture-open", "contains": True},
                    {"id": "foreign-library", "name": "Curated Collection", "library_id": 1, "contains": True},
                ]})
        elif path.startswith("/api/v2/library/") and path.endswith("/collections"):
            self.reject()
        elif path == "/api/v2/catalog":
            if not self.authorized():
                self.reject()
                return
            if "collection_id" in query:
                if query != {"collection_id": ["movie-club"], "source": ["user_collection"],
                             "image_size": ["medium"], "limit": ["100"]}:
                    self.reject()
                    return
                with self.server.state_lock:
                    self.server.members.append("movie-club")
                self.json({"items": [TITLE, SIBLING], "page": {"has_more": False}})
            else:
                self.json({"items": [TITLE, UNAVAILABLE], "page": {"has_more": False}})
        elif path in (f"/api/v2/catalog/items/{SIBLING['content_id']}", f"/api/v2/catalog/items/{UNAVAILABLE['content_id']}"):
            if not self.authorized() or query != {"image_size": ["large"]}:
                self.reject()
                return
            card = SIBLING if path.endswith(SIBLING["content_id"]) else UNAVAILABLE
            self.json(card)
        else:
            super().do_GET()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8119)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), MembershipFixture) as server:
        server.state_lock = threading.Lock()
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        server.lookups = []
        server.members = []
        server.unexpected = 0
        print(f"MOONFIN_SILO_TITLE_MEMBERSHIP_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
