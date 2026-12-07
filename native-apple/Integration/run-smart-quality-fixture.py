#!/usr/bin/env python3
"""Serve one synthetic Smart Downloads series and record the authenticated rendition request."""

from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import parse_qs, urlsplit


ROOT = Path(__file__).resolve().parents[1]
SHARED = run_path(ROOT / "Integration/run-native-track-fixture.py")
SERIES = {"Id": "smart-quality-series", "Name": "Smart Quality Fixture", "Type": "Series", "ChildCount": 1}
EPISODE = {"Id": "smart-quality-episode", "Name": "Fixture Episode", "Type": "Episode", "RunTimeTicks": 180_000_000,
           "ParentIndexNumber": 1, "IndexNumber": 1, "SeriesId": SERIES["Id"], "SeriesName": SERIES["Name"]}
SOURCE = "smart-quality-source"


class SmartQualityFixture(SHARED["Fixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/System/Info/Public":
            return self.data({"ServerName": "Smart Quality Fixture", "ProductName": "Jellyfin Server"})
        if route.path == "/fixture/transfers":
            with self.server.lock:
                return self.data({"transfers": self.server.transfers.copy()})
        if not self.authorized():
            return self.reply(401)
        if route.path == f"/Users/viewer/Items/{SERIES['Id']}":
            return self.data(SERIES)
        if route.path == "/Users/viewer/Items" and parse_qs(route.query).get("SearchTerm"):
            return self.data({"Items": [SERIES], "TotalRecordCount": 1})
        if route.path == f"/Shows/{SERIES['Id']}/Episodes":
            episode = {**EPISODE, "MediaSources": [{"Id": SOURCE, "Size": len(self.server.movie), "Container": "mp4"}]}
            return self.data({"Items": [episode], "TotalRecordCount": 1})
        if route.path == f"/Videos/{EPISODE['Id']}/stream.mp4":
            query = parse_qs(route.query)
            expected = {"Container": "mp4", "VideoCodec": "h264", "AudioCodec": "aac", "MediaSourceId": SOURCE,
                        "MaxWidth": "640", "VideoBitRate": "500000", "AudioBitRate": "64000", "Static": "false"}
            if any(query.get(key) != [value] for key, value in expected.items()):
                return self.reply(422)
            with self.server.lock:
                self.server.transfers.append("mobile360p")
            return self.serve_movie()
        if route.path == f"/Items/{EPISODE['Id']}/Download":
            with self.server.lock:
                self.server.transfers.append("original")
            return self.serve_movie()
        return super().do_GET()


def main():
    with ThreadingHTTPServer(("127.0.0.1", 0), SmartQualityFixture) as server:
        server.movie = (ROOT / "Resources/Demo.mp4").read_bytes()
        server.premiere_media = False
        server.premiere_tracks = False
        server.lock = Lock()
        server.transfers = []
        print(f"MOONFIN_SMART_QUALITY_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
