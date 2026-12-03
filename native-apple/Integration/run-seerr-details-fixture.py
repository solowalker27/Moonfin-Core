#!/usr/bin/env python3
"""Serve a Jellyfin and Moonbase Seerr title details fixture on loopback."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit
import json

ROOT = "/Moonfin/Seerr/Api"
MAIN = {"id": 42, "title": "Harbor Movie", "onUserWatchlist": False,
        "credits": {"cast": [{"id": 91, "name": "Fixture Actor", "character": "The Captain"}]},
        "watchProviders": [
            {"iso_3166_1": "CA", "link": "https://www.themoviedb.org/movie/42/watch?locale=CA",
             "flatrate": [{"id": 101, "name": "Canadian Service"}]},
            {"iso_3166_1": "GB", "flatrate": [{"id": 102, "name": "UK Service"}]},
        ]}
SECOND = {"id": 71, "title": "Second Recommendation", "onUserWatchlist": False}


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
            self.send({"ServerName": "Seerr Details Fixture"})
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
            self.send({"page": 1, "totalPages": 1, "results": [MAIN]})
        elif route == "/settings/public":
            self.send({"streamingRegion": "GB"})
        elif route == "/movie/42":
            self.send(MAIN)
        elif route == "/movie/71":
            self.send(SECOND)
        elif route == "/movie/42/recommendations":
            results = [{"id": 70, "title": "First Recommendation"}, MAIN] if page == 1 else [
                SECOND, {"id": 73, "title": "Hidden Result", "mediaInfo": {"status": 6}}]
            self.send({"page": page, "totalPages": 2, "results": results})
        elif route == "/movie/42/similar":
            self.send({"page": 1, "totalPages": 1, "results": [{"id": 72, "title": "Similar Film"}]})
        elif route == "/person/91":
            self.send({"id": 91, "name": "Fixture Actor", "biography": "A fixture biography."})
        elif route == "/person/91/combined_credits":
            self.send({"cast": [{"id": 84, "title": "An Acting Credit",
                                 "mediaInfo": {"jellyfinMediaId": "fixture"}}]})
        elif route in ("/movie/71/recommendations", "/movie/71/similar"):
            self.send({"page": 1, "totalPages": 1, "results": []})
        else:
            self.send({"unknown": route}, 404)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_SEERR_DETAILS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
