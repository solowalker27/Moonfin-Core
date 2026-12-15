#!/usr/bin/env python3
"""Verify exact Emby HDHomeRun removal with a disposable loopback provider."""

from http.server import ThreadingHTTPServer
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit

HELPERS = runpy.run_path(str(Path(__file__).with_name("run-admin-emby-tuner-inventory-fixture.py")))
DELETE = HELPERS["TUNERS"] + "/Delete"
SELECTED = "hd+remove &live"


class EmbyHDHomeRunRemoval(HELPERS["EmbyTunerInventory"]):
    posted = []
    configured = [
        {"Id": SELECTED, "Type": "hdhomerun", "FriendlyName": "Same HDHomeRun",
         "Url": "10.0.0.40", "DeviceId": "10000001"},
        {"Id": "peer-hd", "Type": "hdhomerun", "FriendlyName": "Same HDHomeRun",
         "Url": "http://10.0.0.41", "DeviceId": "10000002"},
        {"Id": "playlist", "Type": "m3u", "FriendlyName": "Independent playlist",
         "Url": "https://source.invalid/playlist.m3u", "DeviceId": "playlist-device"},
    ]

    def do_GET(self):
        path = urlsplit(self.path).path.removeprefix(self.prefix)
        if not path.startswith("/emby-hdhr-removal-fixture/"):
            return super().do_GET()
        with self.lock:
            action = path.rsplit("/", 1)[-1]
            if action == "state":
                return self.reply({"configReads": self.inventory_reads, "typeReads": self.type_reads,
                                   "posts": self.posted, "hostIds": [row["Id"] for row in self.configured],
                                   "devices": {row["Id"]: row["DeviceId"] for row in self.configured},
                                   "unexpected": self.unexpected, "otherWrites": self.writes})
            if action == "stale":
                peer = next(row for row in self.configured if row["Id"] == "peer-hd")
                peer["DeviceId"] = "10000004"
                return self.reply({})
            if action == "revoke":
                type(self).revoked = True
                return self.reply({})
            return self.reply({}, 404)

    def do_POST(self):
        target = urlsplit(self.path)
        if target.path != self.prefix + DELETE:
            return super().do_POST()
        with self.lock:
            if (not self.is_admin() or self.revoked or parse_qs(target.query) != {"Id": [SELECTED]}
                    or self.headers.get("Content-Length") not in {None, "0"}):
                self.unexpected.append("Unexpected HDHomeRun removal target or access")
                return self.reply({}, 403)
            if not any(host["Id"] == SELECTED for host in self.configured):
                self.unexpected.append("Duplicate HDHomeRun removal")
                return self.reply({}, 409)
            self.posted.append(SELECTED)
            self.configured[:] = [host for host in self.configured if host["Id"] != SELECTED]
            # The server applied the removal before an intermediary lost confirmation.
            return self.reply({}, 503)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), EmbyHDHomeRunRemoval) as server:
        print(f"MOONFIN_ADMIN_EMBY_HDHR_REMOVAL_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{EmbyHDHomeRunRemoval.prefix}", flush=True)
        server.serve_forever()
