#!/usr/bin/env python3
"""Serve an authenticated Moonbase messages fixture on loopback."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from threading import Event
from urllib.parse import urlsplit


class FixtureHandler(BaseHTTPRequestHandler):
    def reply(self, status, payload=None):
        data = json.dumps(payload).encode("utf-8") if payload is not None else b""
        self.send_response(status)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        path = urlsplit(self.path).path
        size = int(self.headers.get("Content-Length", "0"))
        payload = json.loads(self.rfile.read(size)) if size else {}
        if path == "/Users/AuthenticateByName" and payload == {"Username": "viewer", "Pw": ""}:
            self.reply(200, {"User": {"Id": "viewer", "Name": "Fixture Viewer"}, "AccessToken": "fixture-inbox-token"})
        elif path == "/fixture/publish":
            self.server.published.set()
            self.reply(204)
        else:
            self.reply(404)

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/System/Info/Public":
            self.reply(200, {"ServerName": "Inbox Fixture"})
        elif "fixture-inbox-token" not in self.headers.get("Authorization", ""):
            self.reply(401)
        elif path == "/Moonfin/Messages":
            items = [
                {"Id": "alert", "Title": "Fixture maintenance", "Body": "Maintenance starts tonight.", "Delivery": "popup"},
                {"Id": "news", "Title": "Library update", "Body": "There is a new library.", "Delivery": "inbox"},
            ]
            if self.server.published.is_set():
                items.append({"Id": "stream", "Title": "New broadcast", "Body": "Sent while Moonfin was open.", "Delivery": "popup"})
            self.reply(200, {"Items": items})
        elif path == "/Moonfin/Settings/Stream":
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            try:
                while not self.server.published.wait(timeout=0.5):
                    self.wfile.write(b": heartbeat\n\n")
                    self.wfile.flush()
                self.wfile.write(b'data: {"type":"messagesChanged"}\n\n')
                self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                pass
        elif path.startswith(("/Items", "/Shows", "/Users/viewer/Items", "/Users/viewer/Views")):
            self.reply(200, {"Items": [], "TotalRecordCount": 0})
        else:
            self.reply(404)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), FixtureHandler) as server:
        server.published = Event()
        print(f"MOONFIN_SERVER_MESSAGES_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
