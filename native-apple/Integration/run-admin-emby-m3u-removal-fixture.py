#!/usr/bin/env python3
"""Confirm exact scoped Emby M3U removal on a disposable loopback provider."""

from http.server import ThreadingHTTPServer
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


HELPERS = runpy.run_path(str(Path(__file__).with_name("run-admin-emby-tuner-inventory-fixture.py")))
DELETE = HELPERS["TUNERS"] + "/Delete"
SELECTED = "remove+this &live"


class EmbyM3URemoval(HELPERS["EmbyTunerInventory"]):
    posted = []
    configured = [
        {"Id": SELECTED, "Type": "m3u", "FriendlyName": "Same Emby tuner",
         "Url": "https://source.invalid/selected.m3u?key=original-token", "DeviceId": "selected-device"},
        {"Id": "same-name-peer", "Type": "m3u", "FriendlyName": "Same Emby tuner",
         "Url": "https://source.invalid/peer.m3u?key=peer-token", "DeviceId": "peer-device"},
        {"Id": "other-type", "Type": "hdhomerun", "FriendlyName": "Other tuner", "Url": "http://tuner.invalid/"},
    ]

    def do_GET(self):
        path = urlsplit(self.path).path.removeprefix(self.prefix)
        if path.startswith("/emby-m3u-removal-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                if action == "state":
                    return self.reply({"configReads": self.inventory_reads, "typeReads": self.type_reads,
                                       "posts": self.posted, "hostIds": [row["Id"] for row in self.configured],
                                       "unexpected": self.unexpected, "otherWrites": self.writes})
                if action == "stale":
                    self.configured[0]["Url"] = "https://source.invalid/peer.m3u?key=replaced-token"
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        if target.path != self.prefix + DELETE:
            return super().do_POST()
        with self.lock:
            if (not self.is_admin() or self.revoked or parse_qs(target.query) != {"Id": [SELECTED]}
                    or self.headers.get("Content-Length") not in {None, "0"}):
                self.unexpected.append("Unexpected Emby tuner removal route or scope")
                return self.reply({}, 403)
            if not any(host["Id"] == SELECTED for host in self.configured):
                self.unexpected.append("Duplicate tuner removal request")
                return self.reply({}, 409)
            self.posted.append(SELECTED)
            self.configured[:] = [host for host in self.configured if host["Id"] != SELECTED]
            self.send_response(204)
            self.end_headers()


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), EmbyM3URemoval) as server:
        print(f"MOONFIN_ADMIN_EMBY_M3U_REMOVAL_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{EmbyM3URemoval.prefix}", flush=True)
        server.serve_forever()
