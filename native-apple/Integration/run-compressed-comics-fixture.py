#!/usr/bin/env python3
"""Serve ordinary authenticated Jellyfin Book routes and synthetic archives."""

import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from threading import Lock
from urllib.parse import urlsplit


TOKEN = "native-comic-fixture-token"
BOOKS = {
    "fixture-cbr": {"Id": "fixture-cbr", "Type": "Book", "Name": "Paper Moons"},
    "fixture-cb7": {"Id": "fixture-cb7", "Type": "Book", "Name": "Two Satellites"},
}
FIXTURES = Path(__file__).resolve().parents[1] / "Tests" / "Fixtures" / "compressed-comics.json"


class Comics(BaseHTTPRequestHandler):
    def json(self, status, value):
        self.reply(status, json.dumps(value).encode(), "application/json")

    def reply(self, status, body, mime, filename=None):
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        if filename:
            self.send_header("Content-Disposition", f'attachment; filename="{filename}"')
        self.end_headers()
        self.wfile.write(body)

    def authorized(self):
        return f'Token="{TOKEN}"' in self.headers.get("Authorization", "")

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        if self.path == "/Users/AuthenticateByName" and body and json.loads(body) == {"Username": "viewer", "Pw": ""}:
            self.json(200, {"User": {"Id": "viewer", "Name": "viewer"}, "AccessToken": TOKEN})
        elif self.authorized() and self.path.startswith(("/UserItems/", "/UserPlayedItems/", "/Users/viewer/PlayedItems/")):
            self.json(200, {})
        else:
            self.json(404, {})

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/System/Info/Public":
            self.json(200, {"ServerName": "Compressed Comics Fixture"})
            return
        if path == "/_fixture/book-requests":
            with self.server.state_lock:
                counts = dict(self.server.counts)
            self.json(200, counts)
            return
        if path == "/_fixture/disable-book-downloads":
            with self.server.state_lock:
                self.server.offline = True
            self.json(200, {})
            return
        if not self.authorized():
            self.json(401, {})
            return
        if path.endswith("/Latest"):
            self.json(200, list(BOOKS.values()))
            return
        parts = path.strip("/").split("/")
        if len(parts) == 3 and parts[0] == "Items" and parts[1] in BOOKS and parts[2] == "Download":
            self.download(parts[1])
        elif parts[-1] in BOOKS and parts[:-1] in (["Items"], ["Users", "viewer", "Items"]):
            self.json(200, BOOKS[parts[-1]])
        elif path.startswith(("/Users/", "/Shows/", "/UserItems/")):
            self.json(200, {"Items": [], "TotalRecordCount": 0})
        else:
            self.json(404, {})

    def download(self, book):
        with self.server.state_lock:
            self.server.counts[book] = self.server.counts.get(book, 0) + 1
            unavailable = self.server.offline
        if unavailable:
            self.json(503, {})
        elif book == "fixture-cbr":
            self.reply(200, self.server.archives["rar5"], "application/vnd.comicbook-rar", "Paper Moons.cbr")
        else:
            # Exercise header detection when neither the filename nor MIME identifies the format.
            self.reply(200, self.server.archives["sevenZip"], "application/octet-stream", "Two Satellites")


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Comics) as server:
        server.archives = {key: base64.b64decode(value) for key, value in json.loads(FIXTURES.read_text()).items()}
        server.state_lock = Lock()
        server.counts = {}
        server.offline = False
        print(f"MOONFIN_COMICS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
