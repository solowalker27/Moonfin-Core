#!/usr/bin/env python3
"""Verify seasonal Home sync through the existing authenticated Settings API."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import parse_qs, urlsplit

Base = run_path(Path(__file__).with_name("run-home-settings-sync-fixture.py"))["Fixture"]
ORIGINAL = [
    {"type": "future_builtin", "enabled": True, "order": 3, "extra": {"keep": [1, 2]}},
    {"kind": "builtin", "type": "seasonal", "enabled": False, "order": 8, "other": "preserve"},
]


class SeasonalFixture(Base):
    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/fixture/arm-stale":
            with self.server.lock:
                self.server.stale_after = self.server.settings_reads + 2
            return self.respond({"armed": True})
        if route.path == "/fixture/state":
            with self.server.lock:
                return self.respond({"stale": self.server.stale, "writes": self.server.writes, "queries": self.server.queries})
        if route.path not in {"/Moonfin/Settings", "/Moonfin/Settings/Resolved/mobile", "/Moonfin/Seasonal/Row"}:
            return super().do_GET()
        if not self.authorized():
            return self.respond({}, 401)
        with self.server.lock:
            if route.path == "/Moonfin/Settings":
                self.server.settings_reads += 1
                if self.server.stale_after == self.server.settings_reads:
                    self.server.revision += 1
                    self.server.stale = True
                return self.respond({"lastUpdated": self.server.revision, "mobile": self.server.settings})
            if route.path == "/Moonfin/Settings/Resolved/mobile":
                return self.respond(self.server.settings)
            self.server.queries.append(parse_qs(route.query))
            return self.respond({"holiday": "christmas", "items": [{"Id": "seasonal-owned", "Name": "Seasonal Fixture Film", "Type": "Movie"}]})

    def do_POST(self):
        if urlsplit(self.path).path != "/Moonfin/Settings/Profile/mobile":
            return super().do_POST()
        if not self.authorized():
            return self.respond({}, 401)
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        fields = payload.get("profile")
        allowed = [
            {"seasonalRowAllYear": False},
            {"seasonalRowEnabled": True, "homeSections": [ORIGINAL[0], dict(ORIGINAL[1], enabled=True)]},
        ]
        with self.server.lock:
            offset = len(self.server.writes)
            if (set(payload) != {"profile", "clientId"} or payload["clientId"] != "moonfin-native-apple"
                    or offset >= len(allowed) or fields != allowed[offset]):
                return self.respond({"success": False}, 422)
            self.server.writes.append(sorted(fields))
            self.server.settings.update(fields)
            self.server.revision += 1
        return self.respond({"Success": True})


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), SeasonalFixture) as server:
        server.lock = Lock()
        server.settings = {"seasonalRowEnabled": True, "seasonalRowCountry": "ca", "seasonalRowAllYear": True,
                           "seasonalRowHiddenHolidays": ["halloween"], "homeSections": deepcopy(ORIGINAL)}
        server.settings_reads = server.stale_after = 0
        server.revision = 100
        server.stale = False
        server.writes, server.queries = [], []
        print(f"MOONFIN_SEASONAL_HOME_SYNC_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
