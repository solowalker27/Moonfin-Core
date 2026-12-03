#!/usr/bin/env python3
"""Serve an authorized Jellyfin receiver and record native remote commands."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import re
from urllib.parse import parse_qs, urlsplit


class Fixture(BaseHTTPRequestHandler):
    def reply(self, code, payload=None):
        data = json.dumps(payload).encode() if payload is not None else b""
        self.send_response(code)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(data)

    def authorized(self):
        return 'Token="remote-fixture-token"' in self.headers.get("Authorization", "")

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/System/Info/Public":
            self.reply(200, {"ServerName": "Remote Fixture"})
        elif target.path == "/fixture/commands":
            self.reply(200, self.server.commands)
        elif not self.authorized():
            self.reply(401)
        elif target.path == "/Sessions" and parse_qs(target.query) == {"controllableByUserId": ["viewer"]}:
            identity = re.search(r'DeviceId="([^"]+)"', self.headers["Authorization"])
            self.reply(200, [
                {"Id": "receiver", "DeviceId": "fixture-tv", "DeviceName": "Fixture TV", "SupportsRemoteControl": True,
                 "SupportedCommands": ["MoveUp"], "NowPlayingItem": {"Id": "title", "Name": "Fixture Movie", "RunTimeTicks": 600000000},
                 "PlayState": {"PositionTicks": 30000000, "IsPaused": self.server.paused}},
                {"Id": "local", "DeviceId": identity.group(1), "DeviceName": "This iPhone", "SupportsRemoteControl": True},
            ])
        elif target.path.endswith("/Latest"):
            self.reply(200, [])
        elif target.path.startswith(("/Users/", "/Shows/", "/UserItems/")):
            self.reply(200, {"Items": [], "TotalRecordCount": 0})
        else:
            self.reply(404)

    def do_POST(self):
        data = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        if self.path == "/Users/AuthenticateByName" and data and json.loads(data) == {"Username": "viewer", "Pw": ""}:
            self.reply(200, {"User": {"Id": "viewer", "Name": "Viewer"}, "AccessToken": "remote-fixture-token"})
        elif not self.authorized():
            self.reply(401)
        elif self.path in ("/Sessions/receiver/Playing/Pause", "/Sessions/receiver/Playing/Unpause"):
            command = self.path.rsplit("/", 1)[1]
            self.server.paused = command == "Pause"
            self.server.commands.append(command)
            self.reply(204)
        elif self.path == "/Sessions/receiver/Command" and data and json.loads(data) == {"Name": "MoveUp"}:
            self.server.commands.append("MoveUp")
            self.reply(204)
        else:
            self.reply(404)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.paused = False
        server.commands = []
        print(f"MOONFIN_REMOTE_CONTROL_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
