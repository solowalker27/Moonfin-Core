#!/usr/bin/env python3
"""Isolated Jellyfin origins for Apple TV’s server recall form."""
from argparse import ArgumentParser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from threading import Lock
from urllib.parse import urlsplit


EAST_ID = "a" * 32
WEST_ID = "b" * 32
VIEWER_ID = "c" * 32
VIEWER = "Remote Fixture Viewer"
PASSWORD = "fixture-only-password"


class Fixture(BaseHTTPRequestHandler):
    def send_json(self, payload, status=200):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def track(self, key, value):
        with self.server.lock:
            self.server.receipt[key].append(value)

    def origin(self):
        path = urlsplit(self.path).path
        _, _, suffix = path.partition("/")
        scope, _, route = suffix.partition("/")
        return scope, "/" + route

    def do_GET(self):
        if self.path == "/fixture/state":
            with self.server.lock:
                return self.send_json(self.server.receipt)
        scope, route = self.origin()
        if scope not in ("east", "west"):
            return self.send_json({}, 404)
        if route == "/System/Info/Public":
            return self.send_json({"ServerName": f"{scope.capitalize()} Jellyfin Fixture", "Version": "12.4.0"})
        if route == "/Moonfin/Pin":
            return self.send_json({"enabled": False})
        accounts = {"east": [(EAST_ID, "fixture-east-saved-token")],
                    "west": [(WEST_ID, "fixture-west-saved-token"), (VIEWER_ID, "fixture-west-fresh-token")]}
        header = self.headers.get("Authorization", "")
        user = next((identifier for identifier, token in accounts[scope] if f'Token="{token}"' in header), None)
        if user is None:
            self.track("invalid", {"scope": scope, "route": route})
            return self.send_json({}, 401)
        if route == f"/Users/{user}/Views":
            self.track("views", {"scope": scope, "id": user})
        return self.send_json({"Items": [], "TotalRecordCount": 0})

    def do_POST(self):
        scope, route = self.origin()
        if route != "/Users/AuthenticateByName":
            return self.send_json({}, 404)
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        accepted = scope == "west" and body.get("Username") == VIEWER and body.get("Pw") == PASSWORD
        self.track("authentication", {"scope": scope, "accepted": accepted})
        if not accepted:
            return self.send_json({}, 401)
        self.send_json({"User": {"Id": VIEWER_ID, "Name": VIEWER}, "AccessToken": "fixture-west-fresh-token"})


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    with ThreadingHTTPServer(("127.0.0.1", parser.parse_args().port), Fixture) as server:
        server.lock = Lock()
        server.receipt = {key: [] for key in ("authentication", "views", "invalid")}
        print(f"http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
