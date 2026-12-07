#!/usr/bin/env python3
"""Serve a chronological series with deliberately different estimated download sizes."""

from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import parse_qs, urlsplit


ROOT = Path(__file__).resolve().parents[1]
SHARED = run_path(ROOT / "Integration/run-native-track-fixture.py")
SERIES = {"Id": "budget-series", "Name": "Smart Budget Fixture", "Type": "Series", "ChildCount": 4}
EPISODES = (
    ("budget-manual", "Manual Budget Episode", 200, True),
    ("budget-watched", "Watched Budget Episode", 100, True),
    ("budget-heavy", "Heavy Budget Episode", 1_600_000_000, False),
    ("budget-small", "Small Budget Episode", 250, False),
)


class SmartBudgetFixture(SHARED["Fixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/System/Info/Public":
            return self.data({"ServerName": "Smart Budget Fixture", "ProductName": "Jellyfin Server"})
        if route.path == "/fixture/state":
            with self.server.lock:
                return self.data({"transfers": self.server.transfers.copy(), "checks": self.server.checks})
        if not self.authorized():
            return self.reply(401)
        if route.path == f"/Users/viewer/Items/{SERIES['Id']}":
            return self.data(SERIES)
        if route.path == "/Users/viewer/Items" and parse_qs(route.query).get("SearchTerm"):
            return self.data({"Items": [SERIES], "TotalRecordCount": 1})
        if route.path == f"/Shows/{SERIES['Id']}/Episodes":
            with self.server.lock:
                self.server.checks += 1
            episodes = [self.episode(number, entry) for number, entry in enumerate(EPISODES, start=1)]
            return self.data({"Items": episodes, "TotalRecordCount": len(episodes)})
        components = route.path.strip("/").split("/")
        if len(components) == 3 and components[0] == "Items" and components[2] == "Download":
            identifier = components[1]
            if identifier in {episode[0] for episode in EPISODES}:
                with self.server.lock:
                    self.server.transfers.append(identifier)
                return self.serve_movie()
        return super().do_GET()

    def episode(self, number, entry):
        identifier, name, size, played = entry
        playback = {"Played": played}
        if played:
            playback["LastPlayedDate"] = self.server.synthetic_watch_date
        return {"Id": identifier, "Name": name, "Type": "Episode", "RunTimeTicks": 180_000_000,
                "ParentIndexNumber": 1, "IndexNumber": number, "SeriesId": SERIES["Id"], "SeriesName": SERIES["Name"],
                "UserData": playback, "MediaSources": [{"Id": identifier, "Size": size, "Container": "mp4"}]}


def main():
    with ThreadingHTTPServer(("127.0.0.1", 0), SmartBudgetFixture) as server:
        server.movie = (ROOT / "Resources/Demo.mp4").read_bytes()
        server.premiere_media = False
        server.premiere_tracks = False
        server.synthetic_watch_date = (datetime.now(timezone.utc) + timedelta(hours=1)).isoformat().replace('+00:00', 'Z')
        server.lock = Lock()
        server.transfers = []
        server.checks = 0
        print(f"MOONFIN_SMART_BUDGET_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
