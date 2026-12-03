#!/usr/bin/env python3
"""Serve a protected Moonbase Watch Party for the native membership UI test."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from threading import Lock
from time import sleep
from urllib.parse import parse_qs, urlsplit


class WatchPartyFixture(BaseHTTPRequestHandler):
    lock = Lock()
    state = {"member": False}
    prefix = "/Moonfin/WatchParty"

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/System/Info/Public":
            self.reply({"ServerName": "Watch Party Fixture"})
            return
        if not self.authorized():
            self.send_error(401)
            return
        if target.path == self.prefix + "/Config":
            self.reply({"enabled": True})
        elif target.path == self.prefix + "/Rooms":
            with self.lock:
                self.reply({"rooms": [{
                    "room_id": "protected", "host_name": "Maya", "member_count": 2,
                    "phase": "lobby", "content_title": "The Lighthouse",
                    "has_pin": True, "is_member": self.state["member"], "created_at": "2026-11-09T21:00:00Z",
                }]})
        elif target.path == self.prefix + "/Rooms/protected/Events":
            if not self.member_authorized():
                return
            query = parse_qs(target.query)
            cursor = int(query.get("cursor", ["0"])[0])
            if cursor == 0:
                self.reply({"cursor": 1, "messages": [{"type": "snapshot", "room": self.room(1)}]})
            elif cursor == 1:
                self.reply({"cursor": 2, "messages": [{"type": "snapshot", "room": self.room(2)}]})
            else:
                sleep(1)
                self.reply({"cursor": 2, "messages": []})
        else:
            self.reply({"Items": [], "TotalRecordCount": 0})

    def do_POST(self):
        payload = self.read_body()
        if self.path == "/Users/AuthenticateByName":
            if payload == {"Username": "viewer", "Pw": "fixture-password"}:
                self.reply({"AccessToken": "party-user-token", "User": {"Id": "viewer", "Name": "Sam"}})
            else:
                self.send_error(401)
        elif not self.authorized():
            self.send_error(401)
        elif self.path == self.prefix + "/Join":
            if self.headers.get("X-Moonfin-Room-Token") is not None or payload.get("room_id") != "protected":
                self.send_error(422)
            elif payload.get("pin") != "4821":
                self.reply({"code": "wrong_pin", "message": "Wrong PIN"}, status=403)
            else:
                with self.lock:
                    self.state["member"] = True
                self.reply({"room": self.room(1), "token": "party-room-token"})
        elif self.path == self.prefix + "/Rooms/protected/Leave":
            if self.member_authorized():
                with self.lock:
                    self.state["member"] = False
                self.send_response(204)
                self.end_headers()
        else:
            self.send_error(404)

    def authorized(self):
        return 'Token="party-user-token"' in self.headers.get("Authorization", "")

    def member_authorized(self):
        with self.lock:
            member = self.state["member"]
        if self.headers.get("X-Moonfin-Room-Token") == "party-room-token" and member:
            return True
        self.reply({"code": "removed"}, status=403)
        return False

    @staticmethod
    def room(generation):
        members = [
            {"profile_id": "maya", "display_name": "Maya", "is_host": True, "connected": True},
            {"profile_id": "sam", "display_name": "Sam", "is_self": True, "connected": True},
        ]
        if generation > 1:
            members.append({"profile_id": "jordan", "display_name": "Jordan", "connected": True})
        return {
            "room_id": "protected", "code": "K7Q29M", "phase": "lobby",
            "self_role": "guest", "generation": generation, "has_pin": True, "members": members,
        }

    def read_body(self):
        return json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")

    def reply(self, value, status=200):
        data = json.dumps(value).encode()
        try:
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), WatchPartyFixture) as server:
        print(f"MOONFIN_WATCH_PARTY_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
