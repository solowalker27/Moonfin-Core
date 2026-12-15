#!/usr/bin/env python3
"""Serve authorized, disposable Jellyfin tuner discovery and explicit Add."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit
import json
import runpy


TUNERS = runpy.run_path(str(Path(__file__).with_name("run-admin-livetv-tuner-fixture.py")))
DISCOVER = "/LiveTv/Tuners/Discover"
SOURCE = {"Type": "hdhomerun", "FriendlyName": "Discovered antenna", "DeviceId": "1000ab03",
          "Url": "http://10.0.0.90", "TunerCount": 2}


class DiscoverFixture(TUNERS["JellyfinTuners"]):
    hosts = [
        deepcopy(TUNERS["TunerFixture"].hosts[0]),
        {"Id": "hd-two", "Type": "hdhomerun", "DeviceId": "1000AB01", "Url": "10.0.0.25",
         "FriendlyName": "Network tuner", "FallbackMaxStreamingBitrate": 24_000_000},
    ]
    mode = "empty"
    scans = []

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path.startswith("/discover-fixture/"):
            with self.lock:
                action = target.path.rsplit("/", 1)[-1]
                if action == "state":
                    return self.reply({"scans": self.scans, "posts": self.tuner_posts, "deletes": self.tuner_deletes,
                                       "hostIds": [host["Id"] for host in self.hosts], "rejected": self.tuner_rejected,
                                       "otherWrites": self.writes})
                if action in {"available", "disappeared"}:
                    type(self).mode = action
                    return self.reply({})
                return self.reply({}, 404)
        if target.path != DISCOVER:
            return super().do_GET()
        with self.lock:
            if parse_qs(target.query) != {"NewDevicesOnly": ["true"]} or not self.is_admin() or self.revoked:
                self.tuner_rejected.append("Unexpected discovery authorization or query")
                return self.reply({}, 403)
            self.scans.append(self.mode)
            if self.mode != "available":
                return self.reply([])
            ignored = [
                {**SOURCE, "FriendlyName": "Already configured duplicate", "DeviceId": "1000ab01", "Url": "http://10.0.0.25/"},
                {**SOURCE, "FriendlyName": "Ambiguous result one", "DeviceId": "conflict", "Url": "http://10.0.0.30"},
                {**SOURCE, "FriendlyName": "Ambiguous result two", "DeviceId": "CONFLICT", "Url": "http://10.0.0.31"},
            ]
            return self.reply([*ignored, SOURCE, SOURCE])

    def do_POST(self):
        target = urlsplit(self.path)
        if target.path != TUNERS["CONNECTIONS"]:
            return super().do_POST()
        with self.lock:
            if target.query or not self.is_admin() or self.revoked or self.headers.get_content_type() != "application/json":
                self.tuner_rejected.append("Unauthorized discovery addition")
                return self.reply({}, 403)
            proposed = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if (self.mode != "available" or "Id" in proposed or self.tuner_posts
                    or any(proposed.get(key) != SOURCE[key] for key in ("Type", "FriendlyName", "DeviceId", "Url", "TunerCount"))):
                self.tuner_rejected.append("Unexpected synthesized discovery addition")
                return self.reply({}, 400)
            self.tuner_posts.append(deepcopy(proposed))
            result = {**proposed, "Id": "hd-discovered"}
            self.hosts.append(result)
            return self.reply(result)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), DiscoverFixture) as server:
        print(f"MOONFIN_ADMIN_DISCOVER_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
