#!/usr/bin/env python3
"""Serve separate authenticated Plex media and companion origins for Search."""

from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from threading import Event, Lock, Thread
from urllib.parse import parse_qs, unquote, urlsplit

JSONFixture = run_path(Path(__file__).with_name("run-plex-discover-calendar-fixture.py"))["JSONFixture"]
RESOURCE_TOKEN = "fixture-smart-search-plex-resource"
MOONFIN = "/gateway/Moonfin"


class Fixture(JSONFixture):
    def log_message(self, *_):
        pass

    def authorized(self, path):
        if self.token() == RESOURCE_TOKEN and not any(
            self.headers.get(header) for header in ("Authorization", "X-Emby-Token")
        ):
            return True
        with self.server.lock:
            self.server.rejected.append(path)
        self.write_json({}, 401)
        return False

    def receipt(self):
        with self.server.lock:
            self.write_json({"rejected": self.server.rejected[:], "search": self.server.search[:],
                             "paths": self.server.paths[:]})


class MediaServer(Fixture):
    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == "/fixture/receipt":
            return self.receipt()
        if not self.authorized(url.path):
            return
        with self.server.lock:
            self.server.paths.append(url.path)
        query = parse_qs(url.query)
        if url.path == "/library/sections":
            self.write_json({"MediaContainer": {"Directory": [
                {"key": "5", "type": "movie", "title": "Fixture Plex Movies"}
            ]}})
        elif url.path == "/hubs/search":
            term = query.get("query", [""])[0].casefold()
            with self.server.lock:
                self.server.search.append(term)
            title = {
                "quiet harbor": "Ordinary Plex Movie",
                "blocked harbor": "Ordinary Movie During Denial",
                "old harbor": "Old Ordinary Movie",
                "new harbor": "New Ordinary Movie",
                "harbor": "Single Word PMS Movie",
                "replacement harbor": "Replacement Ordinary Movie",
            }.get(term)
            metadata = [{"ratingKey": "11", "type": "movie", "title": title}] if title else []
            self.write_json({"MediaContainer": {"Hub": [{"type": "movie", "Metadata": metadata}]}})
        elif url.path == "/library/sections/5/all":
            metadata = []
            term = query.get("title", [""])[0].casefold()
            if term == "scoped harbor":
                with self.server.lock:
                    self.server.search.append("scoped harbor")
                metadata = [{"ratingKey": "122", "type": "movie", "title": "Scoped PMS Movie"}]
            self.write_json({"MediaContainer": {"Metadata": metadata}})
        elif url.path == "/library/metadata/512":
            self.write_json({"MediaContainer": {"Metadata": [
                {"ratingKey": "512", "type": "movie", "title": "Authenticated Plex Movie Details"}
            ]}})
        elif url.path == "/library/people/12345/media":
            self.write_json({"MediaContainer": {"Metadata": []}})
        elif "Moonfin" in url.path:
            self.write_json({}, 404)
        else:
            self.write_json({"MediaContainer": {"Metadata": []}})


class Companion(Fixture):
    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == "/fixture/receipt":
            return self.receipt()
        if url.path.startswith(("/fixture/pending/", "/fixture/release/")):
            parts = unquote(url.path).split("/")
            if len(parts) != 4:
                return self.write_json({}, 404)
            _, _, operation, key = parts
            if key not in self.server.pending:
                return self.write_json({}, 404)
            if operation == "release":
                self.server.release[key].set()
                return self.write_json({})
            return self.write_json(self.server.pending[key].is_set())
        if not self.authorized(url.path):
            return
        with self.server.lock:
            self.server.paths.append(url.path)
        if url.path == MOONFIN + "/Ping":
            self.write_json({"installed": True, "smartSearchEnabled": True, "settingsSyncEnabled": True,
                             "seerrEnabled": False})
        elif url.path == MOONFIN + "/Pin":
            self.write_json({"enabled": False})
        elif url.path == MOONFIN + "/Seerr/Status":
            self.write_json({"enabled": False, "authenticated": False})
        elif url.path == MOONFIN + "/SmartSearch":
            self.smart_search(parse_qs(url.query))
        else:
            self.write_json({}, 404)

    def smart_search(self, query):
        term = query.get("query", [""])[0].casefold()
        with self.server.lock:
            self.server.search.append(term)
        if query != {"query": query.get("query"), "limit": ["20"]} or not term:
            return self.write_json({}, 422)
        if term == "blocked harbor":
            return self.write_json({}, 403)
        if term in self.server.pending:
            self.server.pending[term].set()
            if not self.server.release[term].wait(timeout=70):
                return self.write_json({}, 504)

        title = {
            "quiet harbor": ("512", "Cast Away"),
            "old harbor": ("515", "Stale Plex Movie"),
            "new harbor": ("516", "Fresh Smart Movie"),
            "replaced harbor": (
                ("518", "Replacement Smart Movie") if self.server.name == "replacement" else ("517", "Old Companion Movie")
            ),
        }.get(term)
        items = []
        if title:
            items.append({"ratingKey": title[0], "type": "movie", "title": title[1], "year": 2000,
                          "Genre": [{"tag": "Drama"}]})
        if term == "quiet harbor":
            items.extend([
                {"type": "person", "id": 12345, "tag": "Tom Hanks"},
                {"type": "person", "id": "678", "tag": "Helen Hunt"},
                {"type": "person", "id": "../not-an-id", "tag": "Invalid Person"},
                {"ratingKey": "11", "type": "movie", "title": "Smart Duplicate of Ordinary Movie"},
            ])
        try:
            self.write_json({"Ready": True, "Items": items,
                             "Seerr": [{"id": 4747, "mediaType": "movie", "title": "Unauthorized Request Result"}]})
        except (BrokenPipeError, ConnectionResetError):
            pass


def prepare(server, name):
    server.name = name
    server.lock = Lock()
    server.rejected = []
    server.paths = []
    server.search = []
    server.pending = {key: Event() for key in ("quiet harbor", "old harbor", "replaced harbor")} if name == "primary" else {}
    server.release = {key: Event() for key in server.pending}
    Thread(target=server.serve_forever, daemon=True).start()


if __name__ == "__main__":
    with (
        ThreadingHTTPServer(("127.0.0.1", 0), MediaServer) as media,
        ThreadingHTTPServer(("127.0.0.1", 0), Companion) as companion,
        ThreadingHTTPServer(("127.0.0.1", 0), Companion) as replacement,
    ):
        for server, name in ((media, "media"), (companion, "primary"), (replacement, "replacement")):
            prepare(server, name)
        print(f"MOONFIN_PLEX_SMART_PMS=http://127.0.0.1:{media.server_address[1]}", flush=True)
        print(f"MOONFIN_PLEX_SMART_COMPANION=http://127.0.0.1:{companion.server_address[1]}/gateway", flush=True)
        print(f"MOONFIN_PLEX_SMART_REPLACEMENT=http://127.0.0.1:{replacement.server_address[1]}/gateway", flush=True)
        Event().wait()
