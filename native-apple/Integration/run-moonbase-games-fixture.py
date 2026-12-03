#!/usr/bin/env python3
"""Serve a synthetic Jellyfin, Moonbase Games and RomM flow on loopback."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from threading import Lock
from urllib.parse import parse_qs, unquote, urlsplit


TOKEN = "fixture-games-token"
PENDING_CODE = "ABCD1234"
GAME = {
    "id": "fox",
    "title": "Forest Fox",
    "system": "Nintendo Entertainment System",
    "core": "fceumm",
    "fileName": "forest-fox.nes",
    "year": 1989,
    "players": 2,
    "genre": "Adventure",
    "developer": "Fixture Studio",
    "sizeBytes": 32768,
    "overview": "A short adventure through the woods.",
}


class GameFixture(BaseHTTPRequestHandler):
    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == "/System/Info/Public":
            self.respond(200, {"ServerName": "Moonbase Games Fixture"})
        elif url.path == "/Moonfin/Games/Libraries" and self.authorized():
            self.respond(200, [{"id": "retro", "name": "Retro Library"}])
        elif url.path == "/Moonfin/Games/retro/Systems" and self.authorized():
            self.respond(200, [{"id": "nes", "name": "Nintendo Entertainment System", "core": "fceumm", "gameCount": 2}])
        elif url.path == "/Moonfin/Games/retro/Games" and self.authorized():
            if parse_qs(url.query) != {"system": ["nes"]}:
                self.respond(400, {})
                return
            self.respond(200, [GAME, {"id": "owl", "title": "Night Owl", "system": "nes", "core": "fceumm"}])
        elif url.path == "/Moonfin/Games/retro/Games/fox" and self.authorized():
            self.respond(200, GAME)
        elif url.path == "/Moonfin/Games/retro/Rom/fox" and self.authorized():
            self.respond_bytes(b"repository game fixture", "application/octet-stream")
        elif url.path == "/Moonfin/Games/retro/Rom/redirect" and self.authorized():
            self.send_response(302)
            self.send_header("Location", "/Moonfin/Games/retro/Rom/fox")
            self.send_header("Content-Length", "0")
            self.end_headers()
        elif (key := self.save_key(url)) and self.authorized():
            with self.server.state_lock:
                blob = self.server.saves.get(key)
            if blob is None:
                self.respond(404, {})
            else:
                self.respond_bytes(blob, "application/octet-stream")
        elif url.path == "/Moonfin/Games/Romm/Account" and self.authorized():
            with self.server.state_lock:
                if self.server.status == "pending":
                    self.server.checks += 1
                    if self.server.checks >= 2:
                        self.server.status = "linked"
                result = self.account()
            self.respond(200, result)
        elif url.path.startswith("/Moonfin/Games") and not self.authorized():
            self.respond(401, {})
        elif url.path.endswith(("/Resume", "/NextUp", "/Latest", "/Views")):
            self.respond(200, {"Items": [], "TotalRecordCount": 0})
        else:
            self.respond(404, {})

    def do_POST(self):
        if self.path == "/Users/AuthenticateByName":
            try:
                credentials = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
            except ValueError:
                self.respond(400, {})
                return
            if credentials not in ({"Username": "viewer", "Pw": ""}, {"Username": "viewer", "Pw": "fixture-password"}):
                self.respond(401, {})
                return
            self.respond(200, {"User": {"Id": "games-viewer", "Name": "viewer"}, "AccessToken": TOKEN})
        elif self.path == "/Moonfin/Games/Romm/Account" and self.authorized():
            with self.server.state_lock:
                self.server.status = "pending"
                self.server.checks = 0
                result = self.account()
            self.respond(200, result)
        else:
            self.respond(404, {})

    def do_DELETE(self):
        if self.path == "/Moonfin/Games/Romm/Account" and self.authorized():
            with self.server.state_lock:
                self.server.status = "idle"
                result = self.account()
            self.respond(200, result)
        else:
            self.respond(404, {})

    def do_PUT(self):
        key = self.save_key(urlsplit(self.path))
        if key is None or not self.authorized():
            self.respond(401, {})
            return
        size = int(self.headers.get("Content-Length", "0"))
        if not (1 <= size <= 32 * 1024 * 1024) or self.headers.get("Content-Type") != "application/octet-stream":
            self.respond(400, {})
            return
        with self.server.state_lock:
            self.server.saves[key] = self.rfile.read(size)
        self.respond_bytes(b"", "application/octet-stream", status=204)

    @staticmethod
    def save_key(url):
        prefix = "/Moonfin/Games/Saves/"
        identifier = unquote(url.path[len(prefix):]) if url.path.startswith(prefix) else ""
        kind = parse_qs(url.query).get("kind", ["state"])[0]
        if identifier and kind in ("state", "sram"):
            return identifier, kind
        return None

    def authorized(self):
        return f'Token="{TOKEN}"' in self.headers.get("Authorization", "")

    def account(self):
        result = {"available": True, "linked": self.server.status == "linked"}
        if self.server.status == "linked":
            result["username"] = "fixture-viewer"
        elif self.server.status == "pending":
            url = f"http://127.0.0.1:{self.server.server_address[1]}/pair/device"
            result["pending"] = {
                "userCode": PENDING_CODE,
                "verificationUrl": url,
                "verificationUrlComplete": f"{url}?code={PENDING_CODE}",
                "intervalSeconds": 2,
            }
        return result

    def respond(self, status, payload):
        data = json.dumps(payload).encode("utf-8")
        self.respond_bytes(data, "application/json", status=status)

    def respond_bytes(self, data, content_type, status=200):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    arguments = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", arguments.port), GameFixture) as server:
        server.state_lock = Lock()
        server.status = "idle"
        server.checks = 0
        server.saves = {}
        print(f"MOONFIN_GAMES_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
