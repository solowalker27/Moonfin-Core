#!/usr/bin/env python3
"""Verify a named-row order publication preserves every nonparticipating layout slot."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import urlsplit

shared = run_path(Path(__file__).with_name("run-home-row-edit-fixture.py"))
Base = shared["EditFixture"]
ORIGINAL = deepcopy(shared["ORIGINAL"])
ALPHA = ORIGINAL[1]
ALPHA.update({"enabled": True, "pluginDisplayText": "Alpha Picks"})
ORIGINAL[2]["pluginDisplayText"] = "Beta Picks"
BETA = deepcopy(ALPHA)
BETA.update({"pluginSection": "Custom_Row_171", "pluginDisplayText": "Beta Picks", "order": 19})
definition = json.loads(BETA["pluginAdditionalData"])
definition["params"]["id"] = "55"
BETA["pluginAdditionalData"] = json.dumps(definition)
ORIGINAL.append(BETA)
DISABLED = deepcopy(ALPHA)
DISABLED.update({"pluginSection": "Custom_Row_172", "pluginDisplayText": "Disabled Picks", "enabled": False, "order": 26})
ORIGINAL.append(DISABLED)

REORDERED = deepcopy(ORIGINAL)
REORDERED[1], REORDERED[3] = REORDERED[3], REORDERED[1]
REORDERED[1]["order"], REORDERED[3]["order"] = REORDERED[3]["order"], REORDERED[1]["order"]


class RowOrderFixture(Base):
    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/fixture/state":
            with self.server.lock:
                return self.respond({
                    "writes": self.server.writes,
                    "linkedOrder": [r["pluginSection"] for r in self.server.sections if r.get("pluginSource") == "custom"],
                    "raced": self.server.sections[1].get("pluginDisplayText") == "Changed Elsewhere",
                    "lostReceipt": self.server.lost_receipt,
                    "preserved": self.server.sections == REORDERED,
                })
        if path == "/fixture/restore":
            with self.server.lock:
                self.server.sections = deepcopy(ORIGINAL)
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
                "profile": {"homeSections": REORDERED}, "clientId": "moonfin-native-apple",
            }:
                return self.respond({}, 422)
            self.server.sections = body["profile"]["homeSections"]
            self.server.revision += 1
        return self.respond({"success": True})


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), RowOrderFixture) as server:
        server.lock = Lock()
        server.sections = deepcopy(ORIGINAL)
        server.revision = 100
        server.reads = server.writes = server.race_at = server.revoke_at = 0
        server.revoked = server.lose_receipt = server.lost_receipt = False
        print(f"MOONFIN_HOME_ROW_ORDER_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
