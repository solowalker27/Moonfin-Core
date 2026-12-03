#!/usr/bin/env python3
"""Serve an authenticated media library and named playlist for the Home editor."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from urllib.parse import parse_qs, urlsplit


PLAYLIST = {"Id": "evening", "Name": "Evening Picks", "Type": "Playlist", "Overview": "The full Evening Picks playlist."}
TITLE = {"Id": "fixture-feature", "Name": "Fixture Feature", "Type": "Movie", "Overview": "A movie in Evening Picks."}


class Fixture(BaseHTTPRequestHandler):
    def reply(self, status, payload):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        credentials = json.loads(body) if body else {}
        if self.path == "/Users/AuthenticateByName" and credentials == {"Username": "viewer", "Pw": ""}:
            self.reply(200, {"User": {"Id": "viewer", "Name": "Viewer"}, "AccessToken": "fixture-home-token"})
        else:
            self.reply(404, {})

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path
        if path == "/System/Info/Public":
            self.reply(200, {"ServerName": "Custom Home Fixture"})
        elif 'Token="fixture-home-token"' not in self.headers.get("Authorization", ""):
            self.reply(401, {})
        elif path == "/Users/viewer/Items" and parse_qs(target.query).get("IncludeItemTypes") == ["Playlist"]:
            self.reply(200, {"Items": [PLAYLIST], "TotalRecordCount": 1})
        elif path == "/Playlists/evening/Items":
            self.reply(200, {"Items": [TITLE], "TotalRecordCount": 1})
        elif path == "/Users/viewer/Items/evening":
            self.reply(200, PLAYLIST)
        elif path == "/Users/viewer/Items/fixture-feature":
            self.reply(200, TITLE)
        elif path.endswith("/Latest"):
            self.reply(200, [])
        elif path.startswith(("/Users/", "/Shows/", "/UserItems/")):
            self.reply(200, {"Items": [], "TotalRecordCount": 0})
        else:
            self.reply(404, {})


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_HOME_CUSTOM_ROWS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
