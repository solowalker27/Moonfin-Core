#!/usr/bin/env python3
"""Serve the authenticated Emby companion relay and preferences on loopback."""

from base64 import b64encode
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


SHARED = run_path(Path(__file__).with_name("run-seerr-notifications-fixture.py"))
PREFIX = "/relay/emby"
MAGIC = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


class Fixture(SHARED["Fixture"]):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        # The Emby handshake URL contains its authentication token.
        pass

    def do_GET(self):
        target = urlsplit(self.path)
        if not target.path.startswith(PREFIX + "/"):
            return self.reply(404)
        self.path = self.path.removeprefix(PREFIX)
        path = target.path.removeprefix(PREFIX)
        if path == "/fixture/receipt":
            with self.server.lock:
                return self.reply(200, {
                    "posts": self.server.posts[:],
                    "calls": self.server.calls[:],
                    "socketProfiles": sorted(self.server.sockets.values()),
                    "connections": self.server.connections,
                    "keepAlives": self.server.keep_alives,
                    "remoteCapabilities": self.server.capabilities[:],
                    "sseRequests": self.server.sse_requests,
                    "rejectedNotifications": self.server.rejected_notifications,
                })
        if path == "/Moonfin/Settings/Stream":
            with self.server.lock:
                self.server.sse_requests += 1
            return self.reply(501)
        if path == "/embywebsocket":
            return self.relay(parse_qs(target.query))
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        if not target.path.startswith(PREFIX + "/"):
            return self.reply(404)
        self.path = self.path.removeprefix(PREFIX)
        path = target.path.removeprefix(PREFIX)
        if path in ("/fixture/frame", "/fixture/disconnect"):
            raw = self.rfile.read(int(self.headers.get("Content-Length", "0")))
            frame = json.loads(raw) if raw else None
            with self.server.lock:
                for socket, profile in self.server.sockets.items():
                    if profile == "manager":
                        socket.put(frame)
            return self.reply(204)
        if path == "/Sessions/Capabilities/Full":
            profile = self.profile()
            raw = self.rfile.read(int(self.headers.get("Content-Length", "0")))
            enabled = json.loads(raw).get("SupportsMediaControl") if raw else None
            if profile is None or type(enabled) is not bool:
                return self.reply(403)
            with self.server.lock:
                self.server.capabilities.append(enabled)
            return self.reply(204)
        return super().do_POST()

    def relay(self, query):
        profile = self.profile()
        header = self.headers.get("Authorization", "")
        device = re.search(r'(?:^|,\s*)DeviceId="([^"]+)"', header)
        secret = self.headers.get("Sec-WebSocket-Key")
        if (profile is None or device is None or not header.startswith("Emby ") or not secret
                or self.headers.get("Upgrade", "").lower() != "websocket"
                or query != {"api_key": [f"fixture-{profile}"], "deviceId": [device.group(1)]}):
            with self.server.lock:
                self.server.rejected_notifications += 1
            return self.reply(403)

        accept = b64encode(sha1((secret + MAGIC).encode()).digest()).decode()
        self.send_response(101)
        self.send_header("Connection", "Upgrade")
        self.send_header("Upgrade", "websocket")
        self.send_header("Sec-WebSocket-Accept", accept)
        self.end_headers()
        self.close_connection = True
        queue = Queue()
        with self.server.lock:
            self.server.sockets[queue] = profile
            self.server.connections += 1
        try:
            self.send_frame(1, b'{"MessageType":"ForceKeepAlive","Data":2}')
            while True:
                try:
                    frame = queue.get(timeout=0.1)
                    if frame is None:
                        self.send_frame(8, (1000).to_bytes(2, "big"))
                        return
                    self.send_frame(1, json.dumps(frame).encode())
                except Empty:
                    pass
                if select([self.connection], [], [], 0)[0]:
                    opcode, data = self.read_frame()
                    if opcode in (None, 8):
                        return
                    if opcode == 1 and json.loads(data) == {"MessageType": "KeepAlive"}:
                        with self.server.lock:
                            self.server.keep_alives += 1
                    if opcode == 9:
                        self.send_frame(10, data)
        except (OSError, ValueError):
            pass
        finally:
            with self.server.lock:
                self.server.sockets.pop(queue, None)

    def send_frame(self, opcode, data):
        length = len(data)
        header = bytes((0x80 | opcode, length)) if length < 126 else bytes((0x80 | opcode, 126)) + length.to_bytes(2, "big")
        self.wfile.write(header + data)

    def read_frame(self):
        header = self.rfile.read(2)
        if len(header) != 2 or not header[1] & 0x80:
            return None, b""
        length = header[1] & 0x7F
        if length == 126:
            length = int.from_bytes(self.rfile.read(2), "big")
        if length > 8192:
            return None, b""
        mask = self.rfile.read(4)
        payload = self.rfile.read(length)
        if len(mask) != 4 or len(payload) != length:
            return None, b""
        return header[0] & 0x0F, bytes(value ^ mask[index % 4] for index, value in enumerate(payload))


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.preferences = dict(SHARED["INITIAL"])
        server.lock = Lock()
        server.calls = []
        server.posts = []
        server.sockets = {}
        server.connections = server.keep_alives = server.sse_requests = server.rejected_notifications = 0
        server.capabilities = []
        print(f"MOONFIN_EMBY_SEERR_NOTIFICATIONS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{PREFIX}", flush=True)
        server.serve_forever()
