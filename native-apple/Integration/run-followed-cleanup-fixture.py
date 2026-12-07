#!/usr/bin/env python3
"""Serve synthetic followed episodes with specific watched dates."""

import argparse
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import urlsplit


ROOT = Path(__file__).resolve().parents[1]
FOLLOW = run_path(ROOT / "Integration/run-auto-download-fixture.py")


class CleanupFixture(FOLLOW["FollowFixture"]):
    def do_POST(self):
        if urlsplit(self.path).path == "/fixture/watch-oldest":
            with self.server.lock:
                self.server.oldest_watched = True
                return self.data({"watched": "follow-import"})
        return super().do_POST()

    def episodes(self):
        rows = super().episodes()
        if self.server.variant == "ui":
            if self.server.oldest_watched:
                for row in rows:
                    if row["Id"] == "follow-import":
                        row["UserData"] = {"Played": True}
            return rows

        durations = {"cleanup-week": 192, "cleanup-day": 48, "cleanup-recent": 2,
                     "cleanup-undated": None, "cleanup-kept": 192, "cleanup-pending": 192,
                     "cleanup-playing": 192, "cleanup-manual": 192, "cleanup-smart": 192,
                     "cleanup-legacy": 192, "cleanup-wrong-series": 192}
        for number, (item, hours) in enumerate(durations.items(), start=10):
            played = {"Played": True}
            if hours is not None:
                played["LastPlayedDate"] = FOLLOW["wire_date"](self.server.opened - timedelta(hours=hours))
            rows.append(self.episode(item, number, UserData=played))
        rows.append(self.episode("cleanup-unplayed", 30, UserData={"Played": False}))
        return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("variant", choices=["units", "ui"])
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", 0), CleanupFixture) as server:
        server.movie = (ROOT / "Resources/Demo.mp4").read_bytes()
        server.premiere_media = False
        server.premiere_tracks = False
        server.lock = Lock()
        server.opened = datetime.now(timezone.utc)
        server.publications = []
        server.transfers = []
        server.checks = 0
        server.variant = args.variant
        server.oldest_watched = False
        print(f"MOONFIN_FOLLOWED_CLEANUP_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
