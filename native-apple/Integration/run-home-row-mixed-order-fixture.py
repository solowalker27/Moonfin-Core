#!/usr/bin/env python3
"""Check that an owned built-in and custom row alone move in the complete mobile layout."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import urlsplit

shared = run_path(Path(__file__).with_name("run-home-row-order-fixture.py"))
Base = shared["RowOrderFixture"]
ORIGINAL = deepcopy(shared["ORIGINAL"])
ORIGINAL[2].update({"type": " Genres ", "pluginDisplayText": "Genres"})
ORIGINAL[3] = {"type": "genres", "enabled": True, "order": 19, "opaque": {"leave": [True, 2]}}
INHERITED = {"homeSections": [{"type": "studios", "enabled": True, "order": 1}],
             "otherGlobalSetting": {"untouched": True}}
MIXED = deepcopy(ORIGINAL)
MIXED[1], MIXED[3] = MIXED[3], MIXED[1]
MIXED[1]["order"], MIXED[3]["order"] = MIXED[3]["order"], MIXED[1]["order"]


class MixedOrderFixture(Base):
    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/fixture/state":
            with self.server.lock:
                return self.respond({
                    "writes": self.server.writes,
                    "order": [r.get("pluginSection", r.get("type")) for r in self.server.sections
                              if r.get("pluginSource") == "custom" or r.get("type") == "genres"],
                    "raced": self.server.sections[1].get("pluginDisplayText") == "Changed Elsewhere",
                    "lostReceipt": self.server.lost_receipt,
                    "preserved": self.server.sections == MIXED,
                })
        if path == "/fixture/restore":
            with self.server.lock:
                self.server.sections = deepcopy(ORIGINAL)
                self.server.revision += 1
                return self.respond({"armed": True})
        if path not in {"/Moonfin/Settings", "/Moonfin/Settings/Resolved/mobile"}:
            return super().do_GET()
        if not self.authorized():
            return self.respond({}, 401)
        with self.server.lock:
            if path.endswith("/Resolved/mobile"):
                return self.respond({"homeSections": self.server.sections + INHERITED["homeSections"]})
            self.server.reads += 1
            if self.server.reads == self.server.race_at:
                self.server.sections[1]["pluginDisplayText"] = "Changed Elsewhere"
                self.server.revision += 1
            if self.server.lose_receipt and self.server.writes and not self.server.lost_receipt:
                self.server.lost_receipt = True
                return self.respond({}, 503)
            return self.respond({"lastUpdated": self.server.revision, "global": INHERITED,
                                 "mobile": {"homeSections": self.server.sections, "appearance": "preserve"}})

    def do_POST(self):
        if urlsplit(self.path).path != "/Moonfin/Settings/Profile/mobile":
            return super().do_POST()
        if not self.authorized():
            return self.respond({}, 401)
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        with self.server.lock:
            self.server.writes += 1
            if self.server.writes != 1 or body != {
                "profile": {"homeSections": MIXED}, "clientId": "moonfin-native-apple",
            }:
                return self.respond({}, 422)
            self.server.sections = body["profile"]["homeSections"]
            self.server.revision += 1
        return self.respond({"success": True})


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), MixedOrderFixture) as server:
        server.lock = Lock()
        server.sections = deepcopy(ORIGINAL)
        server.revision = 100
        server.reads = server.writes = server.race_at = 0
        server.lose_receipt = server.lost_receipt = False
        print(f"MOONFIN_HOME_ROW_MIXED_ORDER_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
