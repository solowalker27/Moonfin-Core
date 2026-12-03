#!/usr/bin/env python3
"""Serve a signed local Jellyfin account with a Seerr collection and changing quota."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Lock
from urllib.parse import urlsplit
import json

ROOT = "/Moonfin/Seerr/Api"
REFERENCE = {"id": 601, "name": "Harbor Films"}
FILM = {"id": 62, "mediaType": "movie", "title": "Harbor Opening", "collection": REFERENCE,
        "mediaInfo": {"status": 5, "status4k": 5}}
PARTS = [
    FILM,
    {"id": 64, "title": "Harbor Return", "mediaInfo": {"status": 7, "status4k": 5}},
    {"id": 66, "title": "Harbor Lights", "mediaInfo": {"status": 1, "status4k": 7}},
    {"id": 68, "title": "Harbor Finale", "mediaInfo": {"status": 7, "status4k": 1}},
    {"id": 70, "title": "Harbor At Sea", "mediaInfo": {"status": 2, "status4k": 6}},
    {"id": 72, "title": "Hidden Harbor", "mediaInfo": {"status": 6, "status4k": 1}},
]
LOCK = Lock()
SUBMISSIONS = []


class Fixture(BaseHTTPRequestHandler):
    def respond(self, body, status=200):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def authorized(self):
        return 'Token="fixture-token"' in self.headers.get("Authorization", "")

    def do_POST(self):
        path = urlsplit(self.path).path
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        if path == "/Users/AuthenticateByName":
            if body == {"Username": "collector", "Pw": ""}:
                self.respond({"User": {"Id": "collector", "Name": "Fixture Collector"}, "AccessToken": "fixture-token"})
            else:
                self.respond({}, 401)
            return
        if path != ROOT + "/request" or not self.authorized():
            self.respond({}, 401)
            return
        with LOCK:
            if not SUBMISSIONS and body == {"mediaId": 66, "mediaType": "movie", "is4k": True}:
                SUBMISSIONS.append(66)
                PARTS[2]["mediaInfo"]["status4k"] = 2
                self.respond({"id": 131, "status": 1}, 201)
            elif SUBMISSIONS == [66] and body == {"mediaId": 68, "mediaType": "movie", "is4k": True}:
                SUBMISSIONS.append(68)
                self.respond({"message": "Movie request quota exceeded"}, 403)
            else:
                self.respond({"message": "Unexpected request"}, 400)

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/System/Info/Public":
            self.respond({"ServerName": "Harbor Seerr Collection"})
            return
        if not self.authorized():
            self.respond({}, 401)
            return
        if path == "/Moonfin/Seerr/Status":
            self.respond({"enabled": True, "authenticated": True, "seerrUserId": 31})
        elif path == "/Users/collector/Items/Latest":
            self.respond([])
        elif path.startswith(("/Items", "/Shows", "/UserItems/Resume", "/Users/collector/Items", "/Users/collector/Views")):
            self.respond({"Items": [], "TotalRecordCount": 0})
        elif path == ROOT + "/auth/me":
            self.respond({"id": 31, "displayName": "Collector", "permissions": 1056})
        elif path == ROOT + "/discover/trending":
            self.respond({"page": 1, "totalPages": 1, "results": [FILM]})
        elif path == ROOT + "/movie/62":
            self.respond(FILM)
        elif path == ROOT + "/settings/public":
            self.respond({"movie4kEnabled": True})
        elif path == ROOT + "/user/31/quota":
            with LOCK:
                remain = 0 if SUBMISSIONS == [66, 68] else 2
                self.respond({"movie": {"limit": 4, "remaining": remain, "restricted": remain == 0}})
        elif path == ROOT + "/collection/601":
            with LOCK:
                self.respond({**REFERENCE, "overview": "The Harbor series of films.", "parts": PARTS})
        elif path.endswith(("/recommendations", "/similar")):
            self.respond({"page": 1, "totalPages": 1, "results": []})
        else:
            self.respond({}, 404)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_SEERR_COLLECTION_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
