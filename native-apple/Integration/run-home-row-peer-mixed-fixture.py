#!/usr/bin/env python3
"""Serve a mixed peer permutation, partial/stale reads and explicit local-only checks."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import urlsplit

shared = run_path(Path(__file__).with_name("run-home-row-mixed-order-fixture.py"))
Base = shared["Base"]
NEW_ORDER = shared["ORIGINAL"]
OLD_ORDER = shared["MIXED"]
INHERITED = shared["INHERITED"]


class PeerMixedOrderFixture(Base):
    def do_GET(self):
        path = urlsplit(self.path).path
        if path.startswith("/fixture/"):
            with self.server.lock:
                if path == "/fixture/state":
                    return self.respond({"reads": self.server.reads, "writes": self.server.writes,
                                         "races": self.server.races, "revision": self.server.revision})
                if path not in {"/fixture/partial", "/fixture/raced", "/fixture/verified", "/fixture/baseline"}:
                    return self.respond({}, 404)
                self.server.phase = path.removeprefix("/fixture/")
                self.server.sections = deepcopy(OLD_ORDER if self.server.phase == "baseline" else NEW_ORDER)
                self.server.revision += 1
                self.server.advance_on_read = False
                return self.respond({"armed": True})
        if path == "/Genres":
            if not self.authorized():
                return self.respond({}, 401)
            return self.respond({"Items": [{"Id": "fixture-genre", "Name": "Science Fiction", "ChildCount": 1}],
                                 "TotalRecordCount": 1, "StartIndex": 0})
        if path not in {"/Moonfin/Settings", "/Moonfin/Settings/Resolved/mobile"}:
            return super().do_GET()
        if not self.authorized():
            return self.respond({}, 401)
        with self.server.lock:
            if path.endswith("/Resolved/mobile"):
                self.server.reads += 1
                sections = self.server.sections
                if self.server.phase == "partial":
                    sections = [row for row in sections if row.get("type") != "genres"] + INHERITED["homeSections"]
                if self.server.phase == "raced":
                    self.server.advance_on_read = True
                return self.respond({"homeSections": sections})
            if self.server.advance_on_read:
                self.server.revision += 1
                self.server.races += 1
                self.server.advance_on_read = False
            return self.respond({"lastUpdated": self.server.revision, "global": INHERITED,
                                 "mobile": {"homeSections": self.server.sections}})

    def do_POST(self):
        if urlsplit(self.path).path != "/Moonfin/Settings/Profile/mobile":
            return super().do_POST()
        if not self.authorized():
            return self.respond({}, 401)
        with self.server.lock:
            self.server.writes += 1
        return self.respond({}, 422)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), PeerMixedOrderFixture) as server:
        server.lock = Lock()
        server.sections = deepcopy(OLD_ORDER)
        server.revision = 400
        server.reads = server.writes = server.races = 0
        server.phase = "baseline"
        server.advance_on_read = False
        print(f"MOONFIN_HOME_ROW_PEER_MIXED_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
