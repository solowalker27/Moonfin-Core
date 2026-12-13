#!/usr/bin/env python3
"""Exercise the authorized Moonbase mobile Video Timeline label patch."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import urlsplit

shared = run_path(Path(__file__).with_name("run-home-settings-sync-fixture.py"))
Base = shared["Fixture"]
PRESERVED = {"appearance": "fixture-theme", "homeSections": shared["ORIGINAL"], "isEnabled": False}
EXPECTED = {"playbackTimeBelowRight": "endsAt"}
GLOBAL = {"playbackTimeAboveCenter": "time"}


class VideoTimeFixture(Base):
    def do_GET(self):
        route = urlsplit(self.path).path
        if route == "/fixture/arm-stale":
            with self.server.lock:
                self.server.revision += 1
                self.server.stale = True
            return self.respond({"armed": True})
        if route == "/fixture/state":
            with self.server.lock:
                preserved = all(self.server.mobile.get(key) == value for key, value in PRESERVED.items())
                return self.respond({"resolvedReads": self.server.resolved_reads, "stale": self.server.stale,
                                     "writes": self.server.writes, "preserved": preserved})
        if route not in {"/Moonfin/Settings", "/Moonfin/Settings/Resolved/mobile"}:
            return super().do_GET()
        if not self.authorized():
            return self.respond({}, 401)
        with self.server.lock:
            if route.endswith("/Resolved/mobile"):
                self.server.resolved_reads += 1
                return self.respond({**GLOBAL, **self.server.mobile})
            return self.respond({"lastUpdated": self.server.revision, "global": GLOBAL, "mobile": self.server.mobile,
                                 "tv": {"playbackTimeBelowRight": "none"}})

    def do_POST(self):
        if urlsplit(self.path).path != "/Moonfin/Settings/Profile/mobile":
            return super().do_POST()
        if not self.authorized():
            return self.respond({}, 401)
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        with self.server.lock:
            if not self.server.stale or self.server.writes or payload != {
                "clientId": "moonfin-native-apple", "profile": EXPECTED
            }:
                return self.respond({"success": False}, 422)
            self.server.writes.append(payload["profile"])
            self.server.mobile.update(payload["profile"])
            self.server.revision += 1
            return self.respond({"Success": True})


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), VideoTimeFixture) as server:
        server.lock = Lock()
        server.mobile = {**deepcopy(PRESERVED), "playbackTimeBelowRight": "timeRemaining",
                         "playbackTimeAboveLeft": "future"}
        server.revision = 100
        server.resolved_reads = 0
        server.stale = False
        server.writes = []
        print(f"MOONFIN_VIDEO_TIME_SYNC_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
