#!/usr/bin/env python3
"""Verify exact Emby XMLTV removal against a disposable loopback provider."""

from http.server import ThreadingHTTPServer
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit

HELPERS = runpy.run_path(str(Path(__file__).with_name("run-admin-emby-guide-inventory-fixture.py")))
SELECTED = "remove+guide &live"
DELETE = "/LiveTv/ListingProviders/Delete"


class EmbyXMLTVRemoval(HELPERS["Emby"]):
    posted = []
    providers = [
        {"Id": SELECTED, "Type": "xmltv", "Path": "https://user:password@guide.invalid/selected.xml?key=selected-secret"},
        {"Id": "xmltv-peer", "Type": "xmltv", "Path": "https://guide.invalid/peer.xml?key=original-peer-secret"},
        {"Id": "xmltv-fallback", "Type": "xmltv", "Path": 42, "ListingsId": "Unverified XMLTV listing"},
        {"Id": "emby-guide-peer", "Type": "embygn", "ListingsId": "Independent Emby lineup"},
    ]

    def do_GET(self):
        path = urlsplit(self.path).path.removeprefix(self.prefix)
        if not path.startswith("/emby-xmltv-removal-fixture/"):
            return super().do_GET()
        with self.lock:
            action = path.rsplit("/", 1)[-1]
            if action == "state":
                return self.reply({"reads": self.calls, "posts": self.posted, "providerIds": [p["Id"] for p in self.providers],
                                   "unexpected": self.unexpected, "otherWrites": self.writes,
                                   "otherGuideWrites": self.guide_writes})
            if action == "stale":
                peer = next(row for row in self.providers if row["Id"] == "xmltv-peer")
                peer["Path"] = "https://guide.invalid/peer.xml?key=replaced-peer-secret"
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
            if (parse_qs(target.query) != {"Id": [SELECTED]} or not self.is_admin() or self.revoked
                    or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get("Content-Length") not in {None, "0"} or self.posted):
                self.unexpected.append("Unexpected XMLTV removal identity, scope or repeated write")
                return self.reply({}, 403)
            self.posted.append(SELECTED)
            self.providers[:] = [row for row in self.providers if row["Id"] != SELECTED]
            # The server applied the removal before losing the write acknowledgement.
            return self.reply({}, 503)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), EmbyXMLTVRemoval) as server:
        print(f"MOONFIN_ADMIN_EMBY_XMLTV_REMOVAL_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{EmbyXMLTVRemoval.prefix}", flush=True)
        server.serve_forever()
