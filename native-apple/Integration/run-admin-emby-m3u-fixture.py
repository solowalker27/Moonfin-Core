#!/usr/bin/env python3
"""Confirm exact Emby M3U create and edit operations on disposable loopback."""

from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import urlsplit


TUNERS = runpy.run_path(str(Path(__file__).with_name("run-admin-emby-tuner-inventory-fixture.py")))
FIELDS = {"Url", "FriendlyName", "UserAgent", "TunerCount", "ImportFavoritesOnly", "AllowHWTranscoding"}


class EmbyM3UTuners(TUNERS["EmbyTunerInventory"]):
    mutations = []
    configured = [
        {"Id": "existing-playlist", "Type": "m3u", "FriendlyName": "Existing Emby playlist", "TunerCount": 1,
         "Url": "/fixture/existing.m3u", "UserAgent": "Existing player", "DeviceId": None,
         "ProviderData": {"revision": 1}, "AllowStreamSharing": True,
         "ImportFavoritesOnly": False, "AllowHWTranscoding": True},
        {"Id": "preserved-network", "Type": "hdhomerun", "FriendlyName": "Preserved network tuner",
         "Url": "http://tuner.invalid/", "ProviderData": {"keep": True}},
    ]
    advertised = [{"Id": "hdhomerun", "Name": "HD Homerun"}, {"Id": "m3u", "Name": "M3U"}]

    def do_GET(self):
        path = urlsplit(self.path).path.removeprefix(self.prefix)
        if path.startswith("/emby-m3u-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                if action == "state":
                    return self.reply({"configReads": self.inventory_reads, "typeReads": self.type_reads,
                                       "posts": self.mutations, "tuners": self.configured,
                                       "unexpected": self.unexpected, "otherWrites": self.writes})
                if action == "concurrent":
                    self.configured[0]["ProviderData"]["revision"] = 2
                    self.configured[0]["AllowStreamSharing"] = False
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        if target.path.removeprefix(self.prefix) != TUNERS["TUNERS"]:
            return super().do_POST()
        with self.lock:
            if (target.path != self.prefix + TUNERS["TUNERS"] or target.query or not self.is_admin()
                    or self.revoked or self.headers.get_content_type() != "application/json"):
                self.unexpected.append("Unexpected or unauthorized Emby tuner write")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if body.get("Type") != "m3u":
                self.unexpected.append("Unexpected tuner type")
                return self.reply({}, 400)
            identity = body.get("Id")
            if identity is None:
                if (set(body) - FIELDS - {"Type"} or body.get("Url") != "/fixture/new.m3u"
                        or any(host["Id"] == "added-playlist" for host in self.configured)):
                    self.unexpected.append("Unexpected tuner addition")
                    return self.reply({}, 400)
                self.mutations.append(body)
                saved = {**body, "Id": "added-playlist", "DeviceId": None}
                self.configured.append(saved)
                return self.reply(saved)
            current = self.configured[0]
            if identity != current["Id"] or body != {**current, "FriendlyName": "Renamed Emby playlist"}:
                self.unexpected.append("Unexpected existing tuner update")
                return self.reply({}, 400)
            self.mutations.append(body)
            self.configured[0] = body
            return self.reply(body)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), EmbyM3UTuners) as server:
        print(f"MOONFIN_ADMIN_EMBY_M3U_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{EmbyM3UTuners.prefix}", flush=True)
        server.serve_forever()
