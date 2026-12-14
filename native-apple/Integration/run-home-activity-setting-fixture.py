#!/usr/bin/env python3
"""Serve opt-in Moonbase activity grouping with stale and revoked publication gates."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import urlsplit

shared = run_path(Path(__file__).with_name("run-home-row-order-fixture.py"))
Base = shared["RowOrderFixture"]
FIELD = "mergeContinueWatchingNextUp"
INITIAL = {
    FIELD: True,
    "homeSections": [{"type": "resume", "enabled": True, "order": 2, "extension": [None, "keep"]},
                     {"type": "nextup", "enabled": False, "order": 13},
                     {"type": "future", "order": 20, "keep": {"nested": True}}],
    "appearance": {"keep": [1, 2]},
}
GLOBAL = {FIELD: False, "otherProfileField": "keep"}
TV = {FIELD: True, "otherProfileField": "keep"}


class GroupingFixture(Base):
    def do_GET(self):
        path = urlsplit(self.path).path
        if path.startswith("/fixture/"):
            with self.server.lock:
                if path == "/fixture/state":
                    expected = deepcopy(INITIAL)
                    if self.server.stale:
                        expected["appearance"]["peer"] = "updated"
                    expected[FIELD] = self.server.mobile[FIELD]
                    return self.respond({"merged": self.server.mobile[FIELD], "writes": self.server.writes,
                                         "reads": self.server.reads, "preserved": self.server.mobile == expected})
                if path == "/fixture/stale":
                    self.server.stale = True
                    self.server.revision += 1
                    self.server.mobile["appearance"]["peer"] = "updated"
                elif path == "/fixture/revoke":
                    self.server.allowed = False
                elif path == "/fixture/restore":
                    self.server.allowed = True
                else:
                    return self.respond({}, 404)
                return self.respond({"armed": True})

        if path not in {"/Moonfin/Ping", "/Moonfin/Settings", "/Moonfin/Settings/Resolved/mobile"}:
            return super().do_GET()
        if not self.authorized():
            return self.respond({}, 401)
        with self.server.lock:
            if path == "/Moonfin/Ping":
                return self.respond({"installed": True, "settingsSyncEnabled": self.server.allowed,
                                     "tmdbAvailable": True, "mdblistAvailable": True})
            if path.endswith("/Resolved/mobile"):
                self.server.reads += 1
                return self.respond(self.server.mobile)
            return self.respond({"lastUpdated": self.server.revision, "global": GLOBAL,
                                 "mobile": self.server.mobile, "tv": TV})

    def do_POST(self):
        if urlsplit(self.path).path != "/Moonfin/Settings/Profile/mobile":
            return super().do_POST()
        if not self.authorized() or not self.server.allowed:
            return self.respond({}, 403)
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        with self.server.lock:
            self.server.writes += 1
            if self.server.writes != 1 or body != {
                "profile": {FIELD: False}, "clientId": "moonfin-native-apple",
            } or body["profile"][FIELD] is not False:
                return self.respond({}, 422)
            self.server.mobile[FIELD] = False
            self.server.revision += 1
        return self.respond({"success": True})


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), GroupingFixture) as server:
        server.lock = Lock()
        server.mobile = deepcopy(INITIAL)
        server.revision = 700
        server.allowed = True
        server.stale = False
        server.reads = server.writes = 0
        print(f"MOONFIN_HOME_ACTIVITY_SETTING_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
