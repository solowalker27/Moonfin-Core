#!/usr/bin/env python3
"""Serve a Jellyfin and Moonbase Seerr request fixture on loopback."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit
import json

ROOT = "/Moonfin/Seerr/Api"
SERIES = {"id": 42, "name": "Fixture Series", "mediaType": "tv", "onUserWatchlist": False,
          "seasons": [{"seasonNumber": 1}, {"seasonNumber": 2}, {"seasonNumber": 3}],
          "mediaInfo": {"status": 4, "status4k": 4, "seasons": [
              {"seasonNumber": 1, "status": 5, "status4k": 5},
              {"seasonNumber": 2, "status": 2, "status4k": 1},
              {"seasonNumber": 3, "status": 1, "status4k": 1}],

              "requests": [{"id": 17, "status": 1, "is4k": False, "seasons": [{"seasonNumber": 2}]}]}}
MOVIE = {"id": 62, "mediaType": "movie", "title": "Fixture Film", "onUserWatchlist": False}
submitted = False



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
        elif urlsplit(self.path).path == ROOT + "/request":
            global submitted
            if 'Token="fixture-token"' not in self.headers.get("Authorization", ""):
                self.send({}, 401)
                return
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if body == {"mediaId": 42, "mediaType": "tv", "is4k": True, "seasons": [2]} and not submitted:
                submitted = True
                self.send({"id": 55, "status": 1}, 201)
            else:
                self.send({"message": "Unexpected or duplicate request"}, 409)
        else:
            self.send({}, 404)

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        if path == "/System/Info/Public":
            self.send({"ServerName": "Seerr Requests Fixture"})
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
            self.send({"id": 42, "displayName": "Viewer", "permissions": 530432})
        elif route == "/discover/trending":
            self.send({"page": 1, "totalPages": 1, "results": [MOVIE, SERIES]})
        elif route == "/settings/public":
            self.send({"movie4kEnabled": False, "series4kEnabled": True})
        elif route == "/user/42/quota":
            self.send({"tv": {"limit": 3, "remaining": 0 if submitted else 1, "restricted": submitted}})
        elif route == "/tv/42":
            self.send(SERIES)
        elif route == "/movie/62":
            self.send(MOVIE)
        elif route.endswith(("/recommendations", "/similar")):
            self.send({"page": 1, "totalPages": 1, "results": []})
        else:
            self.send({"unknown": route}, 404)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_SEERR_REQUEST_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
