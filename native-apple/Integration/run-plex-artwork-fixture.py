#!/usr/bin/env python3
"""Serve synthetic Plex artwork and a distinct public image host on loopback."""

import runpy
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Lock, Thread
from urllib.parse import parse_qs, urlsplit


FOLDER = Path(__file__).parent
ACTIVITY = runpy.run_path(str(FOLDER / "run-plex-home-activity-fixture.py"))
IMAGE = runpy.run_path(str(FOLDER / "run-remote-artwork-fixture.py"))["image"]
BASE = ACTIVITY["BASE"]
TOKEN = ACTIVITY["TOKEN"]
DEVICE = ACTIVITY["DEVICE"]
ITEM = "/library/metadata/41"
LOCAL_KEY = "metadata://art/fixture-local"
LOCAL_THUMB = ITEM + "/file?url=" + LOCAL_KEY
LOCK = Lock()


class PublicPreview(BaseHTTPRequestHandler):
    previews = []
    credentialed = []

    def do_GET(self):
        target = urlsplit(self.path)
        with LOCK:
            self.previews.append(target.path)
            if (TOKEN in self.path or any(self.headers.get(name) for name in (
                    "Authorization", "Cookie", "X-Plex-Token", "X-Plex-Client-Identifier"))):
                self.credentialed.append(target.path)
                return self.send_error(422)
        if target.path not in {"/old.png", "/new.png"}:
            return self.send_error(404)
        IMAGE(self, declares_length=False)


class Fixture(ACTIVITY["PlexHomeActivity"]):
    def public_url(self, name):
        return f"{self.server.public_base}/{name}.png?sig=sample%2Braw+tail&size=original"

    def authorized(self):
        return (self.headers.get("X-Plex-Token") == TOKEN and self.headers.get("X-Plex-Client-Identifier") == DEVICE
                and not self.headers.get("Authorization"))

    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path.removeprefix(BASE)
        if route.path == BASE + "/fixture/plex-artwork":
            with LOCK:
                return self.data({"expectedURL": self.public_url("new"), "applied": self.server.applied,
                                  "publicPreviews": PublicPreview.previews, "credentialed": PublicPreview.credentialed,
                                  "localPreviews": self.server.local_previews, "unexpectedWrites": self.server.unexpected_writes})
        if route.path == BASE + "/fixture/replace-artwork":
            with LOCK:
                self.server.replaced = True
                return self.data({})
        if route.path in {BASE + "/fixture/deny-artwork-owner", BASE + "/fixture/restore-artwork-owner"}:
            with LOCK:
                self.server.denied = route.path.endswith("/deny-artwork-owner")
                return self.data({})
        if path == "/myplex/account":
            if not self.authorized():
                return self.reply(401)
            if self.server.denied:
                return self.reply(403)
            return self.data({"MyPlex": {"signInState": "ok"}})
        if path == "/photo/:/transcode":
            query = parse_qs(route.query)
            if not self.authorized() or query.get("url") != [LOCAL_THUMB]:
                return self.reply(403)
            with LOCK:
                self.server.local_previews.append(LOCAL_THUMB)
            return IMAGE(self)
        if path in {ITEM + "/posters", ITEM + "/arts", ITEM + "/clearLogos"}:
            if not self.authorized() or self.server.denied:
                return self.reply(403)
            if path != ITEM + "/arts":
                return self.container()
            with LOCK:
                name = "new" if self.server.replaced else "old"
                label = "New Provider" if self.server.replaced else "Old Provider"
                return self.container([
                    {"ratingKey": LOCAL_KEY, "thumb": LOCAL_THUMB, "provider": "Local Store"},
                    {"ratingKey": self.public_url(name), "thumb": self.public_url(name), "provider": label},
                ])
        return super().do_GET()

    def do_PUT(self):
        route = urlsplit(self.path)
        with LOCK:
            expected_url = self.public_url("new")
            if (route.path == BASE + ITEM + "/art" and self.authorized() and not self.server.denied
                    and self.server.replaced and parse_qs(route.query) == {"url": [expected_url]}):
                self.server.applied.append({"category": "Backdrop", "url": expected_url})
                return self.reply(200)
            self.server.unexpected_writes.append(route.path)
        return self.reply(422)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), PublicPreview) as public:
        worker = Thread(target=public.serve_forever, daemon=True)
        worker.start()
        try:
            with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
                server.lock = LOCK
                server.public_base = f"http://127.0.0.1:{public.server_port}"
                server.movie = b""
                server.activity = ACTIVITY["ACTIVITY"]
                server.playing = {}
                server.parts = []
                server.paths = []
                server.denied_details = []
                server.unauthorized = []
                server.replaced = False
                server.denied = False
                server.applied = []
                server.local_previews = []
                server.unexpected_writes = []
                print(f"MOONFIN_PLEX_HOME_ACTIVITY_URL=http://127.0.0.1:{server.server_port}{BASE}", flush=True)
                server.serve_forever()
        finally:
            public.shutdown()
            worker.join()
