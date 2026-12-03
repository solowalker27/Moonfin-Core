#!/usr/bin/env python3
"""Serve an authenticated Jellyfin and Moonbase Seerr discovery fixture on loopback."""

from base64 import b64encode
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit
import json

ROOT = "/Moonfin/Seerr/Api"
MOVIE = {"id": 42, "mediaType": "movie", "title": "Harbor Movie", "overview": "Fixture movie."}
SERIES = {"id": 42, "mediaType": "tv", "name": "Fixture Series"}
PAGE_TWO = {"id": 52, "mediaType": "movie", "title": "Second Page Movie"}
FILTERED = {"id": 88, "mediaType": "movie", "title": "Filtered Film"}
records = {("tv", 42): SERIES, ("movie", 52): PAGE_TWO}


class Fixture(BaseHTTPRequestHandler):
    def prepare(self):
        if 'Token="fixture-token"' not in self.headers.get("Authorization", ""):
            self.send({}, 401)
            return None, {}
        url = urlsplit(self.path)
        return url.path.removeprefix(ROOT), parse_qs(url.query)

    def send(self, value=None, status=200, envelope=False):
        payload = json.dumps(value).encode() if value is not None else b""
        if envelope:
            payload = json.dumps({"FileContents": b64encode(payload).decode()}).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/System/Info/Public":
            self.send({"ServerName": "Seerr Fixture"})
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
        route, query = self.prepare()
        page = int(query.get("page", ["1"])[0])
        if route is None:
            return
        if route == "/auth/me":
            self.send({"id": 42, "displayName": "Viewer", "permissions": 0})
        elif route == "/discover/trending":
            self.send({"page": 1, "totalPages": 1, "results": [MOVIE]})
        elif route == "/discover/movies":
            rows = [FILTERED] if query.get("genre") == ["18"] else [MOVIE]
            self.send({"page": 1, "totalPages": 1, "results": rows})
        elif route == "/discover/watchlist":
            response = []
            for (kind, tmdb_id), title in records.items():
                if (tmdb_id == 52) == (page == 2):
                    response.append({**title, "id": 700 + len(response), "tmdbId": tmdb_id,
                                     "title": title.get("title", title.get("name"))})
            self.send({"page": page, "totalPages": 2, "results": response}, envelope=True)
        elif route == "/genres/movie":
            self.send([{"id": 18, "name": "Drama"}, {"id": 35, "name": "Comedy"}])
        elif route == "/languages":
            self.send([{"iso_639_1": "en", "english_name": "English", "name": "English"}])
        elif route in ("/movie/42", "/movie/52", "/tv/42"):
            kind, tmdb_id = route.split("/")[1:]
            key = (kind, int(tmdb_id))
            title = {("movie", 42): MOVIE, ("movie", 52): PAGE_TWO, ("tv", 42): SERIES}[key]
            self.send({**title, "onUserWatchlist": key in records})
        else:
            self.send({"unsupportedRoute": route}, 404)

    def do_POST(self):
        if urlsplit(self.path).path == "/Users/AuthenticateByName":
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if body == {"Username": "viewer", "Pw": ""}:
                self.send({"User": {"Id": "viewer", "Name": "Fixture Viewer"}, "AccessToken": "fixture-token"})
            else:
                self.send({}, 401)
            return
        route, _ = self.prepare()
        if route == "/watchlist":
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if body == {"tmdbId": 42, "mediaType": "movie", "title": "Harbor Movie"}:
                records[("movie", 42)] = MOVIE
                self.send({}, 201)
            else:
                self.send({"unexpected": body}, 422)
        elif route is not None:
            self.send({}, 404)

    def do_DELETE(self):
        route, query = self.prepare()
        if route == "/watchlist/42" and query.get("mediaType") == ["movie"]:
            records.pop(("movie", 42))
            self.send(status=204)
        elif route is not None:
            self.send({}, 404)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_SEERR_DISCOVERY_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
