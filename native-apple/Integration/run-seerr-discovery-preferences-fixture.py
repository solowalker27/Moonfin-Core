#!/usr/bin/env python3
"""Serve the same Seerr feeds to two signed profiles with different local preferences."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit
import json

ROOT = "/Moonfin/Seerr/Api"
USERS = {"alpha": 31, "beta": 32}
TITLES = [
    {"id": 41, "mediaType": "movie", "title": "Sussex History", "overview": "A period documentary"},
    {"id": 42, "mediaType": "movie", "title": "Provider Flagged Title", "adult": True},
    {"id": 43, "mediaType": "movie", "title": "In Winter", "overview": "An affair in the countryside"},
    {"id": 44, "mediaType": "movie", "title": "Blocked Title", "mediaInfo": {"status": 6}},
]


class Fixture(BaseHTTPRequestHandler):
    def respond(self, payload, status=200):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        if urlsplit(self.path).path != "/Users/AuthenticateByName":
            self.respond({}, 404)
            return
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        username = payload.get("Username")
        if username not in USERS or payload != {"Username": username, "Pw": ""}:
            self.respond({}, 401)
            return
        self.respond({"User": {"Id": username, "Name": f"Fixture {username.title()}"},
                      "AccessToken": f"fixture-{username}"})

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        if path == "/System/Info/Public":
            self.respond({"ServerName": "Seerr Discover Preferences Fixture"})
            return
        auth = self.headers.get("Authorization", "")
        username = next((name for name in USERS if f'Token="fixture-{name}"' in auth), None)
        if username is None:
            self.respond({}, 401)
            return
        if path == "/Moonfin/Seerr/Status":
            self.respond({"enabled": True, "authenticated": True, "seerrUserId": USERS[username]})
        elif path == f"/Users/{username}/Items/Latest":
            self.respond([])
        elif path.startswith(("/Items", "/Shows", "/UserItems/Resume",
                              f"/Users/{username}/Items", f"/Users/{username}/Views")):
            self.respond({"Items": [], "TotalRecordCount": 0})
        elif path == ROOT + "/auth/me":
            self.respond({"id": USERS[username], "displayName": f"Fixture {username.title()}", "permissions": 32})
        elif path == ROOT + "/settings/discover":
            self.respond([{"id": 8, "type": 14, "title": "Fixture Picks", "data": "35", "enabled": True}])
        elif path == ROOT + "/discover/trending" or (
            path == ROOT + "/discover/movies" and parse_qs(url.query).get("genre") == ["35"]
        ):
            self.respond({"page": 1, "totalPages": 1, "results": TITLES})
        else:
            self.respond({}, 404)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_SEERR_DISCOVERY_PREFERENCES_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
