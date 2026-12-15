#!/usr/bin/env python3
"""Confirm exact native Emby HDHomeRun saves on an isolated authenticated fixture."""

from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import urlsplit


HELPERS = runpy.run_path(str(Path(__file__).with_name("run-admin-emby-tuner-inventory-fixture.py")))
FIELDS = {"Type", "Url", "FriendlyName", "ImportFavoritesOnly", "AllowHWTranscoding"}


class EmbyHDHomeRun(HELPERS["EmbyTunerInventory"]):
    mutations = []
    configured = [
        {"Id": "existing-hd", "Type": "hdhomerun", "FriendlyName": "Existing HD receiver", "Url": "10.0.0.50",
         "DeviceId": "10000001", "ImportFavoritesOnly": False, "AllowHWTranscoding": True,
         "TunerCount": 2, "FallbackMaxStreamingBitrate": 27000000, "ProviderData": {"revision": 1}},
        {"Id": "peer-hd", "Type": "hdhomerun", "FriendlyName": "Existing HD receiver", "Url": "10.0.0.51",
         "DeviceId": "10000002", "ProviderData": {"kept": True}},
        {"Id": "existing-m3u", "Type": "m3u", "FriendlyName": "Existing playlist", "Url": "/fixture/kept.m3u"},
    ]
    advertised = [{"Id": "hdhomerun", "Name": "HD Homerun"}, {"Id": "m3u", "Name": "M3U"}]

    def do_GET(self):
        path = urlsplit(self.path).path.removeprefix(self.prefix)
        if path.startswith("/emby-hdhr-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                if action == "state":
                    return self.reply({"configReads": self.inventory_reads, "typeReads": self.type_reads,
                                       "posts": self.mutations, "tuners": self.configured,
                                       "unexpected": self.unexpected, "otherWrites": self.writes})
                if action == "concurrent":
                    self.configured[0]["ProviderData"]["revision"] = 2
                    self.configured[0]["TunerCount"] = 4
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        if target.path.removeprefix(self.prefix) != HELPERS["TUNERS"]:
            return super().do_POST()
        with self.lock:
            if (target.path != self.prefix + HELPERS["TUNERS"] or target.query or not self.is_admin()
                    or self.revoked or self.headers.get_content_type() != "application/json"):
                self.unexpected.append("Unexpected or unauthorized Emby tuner write")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if body.get("Type") != "hdhomerun":
                self.unexpected.append("Unexpected HDHomeRun tuner type")
                return self.reply({}, 400)
            if "Id" not in body:
                if (set(body) != FIELDS or body.get("Url") != "10.0.0.60"
                        or any(host["Id"] == "created-hd" for host in self.configured)):
                    self.unexpected.append("Unexpected HDHomeRun addition")
                    return self.reply({}, 400)
                self.mutations.append(body)
                saved = {**body, "Id": "created-hd", "DeviceId": "10000004"}
                self.configured.append(saved)
                return self.reply(saved)

            current = self.configured[0]
            if body != {**current, "FriendlyName": "Renamed HD receiver", "Url": "http://10.0.0.80"}:
                self.unexpected.append("Unexpected HDHomeRun update")
                return self.reply({}, 400)
            self.mutations.append(body)
            saved = {**body, "DeviceId": "10000003"}
            self.configured[0] = saved
            return self.reply(saved)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), EmbyHDHomeRun) as server:
        print(f"MOONFIN_ADMIN_EMBY_HDHR_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{EmbyHDHomeRun.prefix}", flush=True)
        server.serve_forever()
