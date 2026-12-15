#!/usr/bin/env python3
"""Serve disposable Jellyfin XMLTV guide removal and reconciliation."""

from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit
import runpy


GUIDE = runpy.run_path(str(Path(__file__).with_name("run-admin-livetv-guide-fixture.py")))
PROVIDERS = "/LiveTv/ListingProviders"


class GuideRemovalFixture(GUIDE["JellyfinGuide"]):
    providers = [
        {"Id": "xmltv-one", "Type": "xmltv", "Path": "/srv/selected.xml", "ChannelMappings": []},
        {"Id": "xmltv-peer", "Type": "xmltv", "Path": "/srv/peer.xml", "ChannelMappings": []},
    ]
    deletes = []
    removal_rejected = []
    keep_after_delete = False

    def do_GET(self):
        target = urlsplit(self.path)
        if not target.path.startswith("/guide-removal-fixture/"):
            return super().do_GET()
        with self.lock:
            command = target.path.rsplit("/", 1)[-1]
            if command == "state":
                return self.reply({"reads": self.reads, "deletes": self.deletes,
                                   "providers": self.providers, "rejected": self.removal_rejected + self.guide_rejected,
                                   "posts": self.guide_posts, "otherWrites": self.writes})
            if command == "replace-peer":
                self.providers[0]["Path"] = "/srv/replacement.xml"
                return self.reply({})
            if command == "unconfirmed":
                type(self).keep_after_delete = True
                return self.reply({})
            if command == "revoke":
                type(self).revoked = True
                return self.reply({})
            return self.reply({}, 404)

    def do_DELETE(self):
        target = urlsplit(self.path)
        query = parse_qs(target.query)
        with self.lock:
            if (target.path != PROVIDERS or not self.is_admin() or self.revoked
                    or self.headers.get("Content-Length") not in {None, "0"}):
                self.removal_rejected.append("Unexpected guide provider removal")
                return self.reply({}, 403)
            expected = "xmltv-peer" if self.keep_after_delete else "xmltv-one"
            if query != {"id": [expected]} or expected in self.deletes:
                self.removal_rejected.append("Unexpected or repeated removal target")
                return self.reply({}, 400)
            self.deletes.append(expected)
            if not self.keep_after_delete:
                self.providers[:] = [provider for provider in self.providers if provider["Id"] != expected]
            self.send_response(204)
            self.end_headers()


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), GuideRemovalFixture) as server:
        print(f"MOONFIN_ADMIN_GUIDE_REMOVAL_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
