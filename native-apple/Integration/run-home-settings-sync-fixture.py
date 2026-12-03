#!/usr/bin/env python3
"""Serve the allowlisted Moonbase Home settings routes for native sync tests."""

from copy import deepcopy
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from threading import Lock
from urllib.parse import parse_qs, urlsplit

TOKEN = "home-settings-sync-fixture"
ORIGINAL = [
    {"type": "future_builtin", "enabled": True, "order": 3, "extra": {"keep": [1, 2]}},
    {"type": "none", "kind": "pluginDynamic", "pluginSource": "custom", "serverId": "custom",
     "pluginSection": "custom_row_170", "pluginDisplayText": "Server Picks", "enabled": False, "order": 8,
     "pluginAdditionalData": json.dumps({"source": "tmdb", "type": "user_list", "params": {"id": "25"},
                                         "sort_by": "none", "sort_order": "desc", "show_user_ratings": False})}
]


class Fixture(BaseHTTPRequestHandler):
    lock = Lock()
    sections = deepcopy(ORIGINAL)
    revision = 100
    reads = 0
    writes = 0

    def respond(self, payload, status=200):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def authorized(self):
        return f'Token="{TOKEN}"' in self.headers.get("Authorization", "")

    def do_POST(self):
        path = urlsplit(self.path).path
        size = int(self.headers.get("Content-Length", "0"))
        body = json.loads(self.rfile.read(size))
        if path == "/Users/AuthenticateByName":
            if body != {"Username": "viewer", "Pw": ""}:
                self.respond({}, 401)
                return
            self.respond({"User": {"Id": "viewer", "Name": "Home Settings Profile"}, "AccessToken": TOKEN})
        elif path == "/Moonfin/Settings/Profile/mobile" and self.authorized():
            payload = body.get("profile", {})
            layout = payload.get("homeSections", [])
            if (set(body) != {"clientId", "profile"} or set(payload) != {"homeSections"}
                    or not body.get("clientId") or len(layout) != len(ORIGINAL) + 1
                    or layout[:-1] != ORIGINAL or layout[-1].get("pluginDisplayText") != "Phone Picks"
                    or layout[-1].get("order") != 9):
                self.respond({"success": False}, 422)
                return
            with self.lock:
                Fixture.sections = layout
                Fixture.revision += 1
                Fixture.writes += 1
            self.respond({"Success": True, "UserId": "viewer"})
        else:
            self.respond({}, 404)

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path
        if path == "/System/Info/Public":
            self.respond({"ServerName": "Home Settings Fixture"})
            return
        if path == "/fixture/state":
            with self.lock:
                self.respond({"writes": self.writes, "reads": self.reads})
            return
        if not self.authorized():
            self.respond({}, 401)
            return
        if path == "/Moonfin/Ping":
            self.respond({"installed": True, "settingsSyncEnabled": True, "tmdbAvailable": True, "mdblistAvailable": True})
        elif path == "/Moonfin/Settings":
            with self.lock:
                Fixture.reads += 1
                if self.reads == 2:
                    Fixture.revision += 1
                self.respond({"lastUpdated": self.revision, "lastUpdatedBy": "fixture-other-client",
                              "mobile": {"homeSections": deepcopy(self.sections), "appearance": "preserve"}})
        elif path == "/Moonfin/Settings/Resolved/mobile":
            with self.lock:
                self.respond({"homeSections": deepcopy(self.sections)})
        elif path == "/Moonfin/Settings/Resolved/global":
            self.respond({})
        elif path == "/Moonfin/Seerr/Status":
            self.respond({"enabled": False, "authenticated": False})
        elif path == "/Moonfin/CustomRows/Items":
            query = parse_qs(target.query)
            params = json.loads(query.get("params", ["{}"])[0])
            if query.get("source") == ["tmdb"] and query.get("type") == ["user_list"] and params == {"id": "55"}:
                self.respond({"success": True, "items": [{"name": "Phone Fixture Film", "type": "Movie",
                                                         "providerIds": {"Tmdb": "55"}}]})
            else:
                self.respond({"success": False}, 422)
        elif path == "/Users/viewer/Items/Latest":
            self.respond([])
        elif path.startswith(("/Items", "/Shows", "/UserItems/Resume", "/Users/viewer/Items", "/Users/viewer/Views")):
            self.respond({"Items": [], "TotalRecordCount": 0})
        else:
            self.respond({}, 404)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_HOME_SETTINGS_SYNC_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
