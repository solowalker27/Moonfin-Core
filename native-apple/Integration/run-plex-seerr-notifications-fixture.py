#!/usr/bin/env python3
"""Exercise scoped Plex notification traffic against separate loopback origins."""
from http.server import ThreadingHTTPServer
from pathlib import Path
from queue import Empty, Queue
from runpy import run_path
from threading import Event, Lock, Thread
from urllib.parse import urlsplit
import json

SHARED = run_path(Path(__file__).with_name("run-plex-discover-calendar-fixture.py"))
PREFIX = "/gateway/Moonfin"
STREAM = PREFIX + "/Settings/Stream"
PREFS = PREFIX + "/Notifications/Prefs"
SEERR = PREFIX + "/Seerr"
RESOURCE_TOKEN = "fixture-plex-notification-resource"
CLOUD_TOKEN = "fixture-plex-notification-cloud"
PREFERENCES = {"notifyOnNewRequests": False, "notifyOnLibraryAdded": False,
               "notifyOnIssues": False, "notifyOnNewMedia": True}
USER = {"id": 83, "displayName": "Plex Notification Viewer", "permissions": 16}


class MediaServer(SHARED["PlexFixture"]):
    def log_message(self, *_):
        pass

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/fixture/receipt":
            with self.server.lock:
                self.write_json({"moonbaseRequests": list(self.server.moonbase_requests),
                                 "itemReads": list(self.server.item_reads)})
        elif "Moonfin" in path:
            with self.server.lock:
                self.server.moonbase_requests.append(path)
            self.write_json({}, 404)
        elif self.token() == RESOURCE_TOKEN and self.headers.get("Authorization") is None:
            if path == "/library/metadata/777":
                with self.server.lock:
                    self.server.item_reads.append(path)
                self.write_json({"MediaContainer": {"Metadata": [{
                    "ratingKey": "777", "type": "movie", "title": "Provider Plex Notification Film",
                }]}})
            else:
                self.write_json({"MediaContainer": {"Directory": [], "Metadata": []}})
        else:
            self.write_json({}, 401)


    def do_POST(self):
        path = urlsplit(self.path).path
        if "Moonfin" in path:
            with self.server.lock:
                self.server.moonbase_requests.append(path)
        self.write_json({}, 404)


