#!/usr/bin/env python3
"""Exercise library-item links from the signed Jellyfin notification client."""

from http.server import ThreadingHTTPServer
from pathlib import Path
import re
from runpy import run_path
from threading import Lock
from urllib.parse import urlsplit

SHARED = run_path(Path(__file__).with_name("run-seerr-notifications-fixture.py"))
PREFIX = "a19882409de0491d8ad720831410"
ITEMS = {
    PREFIX + "0001": ("Notification Catalog Film", "Movie", "Loaded from the active Jellyfin library."),
    PREFIX + "0002": ("System Notification Catalog Film", "Movie", "Opened from the warm system notification."),
    PREFIX + "0004": ("Wrong Title Must Stay Hidden", "Movie", "Mismatched response identity."),
    PREFIX + "0005": ("Unknown Title Must Stay Hidden", "UnknownNotificationMedia", "Unsupported response type."),
}


class Fixture(SHARED["Fixture"]):
    def log_message(self, *_):
        pass

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/fixture/receipt":
            with self.server.lock:
                return self.reply(200, {"openStreams": len(self.server.streams), "posts": self.server.posts[:],
                                        "calls": self.server.calls[:], "itemReads": self.server.item_reads[:]})
        if match := re.fullmatch(r"/Users/([^/]+)/Items/([0-9a-f]{32})", path):
            user, item_id = match.groups()
            profile = self.profile()
            with self.server.lock:
                self.server.item_reads.append({"profile": profile or "anonymous", "user": user, "id": item_id})
            if profile != "manager" or user != profile or item_id == PREFIX + "0006":
                return self.reply(403)
            if item_id not in ITEMS:
                return self.reply(404)
            title, kind, overview = ITEMS[item_id]
            response_id = PREFIX + "9999" if item_id == PREFIX + "0004" else item_id
            return self.reply(200, {"Name": title, "Id": response_id, "Type": kind, "MediaType": "Video",
                                    "Overview": overview, "RunTimeTicks": 36000000000})
        return super().do_GET()


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.preferences = dict(SHARED["INITIAL"])
        server.lock = Lock()
        server.streams = set()
        server.posts = []
        server.calls = []
        server.rejected_notifications = 0
        server.item_reads = []
        print(f"MOONFIN_SEERR_LIBRARY_ITEM_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
