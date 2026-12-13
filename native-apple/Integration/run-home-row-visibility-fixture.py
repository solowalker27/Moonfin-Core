#!/usr/bin/env python3
"""Exercise explicit visibility changes on exactly one owned custom Home row."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import urlsplit

shared = run_path(Path(__file__).with_name("run-home-row-edit-fixture.py"))
Base = shared["EditFixture"]
ORIGINAL = shared["ORIGINAL"]


class VisibilityFixture(Base):
    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/fixture/state":
            with self.server.lock:
                return self.respond({"title": self.server.sections[1]["pluginDisplayText"],
                                     "enabled": self.server.sections[1]["enabled"], "writes": self.server.writes,
                                     "lostReceipt": self.server.lost_receipt, "preserved": self.server.sections == self.server.expected})
        if path == "/fixture/restore":
            with self.server.lock:
                self.server.sections = deepcopy(self.server.baseline)
                self.server.revision += 1
                return self.respond({"armed": True})
        return super().do_GET()

    def do_POST(self):
        if urlsplit(self.path).path != "/Moonfin/Settings/Profile/mobile":
            return super().do_POST()
        if not self.authorized():
            return self.respond({}, 401)
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        with self.server.lock:
            self.server.writes += 1
            if self.server.writes != 1 or body != {
                "profile": {"homeSections": self.server.expected}, "clientId": "moonfin-native-apple",
            }:
                return self.respond({}, 422)
            self.server.sections = body["profile"]["homeSections"]
            self.server.revision += 1
        return self.respond({"success": True})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--legacy-null", action="store_true",
                        help="Start with an explicitly null enabled field and expect it to publish as hidden.")
    options = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", 0), VisibilityFixture) as server:
        server.lock = Lock()
        server.baseline = deepcopy(ORIGINAL)
        if options.legacy_null:
            server.baseline[1]["enabled"] = None
        server.expected = deepcopy(server.baseline)
        server.expected[1]["enabled"] = not options.legacy_null
        server.sections = deepcopy(server.baseline)
        server.revision = 100
        server.reads = server.writes = server.race_at = server.revoke_at = 0
        server.revoked = server.lose_receipt = server.lost_receipt = False
        print(f"MOONFIN_HOME_ROW_VISIBILITY_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
