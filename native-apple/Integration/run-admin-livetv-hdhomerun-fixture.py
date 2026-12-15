#!/usr/bin/env python3
"""Serve a disposable authenticated Jellyfin HDHomeRun editor fixture."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit
import json
import runpy


TUNERS = runpy.run_path(str(Path(__file__).with_name("run-admin-livetv-tuner-fixture.py")))


class HDHomeRun(TUNERS["JellyfinTuners"]):
    hosts = [
        deepcopy(TUNERS["TunerFixture"].hosts[0]),
        {"Id": "hd-two", "Type": "hdhomerun", "DeviceId": "10000001", "Url": "10.0.0.25",
         "FriendlyName": "Network tuner", "FallbackMaxStreamingBitrate": 24_000_000,
         "ImportFavoritesOnly": True, "AllowHWTranscoding": False,
         "UnknownOptions": {"revision": 1, "items": [True, None]}},
    ]

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/hdhomerun-fixture/concurrent":
            with self.lock:
                self.hosts[1]["UnknownOptions"]["revision"] = 2
                self.hosts[1]["AllowHWTranscoding"] = True
                return self.reply({})
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        if target.path != TUNERS["CONNECTIONS"]:
            return super().do_POST()
        with self.lock:
            if target.query or not self.is_admin() or self.revoked or self.headers.get_content_type() != "application/json":
                self.tuner_rejected.append("Unauthorized HDHomeRun edit")
                return self.reply({}, 403)
            proposed = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if proposed.get("Type") != "hdhomerun":
                self.tuner_rejected.append("Expected a typed HDHomeRun tuner")
                return self.reply({}, 400)
            if "Id" in proposed:
                expected = {**self.hosts[1], "ImportFavoritesOnly": False}
                if proposed != expected or proposed.get("ImportFavoritesOnly") is not False:
                    self.tuner_rejected.append("Expected exact existing HDHomeRun identity and remaining fields")
                    return self.reply({}, 400)
                self.hosts[1] = proposed
                result = proposed
            else:
                editable = {
                    "Url": "10.0.0.80:80", "FriendlyName": "Kitchen", "FallbackMaxStreamingBitrate": 30_000_000,
                    "ImportFavoritesOnly": False, "AllowHWTranscoding": True,
                }
                if any(proposed.get(key) != value for key, value in editable.items()) or proposed.get("DeviceId") is not None:
                    self.tuner_rejected.append("Expected exact new HDHomeRun settings without a claimed identifier")
                    return self.reply({}, 400)
                result = {**proposed, "Id": "hd-created", "DeviceId": "10000002"}
                self.hosts.append(result)
            self.tuner_posts.append(deepcopy(proposed))
            return self.reply(result)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), HDHomeRun) as server:
        print(f"MOONFIN_ADMIN_HDHR_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
