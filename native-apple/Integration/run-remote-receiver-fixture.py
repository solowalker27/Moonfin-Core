#!/usr/bin/env python3
"""Serve the authenticated Jellyfin WebSocket and generated playback fixture."""

from base64 import b64encode
from hashlib import sha1
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from queue import Empty, Queue
import re
from urllib.parse import parse_qs, urlsplit


TOKEN = "receiver-fixture-token"
TITLE = {"Id": "feature", "Type": "Movie", "Name": "Remote Fixture Feature", "RunTimeTicks": 180000000}
MEDIA = Path(__file__).resolve().parents[1] / "Resources" / "Demo.mp4"
WEBSOCKET_MAGIC = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


class Fixture(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def respond(self, code, data=b"", content_type="application/json", headers=None):
        self.send_response(code)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Content-Type", content_type)
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    def json(self, value, status=200):
        self.respond(status, json.dumps(value).encode())

    def authorized(self):
        return f'Token="{TOKEN}"' in self.headers.get("Authorization", "")

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        target = urlsplit(self.path)
        query = parse_qs(target.query)
        if target.path == "/System/Info/Public":
            self.json({"ServerName": "Receiver Fixture"})
        elif target.path == "/fixture/state":
            self.json({"registered": self.server.registered, "mediaRequests": self.server.media_requests})
        elif target.path == "/socket" and query.get("ApiKey") == [TOKEN] and query.get("deviceId"):
            self.events()
        elif target.path == "/Videos/feature/stream" and query.get("api_key") == [TOKEN]:
            self.media()
        elif not self.authorized():
            self.respond(401)
        elif target.path == "/Users/viewer/Items/feature":
            self.json(TITLE)
        elif target.path.endswith("/Latest"):
            self.json([])
        elif target.path.startswith(("/Users/", "/Shows/", "/UserItems/")):
            self.json({"Items": [], "TotalRecordCount": 0})
        else:
            self.respond(404)

    def do_POST(self):
        path = urlsplit(self.path).path
        length = int(self.headers.get("Content-Length", "0"))
        payload = json.loads(self.rfile.read(length)) if length else {}
        if path == "/Users/AuthenticateByName" and payload == {"Username": "viewer", "Pw": ""}:
            self.json({"User": {"Id": "viewer", "Name": "Viewer"}, "AccessToken": TOKEN})
        elif path == "/fixture/event" and isinstance(payload, dict):
            self.server.pending.put(payload)
            self.respond(204)
        elif not self.authorized():
            self.respond(401)
        elif path == "/Sessions/Capabilities/Full":
            self.server.registered = payload.get("SupportsMediaControl") is True
            self.respond(204)
        elif path == "/Items/feature/PlaybackInfo":
            self.json({"PlaySessionId": "fixture-play", "MediaSources": [
                {"Id": "fixture-source", "RunTimeTicks": 180000000, "SupportsDirectPlay": True}
            ]})
        elif path.startswith("/Sessions/Playing"):
            self.respond(204)
        else:
            self.respond(404)

    def events(self):
        secret = self.headers.get("Sec-WebSocket-Key")
        if not secret:
            self.respond(400)
            return
        accept = b64encode(sha1((secret + WEBSOCKET_MAGIC).encode()).digest()).decode()
        self.send_response(101)
        self.send_header("Connection", "Upgrade")
        self.send_header("Upgrade", "websocket")
        self.send_header("Sec-WebSocket-Accept", accept)
        self.end_headers()
        self.close_connection = True
        try:
            while True:
                try:
                    data = json.dumps(self.server.pending.get(timeout=20)).encode()
                except Empty:
                    data = b'{"MessageType":"KeepAlive"}'
                header = bytes((129, len(data))) if len(data) < 126 else b"\x81\x7e" + len(data).to_bytes(2, "big")
                self.wfile.write(header + data)
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            return

    def media(self):
        content = MEDIA.read_bytes()
        self.server.media_requests += 1
        match = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        if not match:
            self.respond(200, content, "video/mp4", {"Accept-Ranges": "bytes"})
            return
        start = int(match.group(1))
        end = min(int(match.group(2) or len(content)), len(content) - 1)
        if start > end:
            self.respond(416, headers={"Content-Range": f"bytes */{len(content)}"})
            return
        self.respond(206, content[start:end + 1], "video/mp4",
                     {"Accept-Ranges": "bytes", "Content-Range": f"bytes {start}-{end}/{len(content)}"})


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.pending = Queue()
        server.registered = False
        server.media_requests = 0
        print(f"MOONFIN_REMOTE_RECEIVER_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
