#!/usr/bin/env python3
"""Advertise oversized followed episodes while serving only bundled synthetic media."""

from datetime import datetime, timezone
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import urlsplit


ROOT = Path(__file__).resolve().parents[1]
FOLLOW = run_path(ROOT / "Integration/run-auto-download-fixture.py")


class StorageAlertFixture(FOLLOW["FollowFixture"]):
    def log_message(self, format, *args):
        if urlsplit(self.path).path != "/socket":
            super().log_message(format, *args)

    def episodes(self):
        rows = super().episodes()
        for row in rows:
            if row["Id"] in {"follow-import", "follow-premiere", "follow-after-stop"}:
                row["MediaSources"][0]["Size"] = 600 * 1024 * 1024
        return rows


def main():
    with ThreadingHTTPServer(("127.0.0.1", 0), StorageAlertFixture) as server:
        server.movie = (ROOT / "Resources/Demo.mp4").read_bytes()
        server.premiere_media = False
        server.premiere_tracks = False
        server.lock = Lock()
        server.opened = datetime.now(timezone.utc)
        server.publications = []
        server.transfers = []
        server.checks = 0
        print(f"MOONFIN_FOLLOWED_STORAGE_ALERT_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
