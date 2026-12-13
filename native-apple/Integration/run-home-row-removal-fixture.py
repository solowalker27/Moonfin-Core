#!/usr/bin/env python3
"""Exercise an exact custom Home row removal with a raced and a lost receipt."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import urlsplit

shared = run_path(Path(__file__).with_name("run-home-settings-sync-fixture.py"))
Base = shared["Fixture"]
ORIGINAL = shared["ORIGINAL"]
CONCURRENT = {"kind": "pluginDynamic", "type": "future", "pluginSource": "future",
              "pluginSection": "future-duplicate-name", "pluginDisplayText": "Server Picks",
              "order": 15, "unknown": {"independent": [1, False, None]}}
INHERITED = {**ORIGINAL[1], "pluginSection": "custom_row_inherited", "pluginDisplayText": "Inherited Picks"}


class RemovalFixture(Base):
    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/fixture/arm-removal-race":
            with self.server.lock:
                self.server.race_after = self.server.reads + 2
            return self.respond({"armed": True})
        if path == "/fixture/state":
            with self.server.lock:
                return self.respond({"writes": self.server.writes, "raced": self.server.raced,
                                     "lostReceipt": self.server.lost_receipt,
                                     "rows": [row.get("pluginSection", row["type"]) for row in self.server.sections]})
        if path not in {"/Moonfin/Settings", "/Moonfin/Settings/Resolved/mobile"}:
            return super().do_GET()
        if not self.authorized():
            return self.respond({}, 401)
        with self.server.lock:
            if path.endswith("/Resolved/mobile"):
                resolved = deepcopy(self.server.sections)
                if self.server.lost_receipt:
                    resolved.append(deepcopy(INHERITED))
                return self.respond({"homeSections": resolved})
            self.server.reads += 1
            if self.server.reads == self.server.race_after:
                self.server.sections.append(deepcopy(CONCURRENT))
                self.server.revision += 1
                self.server.raced = True
            if self.server.writes and not self.server.lost_receipt:
                self.server.lost_receipt = True
                return self.respond({}, 503)
            return self.respond({"lastUpdated": self.server.revision,
                                 "mobile": {"homeSections": deepcopy(self.server.sections), "appearance": "preserve"}})

    def do_POST(self):
        if urlsplit(self.path).path != "/Moonfin/Settings/Profile/mobile":
            return super().do_POST()
        if not self.authorized():
            return self.respond({}, 401)
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        with self.server.lock:
            if (not self.server.raced or self.server.writes or body != {
                "clientId": "moonfin-native-apple",
                "profile": {"homeSections": [ORIGINAL[0], CONCURRENT]},
            }):
                return self.respond({"success": False}, 422)
            self.server.sections = body["profile"]["homeSections"]
            self.server.revision += 1
            self.server.writes += 1
        return self.respond({"Success": True})


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), RemovalFixture) as server:
        server.lock = Lock()
        server.sections = deepcopy(ORIGINAL)
        server.revision = 100
        server.reads = server.writes = server.race_after = 0
        server.raced = server.lost_receipt = False
        print(f"MOONFIN_HOME_ROW_REMOVAL_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
