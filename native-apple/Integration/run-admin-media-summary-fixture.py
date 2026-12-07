#!/usr/bin/env python3
"""Serve authenticated, read-only Jellyfin administrator dashboard data on loopback."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Event, Lock
from urllib.parse import parse_qs, urlsplit
import json


PROFILES = {
    "admin": ("Fixture Administrator", True, False),
    "viewer": ("Fixture Viewer", False, False),
    "disabled": ("Disabled Administrator", True, True),
}

COUNTS = {
    "MovieCount": 12,
    "SeriesCount": 3,
    "EpisodeCount": 24,
    "AlbumCount": 0,
    "SongCount": 16,
    "MusicVideoCount": 4,
    "BoxSetCount": 6,
}

BOOK_QUERY = {
    "IncludeItemTypes": ["Book"],
    "Recursive": ["true"],
    "Limit": ["1"],
    "EnableTotalRecordCount": ["true"],
}


class Fixture(BaseHTTPRequestHandler):
    lock = Lock()
    reads = []
    writes = []
    fail_books = Event()
    hold_counts = Event()
    counts_held = Event()
    counts_released = Event()
    counts_finished = Event()

    def reply(self, payload, code=200):
        body = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def record_write(self):
        with self.lock:
            self.writes.append({"method": self.command, "path": urlsplit(self.path).path})
        self.reply({}, 404)

    do_DELETE = record_write
    do_PUT = record_write
    do_PATCH = record_write

    def do_POST(self):
        if urlsplit(self.path).path != "/Users/AuthenticateByName":
            self.record_write()
            return
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        name = body.get("Username")
        if name not in PROFILES or body != {"Username": name, "Pw": ""}:
            self.reply({}, 401)
            return
        self.reply({"User": {"Id": name, "Name": PROFILES[name][0]}, "AccessToken": f"fixture-{name}"})

    def do_GET(self):
        url = urlsplit(self.path)
        if url.path.startswith("/admin-fixture/"):
            self.control(url.path.rsplit("/", 1)[-1])
            return
        if url.path == "/System/Info/Public":
            self.reply({"ServerName": "Media Summary Fixture", "Version": "10.11.0"})
            return
        auth = self.headers.get("Authorization", "")
        name = next((p for p in PROFILES if f'Token="fixture-{p}"' in auth), None)
        if name is None:
            self.reply({}, 401)
            return
        display_name, administrator, disabled = PROFILES[name]
        if url.path == "/Users/Me":
            self.reply({"Id": name, "Name": display_name,
                        "Policy": {"IsAdministrator": administrator, "IsDisabled": disabled}})
            return
        if url.path in ("/Items/Counts", "/Items"):
            query = parse_qs(url.query)
            with self.lock:
                self.reads.append({"profile": name, "path": url.path, "query": query})
            if not administrator or disabled:
                self.reply({}, 403)
            elif url.path == "/Items/Counts" and not query:
                self.serve_counts()
            elif url.path == "/Items" and query == BOOK_QUERY:
                self.reply({} if self.fail_books.is_set() else {"TotalRecordCount": 7, "Items": []},
                           503 if self.fail_books.is_set() else 200)
            else:
                self.reply({}, 422)
            return
        if url.path == "/System/Info":
            self.reply({"ServerName": "Media Summary Fixture", "Version": "10.11.0", "OperatingSystem": "Fixture OS"})
        elif url.path in ("/Users", "/Library/VirtualFolders", "/Sessions", "/ScheduledTasks"):
            self.reply([])
        elif url.path.startswith((f"/Users/{name}/Items", f"/Users/{name}/Views", "/UserItems/Resume", "/Shows")):
            self.reply({"Items": [], "TotalRecordCount": 0})
        else:
            self.reply({}, 404)

    def control(self, command):
        if command == "state":
            with self.lock:
                self.reply({"reads": self.reads, "writes": self.writes, "held": self.counts_held.is_set(),
                            "finished": self.counts_finished.is_set()})
        elif command == "fail-books":
            self.fail_books.set()
            self.reply({})
        elif command == "hold-counts":
            self.hold_counts.set()
            self.reply({})
        elif command == "release-counts":
            self.counts_released.set()
            self.reply({})
        else:
            self.reply({}, 404)

    def serve_counts(self):
        if not self.hold_counts.is_set():
            self.reply(COUNTS)
            return
        body = json.dumps(COUNTS).encode()
        padding = 32
        self.counts_held.set()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body) + padding))
        self.end_headers()
        try:
            while padding and not self.counts_released.wait(timeout=3):
                self.wfile.write(b" ")
                self.wfile.flush()
                padding -= 1
            self.wfile.write(b" " * padding + body)
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            self.counts_finished.set()


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_ADMIN_MEDIA_SUMMARY_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
