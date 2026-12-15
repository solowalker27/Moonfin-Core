#!/usr/bin/env python3
"""Exercise Emby's authenticated XMLTV create/edit against a disposable loopback fixture."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
from pathlib import Path
import json
import runpy
from urllib.parse import parse_qs, urlsplit

HELPERS = runpy.run_path(str(Path(__file__).with_name("run-admin-emby-guide-inventory-fixture.py")))
ROUTE = "/LiveTv/ListingProviders"
DEFAULTS = {
    "ChannelMappings": [],
    "EnableAllTuners": True,
    "EnabledTuners": [],
    "KidsCategories": [],
    "MovieCategories": [],
    "NewsCategories": [],
    "SportsCategories": [],
    "TvgShiftTicks": 0,
}


class EmbyXMLTV(HELPERS["Emby"]):
    posted = []
    providers = [
        {**deepcopy(DEFAULTS), "Id": "existing-xmltv", "Type": "xmltv", "Path": "/srv/guide/existing.xml",
         "MoviePrefix": "Old prefix", "NewsCategories": ["Baseline"], "UnknownSettings": {"revision": 1}},
        {**deepcopy(DEFAULTS), "Id": "peer-xmltv", "Type": "xmltv", "Path": "/srv/guide/peer.xml"},
        {"Id": "emby-guide-config", "Type": "embygn", "ListingsId": "Fixture Lineup"},
    ]

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path == ROUTE + "/Default":
            with self.lock:
                if (target.path != self.prefix + path or target.query or not self.is_admin() or self.revoked
                        or self.headers.get("Cache-Control") != "no-store"):
                    self.unexpected.append("Unexpected or unauthorized XMLTV defaults read")
                    return self.reply({}, 403)
                self.calls.append(path)
                return self.reply(DEFAULTS)
        if path.startswith("/emby-xmltv-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                if action == "state":
                    return self.reply({"reads": self.calls, "posts": self.posted, "providers": self.providers,
                                       "unexpected": self.unexpected, "otherWrites": self.writes,
                                       "otherGuideWrites": self.guide_writes})
                if action == "concurrent":
                    current = self.providers[0]
                    current["ChannelMappings"] = [{"Name": "A concurrent mapping", "Value": "preserved"}]
                    current["EnableAllTuners"] = False
                    current["EnabledTuners"] = ["not-a-guide-provider"]
                    current["UnknownSettings"]["revision"] = 2
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        if target.path != self.prefix + ROUTE:
            return super().do_POST()
        with self.lock:
            if (parse_qs(target.query) != {"ValidateListings": ["true"]} or not self.is_admin() or self.revoked
                    or self.headers.get_content_type() != "application/json" or self.headers.get("Cache-Control") != "no-store"):
                self.unexpected.append("Unexpected or unauthorized XMLTV write")
                return self.reply({}, 403)
            values = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if not self.posted:
                expected = {**DEFAULTS, "Type": "xmltv", "Path": "/srv/guide/created.xml", "MoviePrefix": None,
                            "UserAgent": None, "MovieCategories": ["Film", "Feature"]}
                if values != expected:
                    self.unexpected.append("Unexpected XMLTV creation fields")
                    return self.reply({}, 400)
                saved = {**values, "Id": "created-xmltv"}
            elif len(self.posted) == 1:
                expected = {**self.providers[0], "Path": "http://guide.invalid/edited.xml",
                            "NewsCategories": ["World", "Local"]}
                if values != expected:
                    self.unexpected.append("Unexpected XMLTV edit fields or selected identity")
                    return self.reply({}, 400)
                saved = values
            else:
                self.unexpected.append("Unexpected repeated XMLTV write")
                return self.reply({}, 400)
            self.posted.append(deepcopy(values))
            saved = {key: item for key, item in saved.items() if item is not None}
            if saved["Id"] == "created-xmltv":
                self.providers.append(deepcopy(saved))
            else:
                self.providers[0] = deepcopy(saved)
            return self.reply(saved)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), EmbyXMLTV) as server:
        print(f"MOONFIN_ADMIN_EMBY_XMLTV_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{EmbyXMLTV.prefix}", flush=True)
        server.serve_forever()
