#!/usr/bin/env python3
"""Serve scoped Emby discovery and one explicit Add on a disposable loopback provider."""

from http.server import ThreadingHTTPServer
from pathlib import Path
import json
import runpy
from urllib.parse import urlsplit

HELPERS = runpy.run_path(str(Path(__file__).with_name("run-admin-emby-tuner-inventory-fixture.py")))
TUNERS = HELPERS["TUNERS"]
DISCOVER = "/LiveTv/Tuners/Discover"


def discovered(number, host, name):
    return {"Id": None, "Type": "hdhomerun", "DeviceId": number, "Url": host, "FriendlyName": name, "TunerCount": 0}


class EmbyTunerDiscovery(HELPERS["EmbyTunerInventory"]):
    discovery_reads = 0
    posted = []
    supported = [
        discovered("10000003", "http://10.0.0.43", "Available synthetic receiver"),
        discovered("10000004", "http://10.0.0.44", "Competing synthetic receiver"),
        discovered("10000005", "http://10.0.0.45", "Authorization test receiver"),
        discovered("10000009", "http://10.0.0.49", "Already configured hardware"),
        discovered("10000010", "http://10.0.0.88", "Already configured address"),
        {**discovered("10000011", "http://10.0.0.99", "Result with a configuration ID"), "Id": "provider-config"},
    ]
    configured = [
        {"Id": "existing-hardware", "Type": "hdhomerun", "DeviceId": "10000009",
         "Url": "http://10.0.0.89", "FriendlyName": "Existing receiver"},
        {"Id": "existing-address", "Type": "hdhomerun", "DeviceId": "10000088",
         "Url": "http://10.0.0.88/", "FriendlyName": "Existing address"},
        {"Id": "playlist", "Type": "m3u", "Url": "/mnt/playlist.m3u", "FriendlyName": "Independent playlist"},
    ]

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path == DISCOVER:
            with self.lock:
                if target.path != self.prefix + DISCOVER or target.query or not self.is_admin() or self.revoked:
                    self.unexpected.append("Unexpected Emby discovery scope or filter")
                    return self.reply({}, 403)
                type(self).discovery_reads += 1
                # Stock Emby continues returning paired hardware with a null configuration ID.
                return self.reply(self.supported)
        if path.startswith("/emby-tuner-discover-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                if action == "state":
                    return self.reply({"discoveries": self.discovery_reads, "configReads": self.inventory_reads,
                                       "posts": self.posted, "tuners": self.configured,
                                       "unexpected": self.unexpected, "otherWrites": self.writes})
                if action == "other-client-added":
                    self.configured.append({**self.supported[1], "Id": "concurrent-configuration"})
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        if target.path != self.prefix + TUNERS:
            return super().do_POST()
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0")) or 0) or b"{}")
        expected = {"Type": "hdhomerun", "Url": "http://10.0.0.43", "DeviceId": "10000003",
                    "FriendlyName": "Available synthetic receiver", "ImportFavoritesOnly": False,
                    "AllowHWTranscoding": False}
        with self.lock:
            if target.query or not self.is_admin() or self.revoked or body != expected or self.posted:
                self.unexpected.append("Unexpected or duplicated discovered tuner Add")
                return self.reply({}, 400)
            self.posted.append(body)
            saved = {**body, "Id": "created-from-discovery", "TunerCount": 2}
            self.configured.append(saved)
            return self.reply(saved)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), EmbyTunerDiscovery) as server:
        print(f"MOONFIN_ADMIN_EMBY_TUNER_DISCOVER_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{EmbyTunerDiscovery.prefix}", flush=True)
        server.serve_forever()
