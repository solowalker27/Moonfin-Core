#!/usr/bin/env python3
"""Serve two authenticated Seerr company feeds with paging and a retry."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Lock
from urllib.parse import parse_qs, urlsplit
import json

ROOT = "/Moonfin/Seerr/Api"
FILMS = {
    4: {"id": 4, "mediaType": "movie", "title": "Trending Sample"},
    601: {"id": 601, "mediaType": "movie", "title": "Opening Reel"},
    603: {"id": 603, "mediaType": "movie", "title": "Closing Reel"},
}
SERIES = {
    801: {"id": 801, "mediaType": "tv", "name": "Network Opening"},
    803: {"id": 803, "mediaType": "tv", "name": "Network Finale"},
}
LOCK = Lock()
FAILED_STUDIO_PAGE_TWO = False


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
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        if body != {"Username": "viewer", "Pw": ""}:
            self.respond({}, 401)
            return
        self.respond({"User": {"Id": "viewer", "Name": "Fixture Viewer"}, "AccessToken": "fixture-token"})

    def do_GET(self):
        global FAILED_STUDIO_PAGE_TWO
        url = urlsplit(self.path)
        path = url.path
        if path == "/System/Info/Public":
            self.respond({"ServerName": "Seerr Company Discover Fixture"})
            return
        if 'Token="fixture-token"' not in self.headers.get("Authorization", ""):
            self.respond({}, 401)
            return
        if path == "/Moonfin/Seerr/Status":
            self.respond({"enabled": True, "authenticated": True, "seerrUserId": 31})
        elif path == "/Users/viewer/Items/Latest":
            self.respond([])
        elif path.startswith(("/Items", "/Shows", "/UserItems/Resume", "/Users/viewer/Items", "/Users/viewer/Views")):
            self.respond({"Items": [], "TotalRecordCount": 0})
        elif path == ROOT + "/auth/me":
            self.respond({"id": 31, "displayName": "Fixture Viewer", "permissions": 32})
        elif path == ROOT + "/discover/trending":
            self.respond({"page": 1, "totalPages": 1, "results": [FILMS[4]]})
        elif path == ROOT + "/discover/movies/studio/41077":
            page = parse_qs(url.query).get("page")
            if page == ["1"]:
                self.respond({"page": 1, "totalPages": 2, "results": [
                    FILMS[601], SERIES[801],
                    {"id": 602, "mediaType": "movie", "title": "Blocked Film", "mediaInfo": {"status": 6}},
                ]})
            elif page == ["2"]:
                with LOCK:
                    if not FAILED_STUDIO_PAGE_TWO:
                        FAILED_STUDIO_PAGE_TWO = True
                        self.respond({}, 503)
                    else:
                        self.respond({"page": 2, "totalPages": 2, "results": [FILMS[601], FILMS[603]]})
            else:
                self.respond({}, 400)
        elif path == ROOT + "/discover/tv/network/213":
            page = parse_qs(url.query).get("page")
            if page == ["1"]:
                self.respond({"page": 1, "totalPages": 2, "results": [SERIES[801]]})
            elif page == ["2"]:
                self.respond({"page": 2, "totalPages": 2, "results": [SERIES[801], SERIES[803]]})
            else:
                self.respond({}, 400)
        elif path.endswith(("/recommendations", "/similar")):
            self.respond({"page": 1, "totalPages": 1, "results": []})
        elif len(parts := path.removeprefix(ROOT).strip("/").split("/")) == 2 and parts[1].isdigit():
            title = (FILMS if parts[0] == "movie" else SERIES).get(int(parts[1]))
            self.respond(title or {}, 200 if title else 404)
        else:
            self.respond({}, 404)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_SEERR_COMPANY_DISCOVER_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
