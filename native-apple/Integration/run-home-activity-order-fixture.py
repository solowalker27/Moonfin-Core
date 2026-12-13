#!/usr/bin/env python3
"""Verify an exact Resume/Next Up pair, stale merge rejection and readback recovery."""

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
ORIGINAL[2] = {"type": "resume", "enabled": True, "order": 9, "opaque": {"anchor": [2, None]}}
ORIGINAL[3] = {"kind": "builtin", "type": "nextup", "enabled": False, "order": 19, "opaque": {"hidden": True}}
ORIGINAL.append({"kind": "future", "type": "resume", "order": 32, "opaque": ["unrelated"]})
INHERITED = {"mergeContinueWatchingNextUp": False, "homeSections": [{"type": "nextup", "enabled": True, "order": 1}]}
MOVED = deepcopy(ORIGINAL)
MOVED[1], MOVED[2], MOVED[3] = MOVED[2], MOVED[3], MOVED[1]
MOVED[1]["order"], MOVED[2]["order"], MOVED[3]["order"] = 8, 9, 19


class ActivityOrderFixture(Base):
    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/fixture/state":
            with self.server.lock:
                return self.respond({
                    "merged": self.server.merged,
                    "writes": self.server.writes,
                    "order": [r.get("pluginSection", r.get("type")) for r in self.server.sections
                              if r.get("pluginSource") == "custom" or
                              (r.get("kind", "builtin") == "builtin" and r.get("type") in {"resume", "nextup"})],
                    "lostReceipt": self.server.lost_receipt,
                    "preserved": self.server.sections == MOVED,
                })
        if path in {"/fixture/stale-grouping", "/fixture/restore-grouping"}:
            with self.server.lock:
                # Leave the layout revision unchanged to exercise the mode fence itself.
                self.server.merged = path.endswith("restore-grouping")
                return self.respond({"armed": True})
        if path not in {"/Moonfin/Settings", "/Moonfin/Settings/Resolved/mobile"}:
            return super().do_GET()
        if not self.authorized():
            return self.respond({}, 401)
        with self.server.lock:
            mobile = {"homeSections": self.server.sections, "mergeContinueWatchingNextUp": self.server.merged,
                      "appearance": "preserve"}
            if path.endswith("/Resolved/mobile"):
                return self.respond(mobile)
            self.server.reads += 1
            if self.server.lose_receipt and self.server.writes and not self.server.lost_receipt:
                self.server.lost_receipt = True
                return self.respond({}, 503)
            return self.respond({"lastUpdated": self.server.revision, "global": INHERITED, "mobile": mobile})

    def do_POST(self):
        if urlsplit(self.path).path != "/Moonfin/Settings/Profile/mobile":
            return super().do_POST()
        if not self.authorized():
            return self.respond({}, 401)
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        with self.server.lock:
            self.server.writes += 1
            if not self.server.merged or self.server.writes != 1 or body != {
                "profile": {"homeSections": MOVED}, "clientId": "moonfin-native-apple",
            }:
                return self.respond({}, 422)
            self.server.sections = body["profile"]["homeSections"]
            self.server.revision += 1
        return self.respond({"success": True})


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), ActivityOrderFixture) as server:
        server.lock = Lock()
        server.sections = deepcopy(ORIGINAL)
        server.revision = 100
        server.merged = True
        server.reads = server.writes = 0
        server.lose_receipt = server.lost_receipt = False
        print(f"MOONFIN_HOME_ROW_ACTIVITY_ORDER_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
