#!/usr/bin/env python3
"""Serve a synthetic Jellyfin, Moonbase Games and RomM flow on loopback."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from io import BytesIO
import json
from threading import Lock
from urllib.parse import parse_qs, unquote, urlsplit
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile


TOKEN = "fixture-games-token"
PENDING_CODE = "ABCD1234"
FIRMWARE = b"synthetic BIOS"
BIOS = {"id": "fixture-bios", "fileName": "scph5501.bin", "sizeBytes": len(FIRMWARE)}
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
    "bios": [BIOS],
}
OWL = {"id": "owl", "title": "Night Owl", "system": "nes", "core": "fceumm",
       "overview": "Explore the treetops after dark."}
DISC = {"id": "earth", "title": "Planet Earth", "system": "PlayStation", "core": "psx", "fileName": "Earth.m3u", "bios": [BIOS]}
BAD_DISC = {"id": "bad-disc", "title": "Incomplete Disc", "system": "PlayStation", "core": "psx", "fileName": "Bad.cue"}


ANALOG_GAME = {"id": "analog-quest", "title": "Analog Quest", "system": "PlayStation", "core": "psx",
               "fileName": "analog-quest.iso", "overview": "A generated analog input fixture."}


class StreamingBuffer(BytesIO):
    def seek(self, *_):
        raise OSError("This archive is streamed")


def disc_archive(unsafe=False):
    stream = StreamingBuffer()
    with ZipFile(stream, "w", compression=ZIP_STORED) as archive:
        if unsafe:
            archive.writestr("Bad.cue", 'FILE "../unsafe.bin" BINARY\n  TRACK 01 MODE2/2352\n')
            archive.writestr("track.bin", b"generated track")
        else:
            archive.writestr("Earth.m3u", "#EXTM3U\nDisc 1/main.cue\nDisc 2/main.cue\n")
            for disc in (1, 2):
                archive.writestr(f"Disc {disc}/main.cue", 'FILE "track.bin" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n')
            archive.writestr("Disc 1/track.bin", b"generated first track")
            archive.writestr("Disc 2/track.bin", b"generated second track" * 20_000, compress_type=ZIP_DEFLATED)
    return stream.getvalue()


class GameFixture(BaseHTTPRequestHandler):
    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == "/System/Info/Public":
            self.respond(200, {"ServerName": "Moonbase Games Fixture"})
        elif url.path == "/_fixture/recent-requests":
            with self.server.state_lock:
                requests = dict(self.server.recent_requests)
            self.respond(200, requests)
        elif url.path == "/Moonfin/Games/Libraries" and self.authorized():
            self.respond(200, [{"id": "retro", "name": "Retro Library"}])
        elif url.path == "/Moonfin/Games/retro/Recent" and self.authorized():
            query = parse_qs(url.query)
            mode = query.get("sort", [""])[0]
            if mode not in ("added", "released") or query != {"sort": [mode], "limit": ["16"]}:
                self.respond(400, {})
                return
            with self.server.state_lock:
                key = f"retro:{mode}"
                self.server.recent_requests[key] = self.server.recent_requests.get(key, 0) + 1
            game = GAME if mode == "added" else OWL
            self.respond(200, [{key: value for key, value in game.items() if key != "overview"}])
        elif url.path == "/Moonfin/Games/retro/Systems" and self.authorized():
            self.respond(200, [
                {"id": "nes", "name": "Nintendo Entertainment System", "core": "fceumm", "gameCount": 2},
                {"id": "psx", "name": "PlayStation", "core": "pcsx_rearmed", "gameCount": 1},
            ])
        elif url.path == "/Moonfin/Games/retro/Games" and self.authorized():
            query = parse_qs(url.query)
            if query == {"system": ["nes"]}:
                self.respond(200, [GAME, {key: value for key, value in OWL.items() if key != "overview"}])
            elif query == {"system": ["psx"]}:
                self.respond(200, [ANALOG_GAME])
            else:
                self.respond(400, {})
        elif url.path == "/Moonfin/Games/retro/Games/analog-quest" and self.authorized():
            self.respond(200, ANALOG_GAME)
        elif url.path == "/Moonfin/Games/retro/Rom/analog-quest" and self.authorized():
            self.respond_bytes(b"synthetic analog input fixture", "application/octet-stream")
        elif url.path == "/Moonfin/Games/retro/Games/fox" and self.authorized():
            self.respond(200, GAME)
        elif url.path == "/Moonfin/Games/retro/Games/owl" and self.authorized():
            self.respond(200, OWL)
        elif url.path == "/Moonfin/Games/retro/Games/earth" and self.authorized():
            self.respond(200, DISC)
        elif url.path == "/Moonfin/Games/retro/Games/bad-disc" and self.authorized():
            self.respond(200, BAD_DISC)
        elif url.path == "/Moonfin/Games/retro/Rom/fox" and self.authorized():
            self.respond_bytes(b"repository game fixture", "application/octet-stream")
        elif url.path == "/Moonfin/Games/retro/Rom/earth" and self.authorized():
            self.respond_bytes(disc_archive(), "application/zip")
        elif url.path == "/Moonfin/Games/retro/Rom/bad-disc" and self.authorized():
            self.respond_bytes(disc_archive(unsafe=True), "application/zip")
        elif url.path == "/Moonfin/Games/retro/Bios/fixture-bios" and self.authorized():
            self.respond_bytes(FIRMWARE, "application/octet-stream")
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
        if identifier and kind in ("state", "sram", "settings"):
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
        server.recent_requests = {}
        print(f"MOONFIN_GAMES_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
