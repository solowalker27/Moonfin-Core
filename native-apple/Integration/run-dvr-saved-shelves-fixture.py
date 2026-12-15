#!/usr/bin/env python3
"""Serve authorized saved recordings and exact Direct Play for the native DVR shelves."""

import argparse
import json
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory
from threading import Lock
from urllib.parse import parse_qs, urlsplit

CINEMA = run_path(Path(__file__).with_name("run-cinema-mode-fixture.py"))
MEDIA = CINEMA["SHARED"]
TOKEN = CINEMA["TOKEN"]
ROUTE = "/LiveTv/Recordings"
SOURCE = "the-recorded-film-source"


def saved_recordings(provider):
    ids = [str(number) for number in range(51, 56)] if provider == "emby" else [
        f"aaaa000000000000000000000000000{number}" for number in range(1, 6)
    ]
    recent, movie, refused, replaced, older = ids
    return ids, {
        recent: CINEMA["media"](recent, "Recent Documentary Recording", kind="Recording"),
        movie: CINEMA["media"](movie, "Archive Movie Recording", CINEMA["source"](SOURCE, "Recorded Film")),
        refused: CINEMA["media"](refused, "Revoked Movie Recording", kind="Movie"),
        replaced: CINEMA["media"](replaced, "Replaced Movie Recording", kind="Movie"),
        older: CINEMA["media"](older, "Older Channel Recording", kind="Recording"),
    }


class Fixture(CINEMA["Fixture"]):
    def record(self, key, value):
        with self.server.lock:
            self.server.state[key].append(value)

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        path = route.path
        if path == "/fixture/saved-state":
            with self.server.lock:
                return self.data(self.server.state)
        if path == "/Moonfin/Ping" or path == "/Moonfin/LiveTv/Recordings/Incomplete":
            if not self.headers.get("Authorization", "").startswith("MediaBrowser ") or f'Token="{TOKEN}"' not in self.headers.get("Authorization", ""):
                return self.reply(401)
            if path == "/Moonfin/Ping":
                return self.data({"incompleteRecordingsSupported": True})
            received = set(query.get("itemIds", [""])[0].split(","))
            if not received or not received.issubset(self.server.recordings):
                return self.reply(403)
            self.record("incompleteReads", sorted(received))
            return self.data([{"itemId": self.server.recent_id, "recordedMinutes": 10, "expectedMinutes": 30}] if self.server.recent_id in received else [])
        if path in ("/Users/Me", "/Users/viewer"):
            if not self.authorized():
                return self.reply(401)
            return self.data({"Id": "viewer", "Name": "Viewer", "Policy": {"EnableLiveTvManagement": True}})
        if path == "/LiveTv/Channels":
            if not self.authorized():
                return self.reply(401)
            return self.data({"Items": [], "TotalRecordCount": 0})
        if path == ROUTE:
            if not self.authorized():
                return self.reply(401)
            shared = {"UserId": ["viewer"], "Fields": ["Overview"], "EnableImages": ["true"]}
            if query == dict(shared, Limit=["40"]):
                scope, ids = "recent", [self.server.recent_id]
            elif query == dict(shared, Limit=["60"], IsMovie=["true"]):
                scope, ids = "movies", [self.server.refused_id, self.server.replaced_id, self.server.movie_id]
            elif query == {"UserId": ["viewer"]}:
                scope, ids = "all", [self.server.recent_id, self.server.refused_id, self.server.replaced_id, self.server.movie_id, self.server.older_id]
            else:
                self.record("invalidReads", self.path)
                return self.reply(422)
            self.record("collections", scope)
            return self.data({"Items": [self.server.recordings[identifier] for identifier in ids], "TotalRecordCount": len(ids)})
        if path.startswith(ROUTE + "/"):
            identifier = path.removeprefix(ROUTE + "/")
            if not self.authorized() or query != {"UserId": ["viewer"]} or identifier not in self.server.recordings:
                self.record("invalidReads", path)
                return self.reply(403)
            self.record("details", identifier)
            if identifier == self.server.refused_id:
                return self.reply(403)
            if identifier == self.server.replaced_id:
                return self.data(self.server.recordings[self.server.movie_id])
            return self.data(self.server.recordings[identifier])
        if path.startswith("/Videos/") and path.endswith("/stream"):
            with self.server.lock:
                session = self.server.sessions.get(query.get("PlaySessionId", [""])[0])
            if (
                path != f"/Videos/{self.server.movie_id}/stream" or session != (self.server.movie_id, SOURCE)
                or query.get("MediaSourceId") != [SOURCE] or query.get("api_key") != [TOKEN]
                or query.get("Static") != ["true"]
            ):
                self.record("invalidReads", path)
                return self.reply(403)
            if self.command == "GET":
                self.record("streams", self.server.movie_id)
            return self.serve_movie()
        return super().do_GET()

    def do_POST(self):
        route = urlsplit(self.path)
        path = route.path
        if path.startswith("/Items/") and path.endswith("/PlaybackInfo"):
            identifier = path.split("/")[2]
            self.record("negotiations", identifier)
            if identifier != self.server.movie_id or parse_qs(route.query).get("userId") != ["viewer"]:
                return self.reply(403)
            return super().do_POST()
        phases = {"/Sessions/Playing": "start", "/Sessions/Playing/Progress": "progress", "/Sessions/Playing/Stopped": "stop"}
        if path in phases:
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or "{}")
            with self.server.lock:
                session = self.server.sessions.get(body.get("PlaySessionId"))
            if not self.authorized() or session != (self.server.movie_id, SOURCE) or body.get("ItemId") != self.server.movie_id or body.get("MediaSourceId") != SOURCE:
                self.record("invalidWrites", path)
                return self.reply(403)
            self.record("reports", {"phase": phases[path], "id": self.server.movie_id, "position": body.get("PositionTicks")})
            return self.reply(204)
        if path.startswith("/LiveTv/") or path.startswith("/Moonfin/LiveTv/"):
            self.record("invalidWrites", path)
            return self.reply(403)
        return super().do_POST()

    def do_DELETE(self):
        self.record("invalidWrites", urlsplit(self.path).path)
        return self.reply(403)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("provider", choices=("jellyfin", "emby"))
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-saved-recordings-") as work:
        movie = MEDIA["fixture_media"](Path(work))
        with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
            server.movie = movie
            server.provider = args.provider
            ids, server.recordings = saved_recordings(args.provider)
            server.recent_id, server.movie_id, server.refused_id, server.replaced_id, server.older_id = ids
            CINEMA["TITLES"].update(server.recordings)
            server.lock = Lock()
            server.sessions = {}
            server.state = {field: [] for field in (
                "collections", "details", "streams", "negotiations", "reports",
                "invalidReads", "invalidWrites", "incompleteReads",
            )}
            print(f"http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
