#!/usr/bin/env python3
"""Exercise only synthetic Seerr sessions on a loopback Moonbase server."""
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import urlsplit
import json

SHARED = run_path(Path(__file__).with_name("run-seerr-notifications-fixture.py"))
API = SHARED["API"]
PREFS = SHARED["PREFS"]
STREAM = SHARED["STREAM"]
NAMES = {"manager": "Signed In Seerr Viewer", "disabled": "Other Seerr Viewer"}


class Fixture(SHARED["Fixture"]):
    def log_message(self, *_):
        pass

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/fixture/receipt":
            with self.server.lock:
                return self.reply(200, {"authenticated": self.server.authenticated.copy(),
                                        "attempts": self.server.logout_attempts[:],
                                        "logins": self.server.logins[:],
                                        "itemReads": self.server.item_reads[:],
                                        "posts": self.server.posts[:],
                                        "openStreams": len(self.server.streams)})
        profile = self.profile()
        if profile:
            with self.server.lock:
                authenticated = self.server.authenticated[profile]
            if path == "/Moonfin/Ping":
                return self.reply(200, {"installed": True, "settingsSyncEnabled": True, "seerrEnabled": True})
            if path == "/Moonfin/Seerr/Status":
                return self.reply(200, {"enabled": True, "authenticated": authenticated,
                                        "displayName": NAMES[profile] if authenticated else None,
                                        "seerrUserId": SHARED["USERS"][profile]["id"] if authenticated else None})
            if path == API + "/auth/me":
                return self.reply(200, {"id": SHARED["USERS"][profile]["id"], "displayName": NAMES[profile],
                                        "permissions": 32}) if authenticated else self.reply(401)
            if path == API + "/movie/101":
                with self.server.lock:
                    self.server.item_reads.append(profile)
                return self.reply(200, SHARED["TITLE"]) if authenticated else self.reply(401)
            if path == PREFS:
                return self.reply(200, self.server.preferences) if authenticated else self.reply(401)
            if path == STREAM:
                return self.stream_events() if authenticated else self.reply(401)
        return super().do_GET()

    def do_DELETE(self):
        url = urlsplit(self.path)
        profile = self.profile()
        if url.path != "/Moonfin/Seerr/Logout" or url.query or profile is None:
            return self.reply(404)
        with self.server.lock:
            permitted = profile == "manager" and len(self.server.logout_attempts) > 0
            code = 204 if permitted else 403
            self.server.logout_attempts.append({"profile": profile, "status": code})
            if permitted:
                self.server.authenticated[profile] = False
        self.reply(code)

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/Moonfin/Seerr/Login":
            profile = self.profile()
            data = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
            if profile != "manager" or data != {"username": "test@example.com", "password": "fixture-password", "authType": "local"}:
                return self.reply(403)
            with self.server.lock:
                self.server.authenticated[profile] = True
                self.server.logins.append(profile)
            return self.reply(200, {"success": True, "seerrUserId": SHARED["USERS"][profile]["id"]})
        return super().do_POST()


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.lock = Lock()
        server.preferences = dict(SHARED["INITIAL"])
        server.streams = set()
        server.posts = []
        server.calls = []
        server.rejected_notifications = 0
        server.authenticated = dict.fromkeys(NAMES, True)
        server.logout_attempts = []
        server.logins = []
        server.item_reads = []
        print(f"MOONFIN_SEERR_SIGN_OUT_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
