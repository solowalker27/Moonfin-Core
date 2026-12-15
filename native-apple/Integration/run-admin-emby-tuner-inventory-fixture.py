#!/usr/bin/env python3
"""Serve authenticated Emby Live TV tuner and advertised type reads on loopback."""

from http.server import ThreadingHTTPServer
from pathlib import Path
import runpy
from urllib.parse import urlsplit


BRANDING = runpy.run_path(str(Path(__file__).with_name("run-admin-branding-fixture.py")))
CONFIGURATION = "/System/Configuration/livetv"
TUNERS = "/LiveTv/TunerHosts"
TYPES = TUNERS + "/Types"


class EmbyTunerInventory(BRANDING["EmbyBrandingFixture"]):
    inventory_reads = 0
    type_reads = 0
    unexpected = []
    state = "configured"
    configured = [
        {
            "Id": "playlist-1",
            "Type": "m3u",
            "FriendlyName": "Existing Emby playlist",
            "Url": "https://private-user:private-password@device.invalid/guide.m3u?token=private-query#private-fragment",
            "TunerCount": 3,
            "UnknownProviderData": {"version": 1},
        },
        {"Id": "network-2", "Type": "hdhomerun", "Url": "http://tuner.invalid/"},
        {"Id": "other-3", "Type": "custom-network", "FriendlyName": "Other configured tuner"},
        {"FriendlyName": "Unidentified configuration row"},
    ]
    advertised = [
        {"Id": "hdhomerun", "Name": "HD Homerun"},
        {"Id": "m3u", "Name": "M3U"},
        {"Id": "unknown", "Name": "Provider-supplied type"},
        {"Name": "Unidentified type"},
    ]

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/emby-tuners-fixture/"):
            return self.fixture_action(path.rsplit("/", 1)[-1])
        if path not in {CONFIGURATION, TYPES, TUNERS}:
            return super().do_GET()
        with self.lock:
            if not target.path.startswith(self.prefix + "/") or target.query or not self.is_admin() or self.revoked:
                self.unexpected.append("Unscoped tuner GET")
                return self.reply({}, 403)
            if path == CONFIGURATION:
                type(self).inventory_reads += 1
                hosts = self.configured if self.state == "configured" else []
                return self.reply({"TunerHosts": hosts, "ListingProviders": [{"Id": "unrelated-guide"}]})
            if path == TYPES:
                type(self).type_reads += 1
                return self.reply(self.advertised)
            self.unexpected.append("Unexpected dedicated tuner inventory request")
            return self.reply({}, 400)

    def do_POST(self):
        return self.reject_tuner_write("POST", super().do_POST)

    def do_DELETE(self):
        return self.reject_tuner_write("DELETE", lambda: self.reply({}, 405))

    def do_PUT(self):
        return self.reject_tuner_write("PUT", lambda: self.reply({}, 405))

    def reject_tuner_write(self, method, other):
        path = urlsplit(self.path).path.removeprefix(self.prefix)
        if path == CONFIGURATION or path == TUNERS or path.startswith(TUNERS + "/"):
            with self.lock:
                self.unexpected.append(f"Unexpected tuner {method}")
                return self.reply({}, 400)
        return other()

    def fixture_action(self, action):
        with self.lock:
            if action == "state":
                return self.reply({"configReads": self.inventory_reads, "typeReads": self.type_reads,
                                   "unexpected": self.unexpected, "otherWrites": self.writes})
            if action == "empty":
                type(self).state = "empty"
            elif action == "revoke":
                type(self).revoked = True
            else:
                return self.reply({}, 404)
            return self.reply({})


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), EmbyTunerInventory) as server:
        print(f"MOONFIN_ADMIN_EMBY_TUNER_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{EmbyTunerInventory.prefix}", flush=True)
        server.serve_forever()
