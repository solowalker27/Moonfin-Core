#!/usr/bin/env python3
"""Serve an authorized Jellyfin receiver and record native remote commands."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import re
from threading import Lock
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
        elif target.path == "/fixture/search-commands" and self.server.search_enabled:
            with self.server.search_lock:
                self.reply(200, list(self.server.search_commands))
        elif not self.authorized():
            self.reply(401)
        elif target.path == "/Sessions" and parse_qs(target.query) == {"controllableByUserId": ["viewer"]}:
            identity = re.search(r'DeviceId="([^"]+)"', self.headers["Authorization"])
            devices = [
                {"Id": "receiver", "DeviceId": "fixture-tv", "DeviceName": "Fixture TV", "SupportsRemoteControl": True,
                 "SupportedCommands": ["MoveUp"], "NowPlayingItem": {"Id": "title", "Name": "Fixture Movie", "RunTimeTicks": 600000000},
                 "PlayState": {"PositionTicks": 30000000, "IsPaused": self.server.paused}},
                {"Id": "local", "DeviceId": identity.group(1), "DeviceName": "This iPhone", "SupportsRemoteControl": True},
            ]
            if self.server.search_enabled:
                devices[0]["Client"] = "Moonfin for tvOS"
                devices[0]["SupportedCommands"] += ["GoToSearch", "SendString"]
                devices.extend([
                    {"Id": "explicit", "DeviceId": "fixture-standard", "DeviceName": "Standard TV", "Client": "Standard",
                     "Capabilities": {"SupportedCommands": ["GoToSearch", "SendString"]}},
                    {"Id": "partial", "DeviceId": "fixture-partial", "DeviceName": "Partial TV",
                     "SupportedCommands": ["GoToSearch"]},
                ])
            self.reply(200, devices)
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
        elif self.server.search_enabled and self.path in ("/Sessions/receiver/Command", "/Sessions/explicit/Command"):
            self.search_command(data)
        else:
            self.reply(404)

    def search_command(self, data):
        destination = self.path.split("/")[2]
        body = json.loads(data)
        command = body.get("Name")
        arguments = body.get("Arguments") or {}
        expected = {
            ("receiver", "GoToSearch"): {"MoonfinInputId"},
            ("receiver", "SendString"): {"String", "MoonfinInputId", "MoonfinRevision"},
            ("explicit", "GoToSearch"): set(),
            ("explicit", "SendString"): {"String"},
        }.get((destination, command))
        if expected is None or set(arguments) != expected:
            return self.reply(422)
        with self.server.search_lock:
            self.server.search_commands.append({"destination": destination, "name": command, "arguments": arguments})
        self.reply(204)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--search", action="store_true")
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.paused = False
        server.commands = []
        server.search_enabled = args.search
        server.search_lock = Lock()
        server.search_commands = []
        key = "MOONFIN_REMOTE_SEARCH_FIXTURE_URL" if args.search else "MOONFIN_REMOTE_CONTROL_FIXTURE_URL"
        print(f"{key}=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
