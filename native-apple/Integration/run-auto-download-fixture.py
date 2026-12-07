#!/usr/bin/env python3
"""Serve a followed series whose eligible episodes arrive after the user subscribes."""

from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import parse_qs, urlsplit


ROOT = Path(__file__).resolve().parents[1]
SHARED = run_path(ROOT / "Integration/run-native-track-fixture.py")
SERIES = {"Id": "follow-series", "Name": "Followed Episodes Fixture", "Type": "Series", "ChildCount": 1}
MOBILE = {"Static": "false", "VideoCodec": "h264", "AudioCodec": "aac", "Container": "mp4",
          "MaxWidth": "640", "VideoBitRate": "500000", "AudioBitRate": "64000"}


def wire_date(value):
    return value.isoformat().replace("+00:00", "Z")


class FollowFixture(SHARED["Fixture"]):
    def do_POST(self):
        if urlsplit(self.path).path == "/fixture/publish":
            with self.server.lock:
                self.server.publications.append(datetime.now(timezone.utc))
                return self.data({"phase": len(self.server.publications)})
        return super().do_POST()

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if route.path == "/System/Info/Public":
            return self.data({"ServerName": "Followed Episodes Fixture", "ProductName": "Jellyfin Server"})
        if route.path == "/fixture/state":
            with self.server.lock:
                return self.data({"checks": self.server.checks, "transfers": self.server.transfers.copy()})
        if not self.authorized():
            return self.reply(401)
        if route.path == f"/Users/viewer/Items/{SERIES['Id']}":
            return self.data(SERIES)
        if route.path == "/Users/viewer/Items" and query.get("SearchTerm"):
            return self.data({"Items": [SERIES], "TotalRecordCount": 1})
        if route.path == "/Shows/missing-series/Episodes":
            return self.reply(503)
        if route.path == f"/Shows/{SERIES['Id']}/Episodes":
            with self.server.lock:
                if query.get("EnableImages") == ["false"] and "DateCreated" in query.get("Fields", [""])[0].split(","):
                    self.server.checks += 1
                return self.data({"Items": self.episodes()})
        parts = route.path.strip("/").split("/")
        if len(parts) == 3 and parts[0] in {"Items", "Videos"} and parts[1].startswith("follow-"):
            item = parts[1]
            if parts[0] == "Videos" and parts[2] == "stream.mp4":
                expected = {**MOBILE, "MediaSourceId": item}
                label = "mobile360p" if all(query.get(key) == [value] for key, value in expected.items()) else "unexpected"
            elif parts[0] == "Items" and parts[2] == "Download":
                label = "original"
            else:
                return super().do_GET()
            with self.server.lock:
                self.server.transfers.append({"item": item, "quality": label})
            return self.serve_movie()
        return super().do_GET()

    def episodes(self):
        old = wire_date(self.server.opened - timedelta(days=7))
        rows = [self.episode("follow-backlog", 1, DateCreated=old, PremiereDate=old),
                self.episode("follow-undated", 2)]
        if self.server.publications:
            published = self.server.publications[0]
            release = wire_date(published)
            future = wire_date(published + timedelta(days=7))
            rows.extend([
                self.episode("follow-played", 3, DateCreated=release, UserData={"Played": True}),
                self.episode("follow-unaired", 4, DateCreated=release, PremiereDate=future),
                self.episode("follow-import", 5, DateCreated=release, PremiereDate=old),
                self.episode("follow-premiere", 6, PremiereDate=release),
            ])
        if len(self.server.publications) > 1:
            rows.append(self.episode("follow-after-stop", 7, DateCreated=wire_date(self.server.publications[1])))
        return rows

    def episode(self, item, number, **fields):
        return {"Id": item, "Name": item.replace("-", " ").title(), "Type": "Episode", "RunTimeTicks": 180_000_000,
                "ParentIndexNumber": 1, "IndexNumber": number, "SeriesId": SERIES["Id"], "SeriesName": SERIES["Name"],
                "MediaSources": [{"Id": item, "Size": len(self.server.movie), "Container": "mp4"}], **fields}


def main():
    with ThreadingHTTPServer(("127.0.0.1", 0), FollowFixture) as server:
        server.movie = (ROOT / "Resources/Demo.mp4").read_bytes()
        server.premiere_media = False
        server.premiere_tracks = False
        server.lock = Lock()
        server.opened = datetime.now(timezone.utc)
        server.publications = []
        server.transfers = []
        server.checks = 0
        print(f"MOONFIN_AUTO_DOWNLOAD_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
