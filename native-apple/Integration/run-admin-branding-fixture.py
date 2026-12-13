#!/usr/bin/env python3
"""Serve synthetic Jellyfin or Emby named Branding configuration on loopback."""

import argparse
from copy import deepcopy
import json
import runpy
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit


FOLDER = Path(__file__).parent
JELLYFIN = runpy.run_path(str(FOLDER / "run-admin-media-summary-fixture.py"))["Fixture"]
EMBY = runpy.run_path(str(FOLDER / "run-emby-backups-fixture.py"))
ROUTE = "/System/Configuration/branding"


class BrandingFixture:
    count = 0
    posts = []
    rejected = []
    revoked = False
    configuration = {
        "LoginDisclaimer": "Hello",
        "SplashscreenLocation": "/synthetic/config/login.png",
        "ExtraSetting": {"generation": 1, "items": [None, True, "keep"]},
    }

    def is_admin(self):
        return self.profile_name() == "admin" if self.prefix else 'Token="fixture-admin"' in self.headers.get("Authorization", "")

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/branding-fixture/"):
            return self.branding_control(path.rsplit("/", 1)[-1])
        if path in {"/Users/Me", "/Users/admin"} and self.is_admin() and self.revoked:
            return self.reply({"Id": "admin", "Policy": {"IsAdministrator": False}})
        if path == ROUTE:
            with self.lock:
                if target.query or not self.is_admin() or self.revoked:
                    self.rejected.append("Unauthorized or unexpected branding read")
                    return self.reply({}, 403)
                type(self).count += 1
                return self.reply(self.configuration)
        if path.startswith("/Branding/"):
            with self.lock:
                if path == "/Branding/Splashscreen" and not self.prefix and not target.query and self.is_admin() \
                        and not self.revoked and self.configuration.get("SplashscreenEnabled") is True:
                    return self.reply({}, 404)
                self.rejected.append("Unexpected splash or public configuration request")
            return self.reply({}, 404)
        super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path == ROUTE:
            with self.lock:
                if target.query or not self.is_admin() or self.revoked or self.headers.get_content_type() != "application/json":
                    self.rejected.append("Unauthorized or unexpected branding write")
                    return self.reply({}, 403)
                data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                self.posts.append(deepcopy(data))
                type(self).configuration = data
                return self.reply({}, 204)
        if path.startswith("/Branding/"):
            with self.lock:
                self.rejected.append("Unexpected splash write")
            return self.reply({}, 404)
        super().do_POST()

    def branding_control(self, command):
        with self.lock:
            if command == "state":
                return self.reply({"reads": self.count, "posts": self.posts, "rejected": self.rejected,
                                   "configuration": self.configuration, "otherWrites": self.writes})
            if command == "change-other":
                self.configuration["CustomCss"] = "body { color: teal; }"
                self.configuration["ExtraSetting"]["generation"] = 2
            elif command == "revoke":
                type(self).revoked = True
            elif command == "restore":
                type(self).revoked = False
            else:
                return self.reply({}, 404)
            return self.reply({})


class JellyfinBrandingFixture(BrandingFixture, JELLYFIN):
    prefix = ""


class EmbyBrandingFixture(BrandingFixture, EMBY["EmbyBackupsFixture"]):
    prefix = EMBY["PREFIX"]


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--emby", action="store_true")
    options = parser.parse_args()
    fixture = EmbyBrandingFixture if options.emby else JellyfinBrandingFixture
    if not options.emby:
        fixture.configuration["SplashscreenEnabled"] = False
    with ThreadingHTTPServer(("127.0.0.1", 0), fixture) as server:
        print(f"MOONFIN_ADMIN_BRANDING_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{fixture.prefix}", flush=True)
        server.serve_forever()
