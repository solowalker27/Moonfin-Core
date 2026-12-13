#!/usr/bin/env python3
"""Exercise a stock-Silo room lobby over scoped HTTP and a disposable WebSocket."""

import base64
import hashlib
import json
import runpy
import struct
import time
import uuid
from pathlib import Path
from threading import Lock
from urllib.parse import urlsplit

BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
PREFIX = "/api/v2/watch-together"
PROTOCOL = "silo.room.v2"
GUEST_ROOM = "277037a0-b1ca-4cf7-8e87-e66baa653701"
WRONG_ROOM = "277037a0-b1ca-4cf7-8e87-e66baa653702"
LOCK = Lock()
STATE = {"available": True, "hostID": None, "created": [], "joined": [], "ended": [],
         "tickets": [], "handshakes": [], "disconnected": [], "rejected": []}
TICKETS = {}


def member(identifier, name, host, own):
    return {"user_id": "viewer" if own else "room-peer", "profile_id": identifier, "display_name": name,
            "is_host": host, "is_self": own, "connected": True, "lobby_ready": False}


def room(room_id, host, connected=False):
    members = []
    if connected:
        members = [member("fixture-family", "Family", host, True),
                   member("provider-peer", "Remote Guest" if host else "Remote Host", not host, False)]
    return {"room_id": room_id, "phase": "lobby" if host else "playing", "playback_state": "idle" if host else "paused",
            "selection_mode": "host_pick", "selection_revision": 0, "generation": 1, "code": "HOST1234" if host else "JOIN1234",
            "guest_control_policy": "host_only", "is_paused": True, "anchor_position_seconds": 0,
            "anchor_updated_at": "2026-01-02T03:04:05.000Z", "member_count": len(members),
            "host_connected": connected, "self_role": "host" if host else "guest",
            "self_can_control_transport": host, "self_can_manage_room": host, "self_ignore_wait": False,
            "members": members}


