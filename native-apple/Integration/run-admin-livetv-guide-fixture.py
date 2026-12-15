#!/usr/bin/env python3
"""Serve disposable Jellyfin XMLTV guide data settings and authorization."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


TUNERS = runpy.run_path(str(Path(__file__).with_name("run-admin-livetv-tuner-fixture.py")))
CONFIG = "/System/Configuration/livetv"
PROVIDERS = "/LiveTv/ListingProviders"
DEFAULT = PROVIDERS + "/Default"


class GuideFixture:
    reads = 0
    defaults = 0
    guide_posts = []
    guide_rejected = []
    providers = [
        {"Id": "xmltv-one", "Type": "xmltv", "Path": "/srv/previous.xml",
         "MovieCategories": ["old"], "MoviePrefix": "movie:", "KidsCategories": ["kids"],
         "EnableAllTuners": True, "EnabledTuners": [], "NewsCategories": ["news"],
         "SportsCategories": ["sport"], "UserAgent": None,
         "ChannelMappings": [{"Name": "channel-one", "Value": "verify.one"}],
         "ProviderFuture": {"revision": 1, "raw": [None, "keep"]}},
        {"Id": "sd-two", "Type": "SchedulesDirect", "ListingsId": "synthetic-lineup"},
    ]
    provider_defaults = {
        "Path": None, "EnableAllTuners": True, "EnabledTuners": [],
        "MovieCategories": ["movie", "movies"], "KidsCategories": ["kids", "family"],
        "NewsCategories": ["news"], "SportsCategories": ["sport", "sports"],
        "ChannelMappings": [], "FutureDefault": {"revision": 3},
    }

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/guide-fixture/"):
            with self.lock:
                command = path.rsplit("/", 1)[-1]
                if command == "state":
                    return self.reply({"reads": self.reads, "defaults": self.defaults, "posts": self.guide_posts,
                                       "rejected": self.guide_rejected, "otherWrites": self.writes})
                if command == "concurrent":
                    self.providers[0]["ChannelMappings"] = [{"Name": "channel-one", "Value": "verify.two"}]
                    self.providers[0]["ProviderFuture"]["revision"] = 2
                    return self.reply({})
                if command == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        if path not in {CONFIG, DEFAULT, PROVIDERS}:
            return super().do_GET()
        with self.lock:
            if target.query or self.prefix or not self.is_admin() or self.revoked or path == PROVIDERS:
                self.guide_rejected.append("Unexpected guide provider read")
                return self.reply({}, 403)
            if path == DEFAULT:
                type(self).defaults += 1
                return self.reply(self.provider_defaults)
            type(self).reads += 1
            return self.reply({"ListingProviders": self.providers, "TunerHosts": self.hosts,
                               "RecordingPath": "/keep/recordings"})

    def do_POST(self):
        target = urlsplit(self.path)
        if target.path.removeprefix(self.prefix) != PROVIDERS:
            return super().do_POST()
        with self.lock:
            if (self.prefix or not self.is_admin() or self.revoked
                    or parse_qs(target.query) != {"ValidateListings": ["true"]}
                    or self.headers.get_content_type() != "application/json"):
                self.guide_rejected.append("Unexpected guide provider write")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if body.get("Type") != "xmltv":
                self.guide_rejected.append("Unexpected guide provider type")
                return self.reply({}, 400)
            if "Id" not in body and body.get("Path") == "/srv/guide.xml":
                self.guide_posts.append(deepcopy(body))
                stored = {**body, "Id": "xmltv-created"}
                self.providers.append(stored)
                return self.reply(stored)
            if body.get("Id") == "xmltv-one" and body.get("Path") == "/srv/edited.xml":
                self.guide_posts.append(deepcopy(body))
                self.providers[0] = body
                return self.reply(body)
            self.guide_rejected.append("Unexpected exact guide provider target")
            return self.reply({}, 400)


class JellyfinGuide(GuideFixture, TUNERS["JellyfinTuners"]):
    pass


class EmbyGuideIsolation(GuideFixture, TUNERS["EmbyTunerIsolation"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--emby", action="store_true")
    args = parser.parse_args()
    fixture = EmbyGuideIsolation if args.emby else JellyfinGuide
    with ThreadingHTTPServer(("127.0.0.1", 0), fixture) as server:
        print(f"MOONFIN_ADMIN_GUIDE_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{fixture.prefix}", flush=True)
        server.serve_forever()
