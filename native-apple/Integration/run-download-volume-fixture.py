#!/usr/bin/env python3
"""Emulate impossible and small metadata estimates while serving only a tiny synthetic MP4."""

from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import parse_qs, urlsplit


ROOT = Path(__file__).resolve().parents[1]
SHARED = run_path(ROOT / "Integration/run-native-track-fixture.py")
ITEMS = {"volume-oversized": "Oversized Volume Fixture", "volume-small": "Small Volume Fixture"}


class VolumeFixture(SHARED["Fixture"]):
    def item(self, identifier):
        size = 2**63 - 1 if identifier == "volume-oversized" else len(self.server.movie)
        return {"Id": identifier, "Name": ITEMS[identifier], "Type": "Movie", "RunTimeTicks": 180_000_000,
                "MediaSources": [{"Id": identifier, "Size": size, "Container": "mp4"}]}

    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/System/Info/Public":
            return self.data({"ServerName": "Download Volume Fixture", "ProductName": "Jellyfin Server"})
        if route.path == "/fixture/requests":
            with self.server.lock:
                return self.data({"downloads": list(self.server.downloads)})
        if not self.authorized():
            return self.reply(401)
        details = "/Users/viewer/Items/"
        if route.path.startswith(details) and (identifier := route.path[len(details):]) in ITEMS:
            return self.data(self.item(identifier))
        if route.path == "/Users/viewer/Items" and parse_qs(route.query).get("SearchTerm"):
            return self.data({"Items": [self.item(identifier) for identifier in ITEMS], "TotalRecordCount": len(ITEMS)})
        components = route.path.strip("/").split("/")
        if len(components) == 3 and components[0] == "Items" and components[2] == "Download" and components[1] in ITEMS:
            with self.server.lock:
                self.server.downloads.append(components[1])
            return self.serve_movie()
        return super().do_GET()


def main():
    with ThreadingHTTPServer(("127.0.0.1", 0), VolumeFixture) as server:
        server.movie = (ROOT / "Resources/Demo.mp4").read_bytes()
        server.premiere_media = False
        server.premiere_tracks = False
        server.lock = Lock()
        server.downloads = []
        print(f"MOONFIN_DOWNLOAD_VOLUME_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