class Fixture(BASE["Fixture"]):
    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/fixture/watch-together":
            with LOCK:
                return self.json(STATE)
        if target.path in {"/fixture/disable-watch-together", "/fixture/enable-watch-together"}:
            with LOCK:
                STATE["available"] = target.path == "/fixture/enable-watch-together"
                return self.response(204)
        if target.path.startswith(PREFIX + "/rooms/") and target.path.endswith("/ws"):
            return self.open_socket(target)
        if target.path == PREFIX + "/capabilities":
            with LOCK:
                if not self.primary():
                    return self.reject("capabilities")
                available = STATE["available"]
                return self.json({"state": "available" if available else "disabled", "allowed": available,
                                  "socket_protocol": PROTOCOL, "revision": "fixture",
                                  "max_member_state_ids": 12, "member_state": True, "lobby_ready": True,
                                  "staged_selection": True, "connection_replaced": True, "selection_mode_switch": True,
                                  "picker": True, "vote_host_override": True, "stop_playback": True})
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if not path.startswith(PREFIX + "/"):
            return super().do_POST()
        body = self.body()
        with LOCK:
            if not self.primary() or not STATE["available"]:
                return self.reject(path)
            if path == PREFIX + "/rooms":
                try:
                    id_value = str(uuid.UUID(body["room_id"]))
                except (ValueError, KeyError, TypeError):
                    return self.reject("bad create identity")
                if set(body) != {"room_id", "selection_mode"} or body["selection_mode"] != "host_pick":
                    return self.reject("bad create payload")
                STATE["hostID"] = id_value
                STATE["created"].append(body)
                return self.json({"room": self.room_snapshot(id_value, True), "room_access_token": "host-room-proof"}, 201)
            if path == PREFIX + "/join":
                if body != {"code": "JOIN1234"}:
                    return self.reject("bad join payload")
                STATE["joined"].append(body)
                return self.json({"room": self.room_snapshot(GUEST_ROOM, False), "room_access_token": "guest-room-proof"})
            if path.endswith("/ws-ticket"):
                room_id = path.split("/")[-2]
                expected = {STATE["hostID"]: "host-room-proof", GUEST_ROOM: "guest-room-proof"}
                if not expected.get(room_id) or self.headers.get("X-Room-Token") != expected[room_id] or body:
                    return self.reject("bad room proof")
                ticket = str(uuid.uuid4())
                TICKETS[ticket] = room_id
                STATE["tickets"].append(room_id)
                return self.json({"ticket": ticket, "protocol": PROTOCOL, "expires_in": 30, "max_connection_seconds": 300})
            return self.reject(path)

    def do_DELETE(self):
        path = urlsplit(self.path).path
        if not path.startswith(PREFIX + "/"):
            return super().do_DELETE()
        with LOCK:
            room_id = path.rsplit("/", 1)[-1]
            if not self.primary() or room_id != STATE["hostID"]:
                return self.reject("unexpected room deletion")
            STATE["ended"].append(room_id)
            return self.response(204)

    def primary(self):
        return self.has_profile() and self.headers.get("X-Profile-Id") == "fixture-family"

    def reject(self, detail):
        STATE["rejected"].append(detail)
        return self.response(403)

    def open_socket(self, target):
        room_id = target.path.split("/")[-2]
        protocols = [value.strip() for value in self.headers.get("Sec-WebSocket-Protocol", "").split(",")]
        key = self.headers.get("Sec-WebSocket-Key")
        with LOCK:
            prefix = "silo.ticket."
            ticket = protocols[1][len(prefix):] if len(protocols) == 2 and protocols[1].startswith(prefix) else None
            sensitive = ("Authorization", "Cookie", "X-Room-Token", "X-Profile-Id", "X-Profile-Token")
            if (not key or target.query or protocols[0] != PROTOCOL
                    or any(self.headers.get(header) for header in sensitive)):
                return self.reject("invalid socket credential or origin")
            host = self.accept_socket_member(ticket, room_id)
            if host is None:
                return self.reject("incorrect room ticket")
            STATE["handshakes"].append(room_id)
        accept = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
        self.send_response(101)
        self.send_header("Upgrade", "websocket")
        self.send_header("Connection", "Upgrade")
        self.send_header("Sec-WebSocket-Accept", accept)
        self.send_header("Sec-WebSocket-Protocol", PROTOCOL)
        self.end_headers()
        self.close_connection = True
        self.socket_connected(room_id, host)
        wrong = self.room_snapshot(WRONG_ROOM, host, True)
        peer = next((member for member in wrong["members"] if not member["is_self"]), None)
        if peer is not None:
            peer["display_name"] = "Wrong Room Member"
        self.send_frame(1, json.dumps({"type": "snapshot", "room": wrong}).encode())
        time.sleep(0.15)
        self.send_frame(1, json.dumps({"type": "snapshot", "room": self.room_snapshot(room_id, host, True)}).encode())
        self.connection.settimeout(55)
        try:
            while header := self.rfile.read(2):
                opcode, size = header[0] & 15, header[1] & 127
                if size == 126:
                    size = struct.unpack("!H", self.rfile.read(2))[0]
                elif size == 127:
                    size = struct.unpack("!Q", self.rfile.read(8))[0]
                mask = self.rfile.read(4) if header[1] & 128 else b""
                payload = self.rfile.read(size)
                if mask:
                    payload = bytes(value ^ mask[i % 4] for i, value in enumerate(payload))
                if opcode == 8:
                    with LOCK:
                        STATE["disconnected"].append({"id": room_id, "code": int.from_bytes(payload[:2], "big")})
                    self.send_frame(8, payload)
                    break
                if opcode == 1:
                    self.socket_message(room_id, host, payload)
                if opcode == 9:
                    self.send_frame(10, payload)
        except (TimeoutError, OSError):
            pass
        finally:
            self.socket_disconnected(room_id, host)

    def accept_socket_member(self, ticket, room_id):
        if TICKETS.pop(ticket, None) == room_id:
            return room_id == STATE["hostID"]
        return None

    def socket_connected(self, room_id, host):
        pass

    def socket_disconnected(self, room_id, host):
        pass

    def room_snapshot(self, room_id, host, connected=False):
        return room(room_id, host, connected)

    def socket_message(self, room_id, host, payload):
        pass

    def send_frame(self, opcode, payload):
        if len(payload) < 126:
            self.wfile.write(bytes((128 | opcode, len(payload))) + payload)
        else:
            self.wfile.write(bytes((128 | opcode, 126)) + struct.pack("!H", len(payload)) + payload)
        self.wfile.flush()


if __name__ == "__main__":
    main = BASE["main"]
    main.__globals__["Fixture"] = Fixture
    main()
