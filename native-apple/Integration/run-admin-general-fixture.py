#!/usr/bin/env python3
"""Serve synthetic Jellyfin or Emby General settings on an isolated loopback address."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import urlsplit


BRANDING = runpy.run_path(str(Path(__file__).with_name("run-admin-branding-fixture.py")))
ROUTE = "/System/Configuration"
OPTIONS = {
    "/Localization/Options": [
        {"Value": "en-US", "Name": "Fixture English"},
        {"Value": "fr-FR", "Name": "Fixture French"},
        {"Value": "fr-FR", "Name": "Duplicate French"},
        {"Value": "", "Name": "Invalid empty option"},
    ],
    "/Localization/Countries": [
        {"TwoLetterISORegionName": "US", "DisplayName": "Fixture US"},
        {"Name": "CA", "DisplayName": "Fixture Canada"},
    ],
}


class GeneralFixture:
    general = {
        "ServerName": "Original Server",
        "UICulture": "en-US",
        "MetadataCountryCode": "US",
        "MinResumePct": 5,
        "Future": {"generation": 1, "items": [None, True, "keep"]},
    }
    general_reads = 0
    general_posts = []
    general_rejections = []
    option_reads = []
    version = ""

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/general-fixture/"):
            return self.general_control(path.rsplit("/", 1)[-1])
        if path == "/System/Info" and self.prefix and self.is_admin() and not self.revoked:
            return self.reply({"ServerName": "General Settings Fixture", "Version": self.version})
        if path == ROUTE or path.startswith("/Localization/"):
            with self.lock:
                if target.query or not self.is_admin() or self.revoked:
                    self.general_rejections.append(f"Unauthorized or unexpected {self.command} {path}")
                    return self.reply({}, 403)
                if path == ROUTE:
                    type(self).general_reads += 1
                    return self.reply(self.general)
                self.option_reads.append(path)
                if path in OPTIONS:
                    return self.reply(OPTIONS[path])
                if path == "/Localization/Cultures":
                    return self.reply({}, 404)
                self.general_rejections.append(f"Unexpected localization route: {path}")
                return self.reply({}, 404)
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != ROUTE:
            return super().do_POST()
        with self.lock:
            if target.query or not self.is_admin() or self.revoked or self.headers.get_content_type() != "application/json":
                self.general_rejections.append(f"Unauthorized or unexpected {self.command} {path}")
                return self.reply({}, 403)
            proposed = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            self.general_posts.append(deepcopy(proposed))
            type(self).general = proposed
            self.send_response(204)
            self.end_headers()

    def general_control(self, command):
        with self.lock:
            if command == "state":
                return self.reply({"reads": self.general_reads, "posts": self.general_posts, "optionReads": self.option_reads,
                                   "rejected": self.general_rejections + self.rejected, "otherWrites": self.writes})
            if command == "concurrent":
                self.general["MinResumePct"] = 9
                self.general["Future"]["generation"] = 2
            elif command == "revoke":
                type(self).revoked = True
            elif command == "restore":
                type(self).revoked = False
            else:
                return self.reply({}, 404)
            return self.reply({})


class JellyfinGeneral(GeneralFixture, BRANDING["JellyfinBrandingFixture"]):
    pass


class EmbyGeneral(GeneralFixture, BRANDING["EmbyBrandingFixture"]):
    version = "4.10.1.0"


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--emby", action="store_true")
    options = parser.parse_args()
    fixture = EmbyGeneral if options.emby else JellyfinGeneral
    fixture.general["QuickConnectAvailable"] = True
    fixture.general["BannerText"] = "A"
    with ThreadingHTTPServer(("127.0.0.1", 0), fixture) as server:
        print(f"MOONFIN_ADMIN_GENERAL_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{fixture.prefix}", flush=True)
        server.serve_forever()
