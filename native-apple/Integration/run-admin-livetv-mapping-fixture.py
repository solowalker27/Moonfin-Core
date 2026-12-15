#!/usr/bin/env python3
"""Serve disposable Jellyfin XMLTV channel mapping settings and authorization."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


GUIDE = runpy.run_path(str(Path(__file__).with_name("run-admin-livetv-guide-fixture.py")))
OPTIONS = "/LiveTv/ChannelMappingOptions"
MAPPINGS = "/LiveTv/ChannelMappings"


class MappingFixture(GUIDE["JellyfinGuide"]):
    providers = [
        {"Id": "xmltv-one", "Type": "xmltv", "Path": "/srv/first.xml", "ChannelMappings": []},
        {"Id": "xmltv-peer", "Type": "xmltv", "Path": "/srv/peer.xml", "ChannelMappings": []},
    ]
    option_reads = []
    mapping_posts = []
    mapping_rejected = []
    assigned = "verify.one"

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path
        if path == "/mapping-fixture/state":
            with self.lock:
                return self.reply({"options": self.option_reads, "posts": self.mapping_posts,
                                   "rejected": self.mapping_rejected, "otherWrites": self.writes})
        if path == "/mapping-fixture/revoke":
            with self.lock:
                type(self).revoked = True
                return self.reply({})
        if path != OPTIONS:
            return super().do_GET()
        query = parse_qs(target.query)
        with self.lock:
            if not self.is_admin() or self.revoked or query not in ({"providerId": ["xmltv-one"]}, {"providerId": ["xmltv-peer"]}):
                self.mapping_rejected.append("Unexpected mapping options query")
                return self.reply({}, 403)
            provider = query["providerId"][0]
            self.option_reads.append(provider)
            options = [{"Id": "verify.two", "Name": "Verify Two"}, {"Id": "verify.one", "Name": "Verify One"}]
            selected = self.assigned
            if provider == "xmltv-peer":
                options = [{"Id": "verify.two", "Name": "Peer Two"}, {"Id": "peer.only", "Name": "Peer Only"}]
                selected = "peer.only"
            match = next(channel for channel in options if channel["Id"] == selected)
            return self.reply({"ProviderName": "XmlTV", "ProviderChannels": options, "Mappings": [],
                              "TunerChannels": [{"Id": "m3u-main", "Name": "101 Verify One",
                                                 "ProviderChannelId": match["Id"], "ProviderChannelName": match["Name"]}]})

    def do_POST(self):
        target = urlsplit(self.path)
        if target.path != MAPPINGS:
            return super().do_POST()
        with self.lock:
            if target.query or not self.is_admin() or self.revoked or self.headers.get_content_type() != "application/json":
                self.mapping_rejected.append("Unexpected mapping request scope")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            expected = {"ProviderId": "xmltv-one", "TunerChannelId": "m3u-main", "ProviderChannelId": "verify.two"}
            if body != expected or self.mapping_posts:
                self.mapping_rejected.append("Unexpected provider or channel pair")
                return self.reply({}, 400)
            self.mapping_posts.append(deepcopy(body))
            type(self).assigned = "verify.two"
            return self.reply({"Id": "m3u-main", "Name": "101 Verify One",
                               "ProviderChannelId": "verify.two", "ProviderChannelName": "Verify Two"})


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), MappingFixture) as server:
        print(f"MOONFIN_ADMIN_MAPPING_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
