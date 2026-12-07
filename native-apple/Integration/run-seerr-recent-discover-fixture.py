#!/usr/bin/env python3
"""Serve the two Seerr recent Discover feeds for distinct signed Jellyfin viewers."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Event, Lock
from urllib.parse import parse_qs, urlsplit
import json

ROOT = "/Moonfin/Seerr/Api"
USERS = {
    "viewer": {"id": 31, "displayName": "Fixture Viewer", "permissions": 32},
    "reviewer": {"id": 32, "displayName": "Fixture Reviewer", "permissions": 67_108_880},
}
TITLES = {
    4: {"id": 4, "title": "Trending Sample"},
    64: {"id": 64, "title": "Adult Trending Result", "adult": True},
    65: {"id": 65, "title": "Available Trending Result", "mediaInfo": {"status": 5}},
    90: {"id": 90, "title": "Exact Watchlist Movie Details"},
    74: {"id": 74, "title": "New Library Film", "mediaInfo": {"status": 5}},
    85: {"id": 85, "title": "Own Recent Request", "mediaInfo": {"status": 2}},
    87: {"id": 87, "title": "Another Viewer's Request", "mediaInfo": {"status": 2}},
}
EXPANDED_SHELVES = {
    "/discover/movies": [
        {"id": 934, "title": "Popular Exact Movie"},
        {"id": 934, "title": "Duplicate Popular Movie"},
        {"id": 935, "mediaType": "tv", "name": "Wrong Kind Popular Series"},
        {"id": 936, "title": "Already Available Movie", "mediaInfo": {"status": 5}},
        {"id": 937, "title": "Partially Available Movie", "mediaInfo": {"status": 4}},
        {"id": 938, "title": "Adult Popular Movie", "adult": True},
        {"id": 939, "title": "Blocked Popular Movie", "mediaInfo": {"status": 6}},
    ],
    "/discover/tv": [{"id": 934, "name": "Popular Exact Series"}],
    "/discover/movies/upcoming": [{"id": 941, "title": "Upcoming Exact Movie"}],
    "/discover/tv/upcoming": [{"id": 942, "name": "Upcoming Exact Series"}],
}

REQUESTS = [
    {"id": 54, "type": "movie", "status": 1, "requestedBy": {"id": 99},
     "media": {"id": 511, "tmdbId": 87, "status": 2}},
    {"id": 52, "type": "movie", "status": 1, "requestedBy": USERS["viewer"],
     "media": {"id": 510, "tmdbId": 85, "status": 2}},
]


class Fixture(BaseHTTPRequestHandler):
    discover_shelves = False
    expanded_shelves = False
    hold_watchlist = Event()
    watchlist_held = Event()
    watchlist_released = Event()
    state_lock = Lock()
    reads = []
    mutations = []

    def observe(self, username, path, query):
        with self.state_lock:
            self.reads.append({"user": username, "path": path, "requestedBy": query.get("requestedBy", [None])[0]})

    def do_DELETE(self):
        if self.discover_shelves:
            with self.state_lock:
                self.mutations.append(f"DELETE {urlsplit(self.path).path}")
        self.respond({}, 404)

    def respond(self, value, status=200):
        body = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        if urlsplit(self.path).path != "/Users/AuthenticateByName":
            if self.discover_shelves:
                with self.state_lock:
                    self.mutations.append(f"POST {urlsplit(self.path).path}")
            self.respond({}, 404)
            return
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        username = payload.get("Username")
        if username not in USERS or payload != {"Username": username, "Pw": ""}:
            self.respond({}, 401)
            return
        self.respond({"User": {"Id": username, "Name": USERS[username]["displayName"]},
                      "AccessToken": f"fixture-{username}"})

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        if self.discover_shelves and path.startswith("/shelf-fixture/"):
            choice = path.rsplit("/", 1)[-1]
            if choice == "state":
                with self.state_lock:
                    self.respond({"reads": self.reads, "mutations": self.mutations, "held": self.watchlist_held.is_set()})
            elif choice == "hold":
                self.hold_watchlist.set()
                self.respond({"holding": True})
            elif choice == "release":
                self.watchlist_released.set()
                self.respond({"released": True})
            else:
                self.respond({}, 404)
            return
        if path == "/System/Info/Public":
            self.respond({"ServerName": "Seerr Recent Discover Fixture"})
            return
        auth = self.headers.get("Authorization", "")
        username = next((name for name in USERS if f'Token="fixture-{name}"' in auth), None)
        if username is None:
            self.respond({}, 401)
            return
        if self.discover_shelves and path.startswith(ROOT + "/"):
            self.observe(username, path.removeprefix(ROOT), parse_qs(url.query))
        if path == "/Moonfin/Seerr/Status":
            self.respond({"enabled": True, "authenticated": True, "seerrUserId": USERS[username]["id"]})
        elif path == f"/Users/{username}/Items/Latest":
            self.respond([])
        elif path.startswith(("/Items", "/Shows", "/UserItems/Resume",
                              f"/Users/{username}/Items", f"/Users/{username}/Views")):
            self.respond({"Items": [], "TotalRecordCount": 0})
        elif path == ROOT + "/auth/me":
            self.respond(USERS[username])
        elif self.expanded_shelves and path.removeprefix(ROOT) in EXPANDED_SHELVES:
            if parse_qs(url.query) != {"page": ["1"]}:
                self.respond({}, 422)
                return
            self.respond({"page": 1, "totalPages": 1, "results": EXPANDED_SHELVES[path.removeprefix(ROOT)]})
        elif self.expanded_shelves and path == ROOT + "/movie/934":
            self.respond({"id": 934, "title": "Exact Popular Movie Details"})
        elif self.expanded_shelves and path == ROOT + "/tv/934":
            self.respond({"id": 934, "name": "Exact Popular Series Details"})
        elif path == ROOT + "/discover/trending":
            entries = [TITLES[key] for key in ((4, 64, 65) if self.discover_shelves else (4,))]
            self.respond({"page": 1, "totalPages": 1, "results": entries})
        elif self.discover_shelves and path == ROOT + "/discover/watchlist":
            if parse_qs(url.query) != {"page": ["1"]}:
                self.respond({}, 422)
                return
            if username == "reviewer" and self.hold_watchlist.is_set():
                self.watchlist_held.set()
                self.watchlist_released.wait(timeout=90)
            identifier, title = ((90, "Reviewer Watchlist Card") if username == "reviewer"
                                 else (91, "Viewer Watchlist Card"))
            try:
                self.respond({"page": 1, "totalPages": 1, "results": [
                    {"tmdbId": identifier, "title": title, "mediaType": "movie"},
                ]})
            except (BrokenPipeError, ConnectionResetError):
                pass
        elif path == ROOT + "/media":
            if username != "reviewer" or parse_qs(url.query) != {
                    "filter": ["allavailable"], "sort": ["mediaAdded"], "take": ["15"]}:
                self.respond({}, 403)
                return
            if self.discover_shelves:
                with self.state_lock:
                    count = sum(entry["path"] == "/media" for entry in self.reads)
                if count == 1:
                    self.respond({}, 503)
                    return
            self.respond({"results": [
                {"id": 501, "tmdbId": 74, "mediaType": "movie", "status": 5},
                {"id": 502, "tmdbId": 81, "mediaType": "tv", "name": "Fallback Library Series", "status": 4},
            ]})
        elif path == ROOT + "/request":
            expected = {"skip": ["0"], "take": ["15"]}
            if username == "viewer":
                expected["requestedBy"] = ["31"]
            if parse_qs(url.query) != expected:
                self.respond({}, 403)
                return
            self.respond({"results": REQUESTS})
        elif path.startswith(ROOT + "/movie/") and path.rsplit("/", 1)[-1].isdigit():
            title = TITLES.get(int(path.rsplit("/", 1)[-1]))
            self.respond(title or {}, 200 if title else 404)
        elif path.endswith(("/recommendations", "/similar")):
            self.respond({"page": 1, "totalPages": 1, "results": []})
        else:
            self.respond({}, 404)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--discover-shelves", action="store_true")
    parser.add_argument("--popular-upcoming-shelves", action="store_true")
    args = parser.parse_args()
    Fixture.discover_shelves = args.discover_shelves or args.popular_upcoming_shelves
    Fixture.expanded_shelves = args.popular_upcoming_shelves
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_SEERR_RECENT_DISCOVER_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
