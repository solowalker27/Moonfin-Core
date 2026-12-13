#!/usr/bin/env python3
"""Verify a single authorized Moonbase Home row edit, with conflict and uncertain receipt."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import parse_qs, urlsplit

shared = run_path(Path(__file__).with_name("run-home-settings-sync-fixture.py"))
Base = shared["Fixture"]
ORIGINAL = deepcopy(shared["ORIGINAL"])
TARGET = ORIGINAL[1]
TARGET["pluginSection"] = "Custom_Row_170"
TARGET["providerExtension"] = {"opaque": [None, False, 4]}
definition = json.loads(TARGET["pluginAdditionalData"])
definition["futureListData"] = {"opaque": ["keep", 2]}
TARGET["pluginAdditionalData"] = json.dumps(definition)
ORIGINAL.append({"type": "future_tail", "order": 9, "extension": ["tail"]})
EDITED = deepcopy(ORIGINAL)
EDITED[1]["pluginDisplayText"] = "Phone Updated Picks"


def comparable(rows):
    result = deepcopy(rows)
    result[1]["pluginAdditionalData"] = json.loads(result[1]["pluginAdditionalData"])
    return result


class EditFixture(Base):
    def do_GET(self):
        request = urlsplit(self.path)
        path = request.path
        if path.startswith("/fixture/"):
            with self.server.lock:
                if path == "/fixture/state":
                    return self.respond({
                        "writes": self.server.writes,
                        "title": self.server.sections[1]["pluginDisplayText"],
                        "revoked": self.server.revoked,
                        "lostReceipt": self.server.lost_receipt,
                        "preserved": comparable(self.server.sections) == comparable(EDITED),
                    })
                if path == "/fixture/race":
                    self.server.race_at = self.server.reads + 2
                elif path == "/fixture/restore-and-revoke":
                    self.server.sections = deepcopy(ORIGINAL)
                    self.server.revision += 1
                    self.server.revoke_at = self.server.reads + 2
                elif path == "/fixture/lose-receipt":
                    self.server.lose_receipt = True
                else:
                    return self.respond({}, 404)
                return self.respond({"armed": True})
        if path not in {"/Moonfin/Settings", "/Moonfin/Settings/Resolved/mobile", "/Moonfin/CustomRows/Items"}:
            return super().do_GET()
        if not self.authorized():
            return self.respond({}, 401)
        if path == "/Moonfin/CustomRows/Items":
            query = parse_qs(request.query)
            params = json.loads(query.get("params", ["{}"])[0])
            if query.get("source") == ["tmdb"] and query.get("type") == ["user_list"] and params.get("id") in {"25", "55"}:
                return self.respond({"success": True, "items": [{"name": "Fixture Film", "type": "Movie",
                                                                 "providerIds": {"Tmdb": "25"}}]})
            return self.respond({}, 422)
        with self.server.lock:
            if path.endswith("/Resolved/mobile"):
                return self.respond({"homeSections": self.server.sections})
            self.server.reads += 1
            if self.server.reads == self.server.race_at:
                self.server.sections[1]["pluginDisplayText"] = "Changed Elsewhere"
                self.server.revision += 1
            if self.server.reads == self.server.revoke_at:
                self.server.revoked = True
                return self.respond({}, 401)
            if self.server.lose_receipt and self.server.writes and not self.server.lost_receipt:
                self.server.lost_receipt = True
                return self.respond({}, 503)
            return self.respond({"lastUpdated": self.server.revision,
                                 "mobile": {"appearance": "preserve", "homeSections": self.server.sections}})

    def do_POST(self):
        if urlsplit(self.path).path != "/Moonfin/Settings/Profile/mobile":
            return super().do_POST()
        if not self.authorized():
            return self.respond({}, 401)
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        with self.server.lock:
            self.server.writes += 1
            profile = body.get("profile", {})
            rows = profile.get("homeSections", [])
            if (self.server.writes != 1 or set(body) != {"clientId", "profile"}
                    or body["clientId"] != "moonfin-native-apple" or set(profile) != {"homeSections"}
                    or len(rows) != len(EDITED) or comparable(rows) != comparable(EDITED)):
                return self.respond({}, 422)
            self.server.sections = rows
            self.server.revision += 1
        return self.respond({"success": True})


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), EditFixture) as server:
        server.lock = Lock()
        server.sections = deepcopy(ORIGINAL)
        server.revision = 100
        server.reads = server.writes = server.race_at = server.revoke_at = 0
        server.revoked = server.lose_receipt = server.lost_receipt = False
        print(f"MOONFIN_HOME_ROW_EDIT_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
