#!/usr/bin/env python3
"""Serve ordinary authenticated Jellyfin Book routes and synthetic archives."""

import argparse
import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from threading import Lock
from urllib.parse import parse_qs, urlsplit


TOKEN = "native-comic-fixture-token"
BOOKS = {
    "fixture-cbr": {"Id": "fixture-cbr", "Type": "Book", "Name": "Paper Moons"},
    "fixture-cb7": {"Id": "fixture-cb7", "Type": "Book", "Name": "Two Satellites"},
}
FIXTURES = Path(__file__).resolve().parents[1] / "Tests" / "Fixtures" / "compressed-comics.json"
TV_LIBRARY = {"Id": "fixture-books", "Type": "CollectionFolder", "Name": "Books", "CollectionType": "books"}
TV_BOOK = {"Id": "fixture-cbz", "Type": "Book", "MediaType": "Book", "Name": "Orbit Comics", "Path": "/books/orbit.cbz"}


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

    def reject_tv_operation(self, path):
        if not self.server.tv_availability:
            return False
        parts = path.strip("/").split("/")
        if path.startswith(("/Sessions/Playing", "/Audio/", "/Videos/")) or parts[-1] == "PlaybackInfo":
            key = "playbackRequests"
        elif parts[-1] in ("Download", "File"):
            key = "documentRequests"
        elif self.command in ("POST", "DELETE", "PUT", "PATCH") and path.startswith(("/UserItems/", "/UserPlayedItems/", "/Users/viewer/")):
            key = "progressRequests"
        else:
            return False
        with self.server.state_lock:
            self.server.tv_requests[key].append(path)
        self.json(422, {})
        return True

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        if self.reject_tv_operation(urlsplit(self.path).path):
            return
        if self.path == "/Users/AuthenticateByName" and body and json.loads(body) == {"Username": "viewer", "Pw": ""}:
            self.json(200, {"User": {"Id": "viewer", "Name": "viewer"}, "AccessToken": TOKEN})
        elif self.authorized() and self.path.startswith(("/UserItems/", "/UserPlayedItems/", "/Users/viewer/PlayedItems/")):
            self.json(200, {})
        else:
            self.json(404, {})

    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path
        if self.reject_tv_operation(path):
            return
        if path == "/System/Info/Public":
            self.json(200, {"ServerName": "Compressed Comics Fixture"})
            return
        if path == "/_fixture/book-requests":
            with self.server.state_lock:
                counts = dict(self.server.counts)
            self.json(200, counts)
            return
        if path == "/_fixture/tv-book-requests" and self.server.tv_availability:
            with self.server.state_lock:
                self.json(200, self.server.tv_requests)
            return
        if path == "/_fixture/disable-book-downloads":
            with self.server.state_lock:
                self.server.offline = True
            self.json(200, {})
            return
        if not self.authorized():
            self.json(401, {})
            return
        if self.server.tv_availability:
            if path == "/Users/viewer/Views":
                self.json(200, {"Items": [TV_LIBRARY], "TotalRecordCount": 1})
                return
            if path == "/Users/viewer/Items" and parse_qs(route.query).get("ParentId") == [TV_LIBRARY["Id"]]:
                with self.server.state_lock:
                    self.server.tv_requests["libraryReads"] += 1
                self.json(200, {"Items": [TV_BOOK], "TotalRecordCount": 1})
                return
            if path == f"/Users/viewer/Items/{TV_BOOK['Id']}":
                with self.server.state_lock:
                    self.server.tv_requests["details"].append(TV_BOOK["Id"])
                self.json(200, TV_BOOK)
                return
        if path.endswith("/Latest"):
            self.json(200, [TV_BOOK] if self.server.tv_availability else list(BOOKS.values()))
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

    def do_HEAD(self):
        if not self.reject_tv_operation(urlsplit(self.path).path):
            self.send_error(404)

    def do_DELETE(self):
        if not self.reject_tv_operation(urlsplit(self.path).path):
            self.send_error(404)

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
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tv-availability", action="store_true")
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", 0), Comics) as server:
        server.tv_availability = args.tv_availability
        server.tv_requests = dict(libraryReads=0, details=[], documentRequests=[], progressRequests=[], playbackRequests=[])
        server.archives = {key: base64.b64decode(value) for key, value in json.loads(FIXTURES.read_text()).items()}
        server.state_lock = Lock()
        server.counts = {}
        server.offline = False
        print(f"MOONFIN_COMICS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
