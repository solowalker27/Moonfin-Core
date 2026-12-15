#!/usr/bin/env python3
"""Exercise scoped read-only guide providers and available source types."""

import argparse
from http.server import ThreadingHTTPServer
from pathlib import Path
import runpy
from urllib.parse import urlsplit

BRANDING = runpy.run_path(str(Path(__file__).with_name("run-admin-branding-fixture.py")))
CONFIGURATION = "/System/Configuration/livetv"
AVAILABLE = "/LiveTv/ListingProviders/Available"


class GuideInventory:
    calls = []
    unexpected = []
    guide_writes = []
    empty = False
    providers = [
        {"Id": "xmltv-config", "Type": "xmltv", "Path": "https://user:password@guide.invalid/schedule.xml?key=fixture-secret#private"},
        {"Id": "emby-guide-config", "Type": "embygn", "ListingsId": "Fixture Lineup"},
        {"Id": "unknown-config", "Type": "custom-guide"},
        {"Type": "Unidentified guide provider"},
    ]
    advertised = [
        {"Name": "Emby Guide Data", "Id": "embygn", "SetupUrl": "configurationpage?name=private-setup"},
        {"Name": "XmlTV", "Id": "xmltv", "SetupUrl": "configurationpage?name=xmltv"},
        {"Name": "Unrecognized Type", "Id": "unrecognized", "SetupUrl": "configurationpage?name=unrecognized"},
        {"Name": "Duplicate XMLTV", "Id": "xmltv"},
    ]

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/emby-guide-inventory-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                if action == "state":
                    return self.reply({"reads": self.calls, "unexpected": self.unexpected,
                                       "guideWrites": self.guide_writes, "otherWrites": self.writes})
                if action == "empty":
                    type(self).empty = True
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        if path not in {CONFIGURATION, AVAILABLE} and not path.startswith("/LiveTv/ListingProviders"):
            return super().do_GET()
        with self.lock:
            if (not self.prefix or target.path != self.prefix + path or target.query or not self.is_admin()
                    or self.revoked or self.headers.get("Cache-Control") != "no-store"):
                self.unexpected.append("Unscoped or incorrectly cached guide provider read")
                return self.reply({}, 403)
            self.calls.append(path)
            if path == CONFIGURATION:
                return self.reply({"ListingProviders": [] if self.empty else self.providers,
                                   "TunerHosts": [{"Id": "not-a-guide-provider", "Type": "m3u"}]})
            if path == AVAILABLE:
                return self.reply([] if self.empty else self.advertised)
            self.unexpected.append("Unexpected guide provider route")
            return self.reply({}, 404)

    def record_guide_write(self, method, other):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path == CONFIGURATION or path.startswith("/LiveTv/ListingProviders") or path.startswith("/LiveTv/ChannelMappings"):
            with self.lock:
                self.guide_writes.append(f"{method} {path}")
                return self.reply({}, 405)
        return other()

    def do_POST(self):
        return self.record_guide_write("POST", super().do_POST)

    def do_PUT(self):
        return self.record_guide_write("PUT", lambda: self.reply({}, 405))

    def do_DELETE(self):
        return self.record_guide_write("DELETE", lambda: self.reply({}, 405))


class Emby(GuideInventory, BRANDING["EmbyBrandingFixture"]):
    pass


class Jellyfin(GuideInventory, BRANDING["JellyfinBrandingFixture"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--jellyfin", action="store_true")
    handler = Jellyfin if parser.parse_args().jellyfin else Emby
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_EMBY_GUIDE_INVENTORY_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
