#!/usr/bin/env python3
"""Serve exact, partial, and subsequent peer permutations without accepting settings writes."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import urlsplit

shared = run_path(Path(__file__).with_name("run-home-row-order-fixture.py"))
Base = shared["RowOrderFixture"]
ORIGINAL = deepcopy(shared["ORIGINAL"])
ORIGINAL[4].update({"enabled": True, "pluginDisplayText": "Gamma Picks"})
HIDDEN = deepcopy(ORIGINAL[4])
HIDDEN.update({"pluginSection": "Custom_Row_173", "enabled": False, "pluginDisplayText": "Dormant Picks", "order": 31})
ORIGINAL.append(HIDDEN)


def permutation(indices):
    rows = deepcopy(ORIGINAL)
    for slot, source in zip((1, 3, 4), indices):
        rows[slot] = deepcopy(ORIGINAL[source])
        rows[slot]["order"] = ORIGINAL[slot]["order"]
    return rows


class PeerOrderFixture(Base):
    def do_GET(self):
        path = urlsplit(self.path).path
        if path.startswith("/fixture/"):
            with self.server.lock:
                if path == "/fixture/state":
                    return self.respond({"reads": self.server.reads, "writes": self.server.writes})
                if path == "/fixture/partial":
                    self.server.sections = permutation((3, 1, 4))
                    self.server.resolved = [row for row in self.server.sections if row.get("pluginSection") != "Custom_Row_171"]
                    self.server.revision += 1
                elif path == "/fixture/verified":
                    self.server.resolved = self.server.sections
                elif path == "/fixture/another":
                    self.server.sections = permutation((4, 3, 1))
                    self.server.resolved = self.server.sections
                    self.server.revision += 1
                else:
                    return self.respond({}, 404)
                return self.respond({"armed": True})

        if path not in {"/Moonfin/Settings", "/Moonfin/Settings/Resolved/mobile"}:
            return super().do_GET()
        if not self.authorized():
            return self.respond({}, 401)
        with self.server.lock:
            if path.endswith("/Resolved/mobile"):
                self.server.reads += 1
                return self.respond({"homeSections": self.server.resolved})
            return self.respond({"lastUpdated": self.server.revision, "mobile": {"homeSections": self.server.sections}})

    def do_POST(self):
        if urlsplit(self.path).path != "/Moonfin/Settings/Profile/mobile":
            return super().do_POST()
        if not self.authorized():
            return self.respond({}, 401)
        with self.server.lock:
            self.server.writes += 1
        return self.respond({}, 422)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), PeerOrderFixture) as server:
        server.lock = Lock()
        server.sections = deepcopy(ORIGINAL)
        server.resolved = server.sections
        server.reads = server.writes = 0
        server.revision = 400
        print(f"MOONFIN_HOME_ROW_PEER_ORDER_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