class Companion(SHARED["JSONFixture"]):
    def log_message(self, *_):
        pass

    def authorized(self, method, path):
        if (self.token() != RESOURCE_TOKEN or self.headers.get("Authorization") is not None
                or self.headers.get("X-Emby-Token") is not None):
            with self.server.lock:
                self.server.invalid_auth.append([method, path])
            self.write_json({}, 401)
            return False
        return True

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        if path == "/fixture/receipt":
            with self.server.lock:
                self.write_json({"calls": self.server.calls[:], "openStreams": len(self.server.streams),
                                 "preferences": self.server.preferences, "invalidAuth": self.server.invalid_auth[:],
                                 "writes": self.server.writes[:], "loginCount": self.server.login_count,
                                 "logoutCount": self.server.logout_count})
            return
        if not self.authorized("GET", path):
            return
        with self.server.lock:
            self.server.calls.append(["GET", path])
            signed_in = self.server.signed_in
            entitled = self.server.entitled
        if path == PREFIX + "/Ping":
            self.write_json({"installed": True, "pinSupported": True, "seerrEnabled": True,
                             "settingsSyncEnabled": entitled})
        elif path == PREFIX + "/Pin":
            self.write_json({"enabled": False})
        elif path == SEERR + "/Status":
            self.write_json({"enabled": True, "authenticated": signed_in, "seerrUserId": USER["id"] if signed_in else None})
        elif path == SEERR + "/Api/auth/me" and signed_in:
            self.write_json(USER)
        elif path == SEERR + "/Api/discover/trending" and signed_in:
            self.write_json({"page": 1, "totalPages": 1, "results": []})
        elif path == SEERR + "/Api/settings/discover" and signed_in:
            self.write_json([])
        elif path == SEERR + "/Api/movie/101" and signed_in:
            self.write_json({"id": 101, "title": "Companion Signal",
                             "overview": f"Typed route opened on {self.server.name} companion."})
        elif path == SEERR + "/Api/request/77" and signed_in:
            self.write_json({"id": 77, "status": 1, "type": "movie"})
        elif path == PREFS and signed_in and entitled and not url.query:
            self.write_json(self.server.preferences)
        elif path == STREAM and signed_in and entitled and not url.query:
            if self.headers.get("Accept") != "text/event-stream":
                self.write_json({}, 406)
            else:
                self.stream_events()
        else:
            self.write_json({}, 404)

    def do_POST(self):
        url = urlsplit(self.path)
        path = url.path
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
        if path == "/fixture/event":
            with self.server.lock:
                for stream in self.server.streams:
                    stream.put(body)
            self.write_json({}, 200)
            return
        if path == "/fixture/entitlement":
            with self.server.lock:
                self.server.entitled = body.get("enabled") is True
            self.write_json({}, 200)
            return
        if path == "/fixture/preferences-writable":
            with self.server.lock:
                self.server.preferences_writable = body.get("enabled") is True
            self.write_json({}, 200)
            return
        if not self.authorized("POST", path):
            return
        with self.server.lock:
            self.server.calls.append(["POST", path])
            if path == SEERR + "/Login" and body == {"authType": "plex", "authToken": CLOUD_TOKEN}:
                self.server.signed_in = True
                self.server.login_count += 1
                return self.write_json({"success": True, "seerrUserId": USER["id"]})
            if (path == PREFS and not url.query and self.server.signed_in and self.server.entitled
                    and self.server.preferences_writable and body.keys() == PREFERENCES.keys() and all(type(value) is bool for value in body.values())):
                self.server.preferences = body
                self.server.writes.append(body)
                return self.write_json({}, 200)
        self.write_json({}, 403)

    def do_DELETE(self):
        url = urlsplit(self.path)
        if not self.authorized("DELETE", url.path):
            return
        if url.path != SEERR + "/Logout" or url.query:
            return self.write_json({}, 404)
        with self.server.lock:
            self.server.calls.append(["DELETE", url.path])
            self.server.signed_in = False
            self.server.logout_count += 1
        self.write_json({}, 200)

    def stream_events(self):
        queue = Queue()
        with self.server.lock:
            self.server.streams.add(queue)
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        try:
            while True:
                try:
                    frame = "data: " + json.dumps(queue.get(timeout=0.4)) + "\n\n"
                except Empty:
                    frame = ": connected\n\n"
                self.wfile.write(frame.encode())
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            with self.server.lock:
                self.server.streams.discard(queue)


def prepare(server, name):
    server.name = name
    server.lock = Lock()
    server.signed_in = False
    server.entitled = True
    server.preferences_writable = True
    server.login_count = 0
    server.logout_count = 0
    server.calls = []
    server.invalid_auth = []
    server.streams = set()
    server.preferences = dict(PREFERENCES)
    server.writes = []
    Thread(target=server.serve_forever, daemon=True).start()


if __name__ == "__main__":
    with (ThreadingHTTPServer(("127.0.0.1", 0), MediaServer) as media,
          ThreadingHTTPServer(("127.0.0.1", 0), Companion) as primary,
          ThreadingHTTPServer(("127.0.0.1", 0), Companion) as replacement):
        media.lock = Lock()
        media.moonbase_requests = []
        media.item_reads = []
        Thread(target=media.serve_forever, daemon=True).start()
        prepare(primary, "primary")
        prepare(replacement, "replacement")
        print(f"MOONFIN_PLEX_SEERR_PMS=http://127.0.0.1:{media.server_address[1]}", flush=True)
        print(f"MOONFIN_PLEX_SEERR_COMPANION=http://127.0.0.1:{primary.server_address[1]}/gateway", flush=True)
        print(f"MOONFIN_PLEX_SEERR_REPLACEMENT=http://127.0.0.1:{replacement.server_address[1]}/gateway", flush=True)
        Event().wait()
