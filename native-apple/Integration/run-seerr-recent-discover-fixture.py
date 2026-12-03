#!/usr/bin/env python3
"""Serve the two Seerr recent Discover feeds for distinct signed Jellyfin viewers."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit
import json

ROOT = "/Moonfin/Seerr/Api"
USERS = {
    "viewer": {"id": 31, "displayName": "Fixture Viewer", "permissions": 32},
    "reviewer": {"id": 32, "displayName": "Fixture Reviewer", "permissions": 67_108_880},
}
TITLES = {
    4: {"id": 4, "title": "Trending Sample"},
    74: {"id": 74, "title": "New Library Film", "mediaInfo": {"status": 5}},
    85: {"id": 85, "title": "Own Recent Request", "mediaInfo": {"status": 2}},
    87: {"id": 87, "title": "Another Viewer's Request", "mediaInfo": {"status": 2}},
}
REQUESTS = [
    {"id": 54, "type": "movie", "status": 1, "requestedBy": {"id": 99},
     "media": {"id": 511, "tmdbId": 87, "status": 2}},
    {"id": 52, "type": "movie", "status": 1, "requestedBy": USERS["viewer"],
     "media": {"id": 510, "tmdbId": 85, "status": 2}},
]


class Fixture(BaseHTTPRequestHandler):
    def respond(self, value, status=200):
        body = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        if urlsplit(self.path).path != "/Users/AuthenticateByName":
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
        if path == "/System/Info/Public":
            self.respond({"ServerName": "Seerr Recent Discover Fixture"})
            return
        auth = self.headers.get("Authorization", "")
        username = next((name for name in USERS if f'Token="fixture-{name}"' in auth), None)
        if username is None:
            self.respond({}, 401)
            return
        if path == "/Moonfin/Seerr/Status":
            self.respond({"enabled": True, "authenticated": True, "seerrUserId": USERS[username]["id"]})
        elif path == f"/Users/{username}/Items/Latest":
            self.respond([])
        elif path.startswith(("/Items", "/Shows", "/UserItems/Resume",
                              f"/Users/{username}/Items", f"/Users/{username}/Views")):
            self.respond({"Items": [], "TotalRecordCount": 0})
        elif path == ROOT + "/auth/me":
            self.respond(USERS[username])
        elif path == ROOT + "/discover/trending":
            self.respond({"page": 1, "totalPages": 1, "results": [TITLES[4]]})
        elif path == ROOT + "/media":
            if username != "reviewer" or parse_qs(url.query) != {
                    "filter": ["allavailable"], "sort": ["mediaAdded"], "take": ["15"]}:
                self.respond({}, 403)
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
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_SEERR_RECENT_DISCOVER_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
