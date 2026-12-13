#!/usr/bin/env python3
"""Serve disposable Silo artwork data and a separate credential-free preview host."""

import runpy
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Lock, Thread
from urllib.parse import parse_qs, urlsplit

FOLDER = Path(__file__).parent
BASE = runpy.run_path(str(FOLDER / "run-silo-fixture.py"))
IMAGE = runpy.run_path(str(FOLDER / "run-remote-artwork-fixture.py"))["image"]

ITEM = "/api/v2/admin/items/movie-fixture"
LOCK = Lock()
STATE = {"role": "admin", "kind": "movie", "revision": 0, "applied": [], "previews": [],
         "rejected": [], "writes": [], "routes": [], "profiles": [], "accountReads": 0}


class PublicPreview(BaseHTTPRequestHandler):
    def do_GET(self):
        target = urlsplit(self.path)
        with LOCK:
            STATE["previews"].append(self.path)
            if "fixture-access" in self.path or "fixture-proof" in self.path or any(
                    self.headers.get(name) for name in ("Authorization", "Cookie", "X-Profile-Id", "X-Profile-Token")):
                STATE["rejected"].append(self.path)
                return self.send_error(422)
        if target.path != "/backdrop.png" or target.query != "sig=test%2Braw+tail":
            return self.send_error(404)
        IMAGE(self, declares_length=False)


class Fixture(BASE["Fixture"]):
    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/fixture/silo-artwork":
            with LOCK:
                return self.json(STATE)
        if target.path.startswith("/fixture/artwork-state/"):
            with LOCK:
                command = target.path.rsplit("/", 1)[1]
                if command == "replace":
                    STATE["revision"] = 1
                elif command == "denied":
                    STATE["role"] = "user"
                elif command == "wrong-kind":
                    STATE["role"] = "admin"
                    STATE["kind"] = "episode"
                elif command == "true-kind":
                    STATE["kind"] = "movie"
                else:
                    return self.response(404)
                return self.response(204)
        if target.path == "/api/v2/account/me":
            if not self.has_account():
                return self.response(401)
            with LOCK:
                STATE["accountReads"] += 1
                return self.json({"id": "viewer", "username": "viewer", "role": STATE["role"],
                                  "password_change_required": False})
        if target.path == "/api/v2/profiles" and self.headers.get("X-Profile-Id"):
            if not self.has_profile():
                return self.response(403)
            with LOCK:
                STATE["profiles"].append(self.headers["X-Profile-Id"])
        if target.path == "/api/v2/catalog/items/movie-fixture" and self.has_profile():
            with LOCK:
                return self.json({**self.profile_title(), "type": STATE["kind"]})
        if target.path != ITEM + "/images":
            return super().do_GET()

        with LOCK:
            query = parse_qs(target.query)
            if not self.authorized() or query not in ({"limit": ["200"]}, {"limit": ["200"], "cursor": ["page-two"]}):
                STATE["rejected"].append(self.path)
                return self.response(403)
            STATE["routes"].append(self.path)
            default = {"provider_id": "tmdb", "type": "backdrop", "language": "en", "width": 1920,
                       "height": 1080, "rating": 7.5}
            if "cursor" not in query:
                data = [{"url": "data:image/png;base64,ABC", "original_url": "file:///fixture.png", **default},
                        {"url": PREVIEW + "/leak.png?proof=fixture-proof", "original_url": "tmdb://leak", **default}]
                next_cursor = "page-two"
            else:
                data = [{"url": PREVIEW + "/backdrop.png?sig=test%2Braw+tail",
                         "original_url": self.current_original(), **default}]
                next_cursor = None
            return self.json({"items": data, "page": {"next_cursor": next_cursor, "has_more": next_cursor is not None},
                              "current": {}, "provider_errors": []})

    def do_POST(self):
        if urlsplit(self.path).path != ITEM + "/images/apply":
            return super().do_POST()
        body = self.body()
        with LOCK:
            STATE["writes"].append(body)
            expected = {"original_url": self.current_original(), "type": "backdrop", "provider_id": "tmdb"}
            if not self.authorized() or STATE["kind"] != "movie" or body != expected:
                return self.response(403)
            STATE["applied"].append(body)
            return self.json({"content_id": "movie-fixture", "stored_path": "movie/fixture.png",
                              "thumbhash": "fixture", "revision": 1})

    def authorized(self):
        return (STATE["role"] == "admin" and self.has_profile()
                and self.headers.get("X-Profile-Id") == "fixture-family")

    @staticmethod
    def current_original():
        return f'tmdb://backdrop/{STATE["revision"]}%2Bstill'


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), PublicPreview) as preview:
        PREVIEW = f"http://127.0.0.1:{preview.server_address[1]}"
        Thread(target=preview.serve_forever, daemon=True).start()
        main = BASE["main"]
        main.__globals__["Fixture"] = Fixture
        main()
