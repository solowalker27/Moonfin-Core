#!/usr/bin/env python3
"""Serve authenticated recording defaults for disposable Jellyfin and Emby workflows."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit
import argparse
import json
import runpy


BRANDING = runpy.run_path(str(Path(__file__).with_name("run-admin-branding-fixture.py")))
CONFIGURATION = "/System/Configuration/livetv"


class RecordingDefaults:
    wake_after_first_save = True
    omit_automatic_guide_days = False
    config_reads = 0
    config_posts = []
    config_rejections = []
    values = {
        "GuideDays": 21,
        "WakeServer": False,
        "PrePaddingSeconds": 90,
        "PostPaddingSeconds": 150,
        "TunerHosts": [{"Id": "one", "Type": "m3u"}],
        "ListingProviders": [{"Id": "guide", "Type": "xmltv"}],
        "RecordingPath": "/recordings",
        "Future": {"revision": 1, "flags": [False, None]},
    }

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/recording-defaults-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                if action == "state":
                    return self.reply({"reads": self.config_reads, "posts": self.config_posts,
                                       "readbackKeys": sorted(self.values),
                                       "rejected": self.config_rejections, "otherWrites": self.writes})
                if action == "concurrent":
                    self.values["Future"]["revision"] = 2
                    self.values["PostPaddingSeconds"] = 210
                    self.values["TunerHosts"].append({"Id": "peer", "Type": "hdhomerun"})
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        if path != CONFIGURATION:
            return super().do_GET()
        with self.lock:
            if (target.path != self.prefix + CONFIGURATION or target.query or not self.is_admin() or self.revoked
                    or (self.prefix and self.headers.get("Cache-Control") != "no-store")):
                self.config_rejections.append("Unexpected recording defaults read")
                return self.reply({}, 403)
            type(self).config_reads += 1
            return self.reply(self.values)

    def do_POST(self):
        target = urlsplit(self.path)
        if target.path.removeprefix(self.prefix) != CONFIGURATION:
            return super().do_POST()
        with self.lock:
            if (target.path != self.prefix + CONFIGURATION or target.query or not self.is_admin() or self.revoked
                    or self.headers.get_content_type() != "application/json"
                    or (self.prefix and self.headers.get("Cache-Control") != "no-store")):
                self.config_rejections.append("Unexpected recording defaults write")
                return self.reply({}, 403)
            proposed = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            expected = {**self.values, "GuideDays": None, "WakeServer": self.wake_after_first_save, "PrePaddingSeconds": 75}
            if (proposed != expected or type(proposed.get("PrePaddingSeconds")) is not int
                    or proposed.get("WakeServer") is not self.wake_after_first_save):
                self.config_rejections.append("Expected exact dirty recording settings with concurrent fields preserved")
                return self.reply({}, 400)
            self.config_posts.append(deepcopy(proposed))
            self.values.update(proposed)
            if self.omit_automatic_guide_days and proposed["GuideDays"] is None:
                del self.values["GuideDays"]
            self.send_response(204)
            self.end_headers()


class Jellyfin(RecordingDefaults, BRANDING["JellyfinBrandingFixture"]):
    pass


class Emby(RecordingDefaults, BRANDING["EmbyBrandingFixture"]):
    values = deepcopy(RecordingDefaults.values)
    values["WakeServer"] = True
    wake_after_first_save = False
    omit_automatic_guide_days = True


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--emby", action="store_true")
    fixture = Emby if parser.parse_args().emby else Jellyfin
    with ThreadingHTTPServer(("127.0.0.1", 0), fixture) as server:
        print(f"MOONFIN_ADMIN_RECORDING_DEFAULTS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{fixture.prefix}", flush=True)
        server.serve_forever()
