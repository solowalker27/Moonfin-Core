#!/usr/bin/env python3
"""Serve synthetic follow updates through the authorized Jellyfin or Emby session socket."""

import argparse
from base64 import b64encode
from datetime import datetime, timezone
from hashlib import sha1
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from queue import Empty, Queue
import re
from runpy import run_path
from select import select
from threading import Lock
from urllib.parse import parse_qs, urlsplit


ROOT = Path(__file__).resolve().parents[1]
FOLLOW = run_path(ROOT / "Integration/run-auto-download-fixture.py")
RELAY = run_path(ROOT / "Integration/run-emby-seerr-notifications-fixture.py")
TOKEN = FOLLOW["SHARED"]["TOKEN"]


class ForegroundFixture(FOLLOW["FollowFixture"]):
    protocol_version = "HTTP/1.1"
    send_frame = RELAY["Fixture"].send_frame
    read_frame = RELAY["Fixture"].read_frame

    def log_message(self, format, *args):
        if urlsplit(self.path).path not in {"/socket", "/embywebsocket"}:
            super().log_message(format, *args)

    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/System/Info/Public":
            product = "Emby Server" if self.server.provider == "emby" else "Jellyfin Server"
            return self.data({"ServerName": "Followed Events Fixture", "ProductName": product})
        if route.path in {"/socket", "/embywebsocket"}:
            return self.relay(route)
        if route.path == "/fixture/event-state":
            with self.server.lock:
                return self.data({"checks": self.server.checks, "transfers": self.server.transfers[:],
                                  "connections": self.server.connections, "connected": len(self.server.sockets),
                                  "peakConnections": self.server.peak_connections,
                                  "dispatched": self.server.dispatched,
                                  "remoteCapabilities": self.server.remote_capabilities})
        return super().do_GET()

    def do_POST(self):
        route = urlsplit(self.path)
        if route.path == "/fixture/events":
            frames = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
            with self.server.lock:
                for socket in self.server.sockets:
                    for frame in frames:
                        socket.put(frame)
                        self.server.dispatched += 1
            return self.reply(204)
        if route.path == "/Sessions/Capabilities/Full":
            if not self.authorized():
                return self.reply(401)
            self.rfile.read(int(self.headers.get("Content-Length", "0")))
            with self.server.lock:
                self.server.remote_capabilities += 1
            return self.reply(204)
        return super().do_POST()

    def relay(self, route):
        emby = self.server.provider == "emby"
        expected_path = "/embywebsocket" if emby else "/socket"
        token_key = "api_key" if emby else "ApiKey"
        authorization = self.headers.get("Authorization", "")
        device = re.search(r'(?:^|,\s*)DeviceId="([^"]+)"', authorization)
        secret = self.headers.get("Sec-WebSocket-Key")
        if (not self.authorized() or not authorization.startswith("Emby " if emby else "MediaBrowser ")
                or not device or not secret or route.path != expected_path
                or self.headers.get("Upgrade", "").lower() != "websocket"
                or parse_qs(route.query) != {token_key: [TOKEN], "deviceId": [device.group(1)]}):
            return self.reply(403)

        accept = b64encode(sha1((secret + RELAY["MAGIC"]).encode()).digest()).decode()
        self.send_response(101)
        self.send_header("Connection", "Upgrade")
        self.send_header("Upgrade", "websocket")
        self.send_header("Sec-WebSocket-Accept", accept)
        self.end_headers()
        self.close_connection = True
        queue = Queue()
        with self.server.lock:
            self.server.sockets.add(queue)
            self.server.connections += 1
            self.server.peak_connections = max(self.server.peak_connections, len(self.server.sockets))
        try:
            if emby:
                self.send_frame(1, b'{"MessageType":"ForceKeepAlive","Data":4}')
            while True:
                try:
                    self.send_frame(1, json.dumps(queue.get(timeout=0.1)).encode())
                except Empty:
                    pass
                if select([self.connection], [], [], 0)[0]:
                    opcode, data = self.read_frame()
                    if opcode in (None, 8):
                        return
                    if opcode == 9:
                        self.send_frame(10, data)
        except (OSError, ValueError):
            pass
        finally:
            with self.server.lock:
                self.server.sockets.remove(queue)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("provider", choices=["jellyfin", "emby"])
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", 0), ForegroundFixture) as server:
        server.movie = (ROOT / "Resources/Demo.mp4").read_bytes()
        server.premiere_media = False
        server.premiere_tracks = False
        server.lock = Lock()
        server.opened = datetime.now(timezone.utc)
        server.publications = []
        server.transfers = []
        server.checks = 0
        server.provider = args.provider
        server.sockets = set()
        server.connections = server.peak_connections = server.dispatched = server.remote_capabilities = 0
        print(f"MOONFIN_FOLLOWED_EVENTS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
