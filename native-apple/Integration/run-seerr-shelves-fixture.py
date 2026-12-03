#!/usr/bin/env python3
"""Serve a Jellyfin and Moonbase Seerr managed shelves fixture on loopback."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit
import json

ROOT = "/Moonfin/Seerr/Api"
SHELVES = [
    {"id": 14, "type": 13, "title": "Winter Movies", "data": "207317"},
    {"id": 20, "type": 20, "title": "Disabled Shelf", "data": "US,8", "enabled": False},
    {"id": 5, "type": 4, "isBuiltIn": True, "title": "Duplicate Trending"},
]
MOVIE = {"id": 83, "title": "Winter Lights"}
SERIES = {"id": 84, "name": "Midnight Series"}



class Fixture(BaseHTTPRequestHandler):
    def send(self, value, status=200):
        payload = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_POST(self):
        if urlsplit(self.path).path == "/Users/AuthenticateByName":
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if body == {"Username": "viewer", "Pw": ""}:
                self.send({"User": {"Id": "viewer", "Name": "Fixture Viewer"}, "AccessToken": "fixture-token"})
            else:
                self.send({}, 401)
        else:
            self.send({}, 404)

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        if path == "/System/Info/Public":
            self.send({"ServerName": "Seerr Shelves Fixture"})
            return
        if 'Token="fixture-token"' not in self.headers.get("Authorization", ""):
            self.send({}, 401)
            return
        if path == "/Moonfin/Seerr/Status":
            self.send({"enabled": True, "authenticated": True, "seerrUserId": 42})
            return
        if path == "/Users/viewer/Items/Latest":
            self.send([])
            return
        if path.startswith(("/Items", "/Shows", "/UserItems/Resume", "/Users/viewer/Items", "/Users/viewer/Views")):
            self.send({"Items": [], "TotalRecordCount": 0})
            return
        route = path.removeprefix(ROOT)
        page = int(parse_qs(url.query).get("page", ["1"])[0])
        if route == "/auth/me":
            self.send({"id": 42, "displayName": "Viewer", "permissions": 0,
                       "settings": {"streamingRegion": "CA"}})
        elif route == "/discover/trending":
            self.send({"page": 1, "totalPages": 1, "results": [{"id": 42, "title": "Trending Fixture"}]})
        elif route == "/settings/discover":
            self.send(SHELVES)
        elif route == "/discover/movies" and parse_qs(url.query).get("keywords") == ["207317"]:
            results = [MOVIE] if page == 1 else [SERIES, {"id": 85, "title": "Blocklisted title", "mediaInfo": {"status": 6}}]
            self.send({"page": page, "totalPages": 2, "results": results})
        else:
            self.send({"unknown": route}, 404)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_SEERR_SHELVES_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
