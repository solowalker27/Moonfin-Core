#!/usr/bin/env python3
"""Exercise foreground Seerr events and notification settings on a loopback Moonbase."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from queue import Empty, Queue
import re
from threading import Lock
from urllib.parse import parse_qs, urlsplit


API = "/Moonfin/Seerr/Api"
PREFS = "/Moonfin/Notifications/Prefs"
STREAM = "/Moonfin/Settings/Stream"
USERS = {
    "manager": {"id": 31, "displayName": "Notification Manager", "permissions": 16},
    "disabled": {"id": 32, "displayName": "Notifications Disabled Profile", "permissions": 32},
}
TITLE = {"id": 101, "mediaType": "movie", "title": "Fixture Signal",
         "overview": "Exactly the title identified by the notification route."}
REQUEST = {"id": 27, "type": "movie", "status": 1, "requestedBy": USERS["disabled"],
           "media": {"tmdbId": 101, "title": TITLE["title"], "status": 2}}
INITIAL = {"notifyOnNewRequests": False, "notifyOnLibraryAdded": True,
           "notifyOnIssues": False, "notifyOnNewMedia": True}


class Fixture(BaseHTTPRequestHandler):
    def reply(self, status, value=None):
        payload = json.dumps(value).encode() if value is not None else b""
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def profile(self):
        header = self.headers.get("Authorization", "")
        match = re.search(r'(?:^|,\s*)Token="fixture-(manager|disabled)"(?:$|,)', header)
        return match.group(1) if match else None

    def do_POST(self):
        path = urlsplit(self.path).path
        raw = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        body = json.loads(raw) if raw else None
        if path == "/Users/AuthenticateByName":
            name = body.get("Username") if isinstance(body, dict) else None
            if name in USERS and body == {"Username": name, "Pw": ""}:
                self.reply(200, {"User": {"Id": name, "Name": USERS[name]["displayName"]},
                                 "AccessToken": f"fixture-{name}"})
            else:
                self.reply(401)
        elif path == "/fixture/publish/manager" and isinstance(body, dict):
            with self.server.lock:
                for stream in self.server.streams:
                    stream.put(body)
            self.reply(204)
        elif path == PREFS:
            source = self.profile()
            if source != "manager":
                with self.server.lock:
                    self.server.rejected_notifications += 1
                self.reply(403)
            elif isinstance(body, dict) and body.keys() == INITIAL.keys() and all(type(value) is bool for value in body.values()):
                with self.server.lock:
                    self.server.preferences = body
                    self.server.posts.append(body)
                self.reply(204)
            else:
                self.reply(400)
        else:
            self.reply(404)

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        if path == "/System/Info/Public":
            self.reply(200, {"ServerName": "Seerr Notifications Fixture"})
            return
        if path == "/fixture/receipt":
            with self.server.lock:
                receipt = {"posts": list(self.server.posts), "calls": list(self.server.calls),
                           "openStreams": len(self.server.streams), "rejectedNotifications": self.server.rejected_notifications}
            self.reply(200, receipt)
            return
        source = self.profile()
        if source is None:
            self.reply(401)
            return
        if path == PREFS or path == STREAM:
            with self.server.lock:
                self.server.calls.append(f"{source} GET {path}")
                if source != "manager":
                    self.server.rejected_notifications += 1
            if source != "manager":
                self.reply(403)
            elif path == PREFS:
                self.reply(200, self.server.preferences)
            else:
                self.stream_events()
        elif path == "/Moonfin/Ping":
            self.reply(200, {"installed": True, "settingsSyncEnabled": source == "manager", "seerrEnabled": True})
        elif path == "/Moonfin/Seerr/Status":
            self.reply(200, {"enabled": True, "authenticated": True, "seerrUserId": USERS[source]["id"]})
        elif path == API + "/auth/me":
            self.reply(200, USERS[source])
        elif path == API + "/discover/trending":
            self.reply(200, {"page": 1, "totalPages": 1, "results": [TITLE]})
        elif path == API + "/request":
            if source != "manager" or parse_qs(url.query).get("filter") != ["pending"]:
                self.reply(403)
            else:
                self.reply(200, {"results": [REQUEST], "pageInfo": {"results": 1}})
        elif path == API + "/movie/101":
            self.reply(200, TITLE)
        elif path == "/Users/Me":
            self.reply(200, {"Id": source, "Name": USERS[source]["displayName"], "Policy": {"IsAdministrator": False}})
        elif path.startswith((f"/Users/{source}/", "/Items", "/Shows", "/UserItems/")):
            if path.endswith("/Latest"):
                self.reply(200, [])
            else:
                self.reply(200, {"Items": [], "TotalRecordCount": 0})
        else:
            self.reply(404)

    def stream_events(self):
        if self.headers.get("Accept") != "text/event-stream":
            self.reply(406)
            return
        events = Queue()
        with self.server.lock:
            self.server.streams.add(events)
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        try:
            while True:
                try:
                    event = events.get(timeout=0.4)
                    line = f"data: {json.dumps(event)}\r\n\r\n".encode()
                except Empty:
                    line = b": connected\n\n"
                self.wfile.write(line)
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            with self.server.lock:
                self.server.streams.remove(events)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.preferences = dict(INITIAL)
        server.lock = Lock()
        server.streams = set()
        server.posts = []
        server.calls = []
        server.rejected_notifications = 0
        print(f"MOONFIN_SEERR_NOTIFICATIONS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
