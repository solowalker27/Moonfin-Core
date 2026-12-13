#!/usr/bin/env python3
"""Exercise authenticated Moonfin Jellyfin recaps on a disposable loopback server."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from threading import Event, Lock
from urllib.parse import parse_qs, urlsplit


USER_PATH = "/Plugins/AchievementBadges/users/viewer"
RECAPS = {
    "week": {"MoviesWatched": 1, "TopGenres": [{"Name": "Stale Week", "Count": 1}]},
    "month": {
        "MoviesWatched": 4,
        "EpisodesWatched": 9,
        "DaysWatched": 6,
        "BadgesUnlocked": 2,
        "TopGenres": [{"Name": "Monthly Drama", "Count": 7}],
        "TopDirectors": [{"Name": "Monthly Director", "Count": 3}],
        "TopActors": [{"Name": "Monthly Lead", "Count": 5}],
    },
    "year": {"MoviesWatched": 26, "TopGenres": [{"Name": "Yearly Comedy", "Count": 9}]},
}


class Fixture(BaseHTTPRequestHandler):
    lock = Lock()
    week_release = Event()
    week_finished = Event()
    reads = []
    writes = []

    def reply(self, payload, status=200):
        body = json.dumps(payload).encode()
        try:
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def authorized(self):
        return 'Token="fixture-viewer"' in self.headers.get("Authorization", "")

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/Users/AuthenticateByName":
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
            if body == {"Username": "viewer", "Pw": ""}:
                self.reply({"User": {"Id": "viewer", "Name": "Fixture Viewer"}, "AccessToken": "fixture-viewer"})
            else:
                self.reply({}, 401)
        elif path == USER_PATH + "/login-ping" and self.authorized():
            self.reply({})
        else:
            self.record_write()

    def record_write(self):
        with self.lock:
            self.writes.append(f"{self.command} {urlsplit(self.path).path}")
        self.reply({}, 404)

    do_PUT = record_write
    do_PATCH = record_write
    do_DELETE = record_write

    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == "/fixture/state":
            with self.lock:
                self.reply({"reads": self.reads, "writes": self.writes, "weekFinished": self.week_finished.is_set()})
        elif url.path == "/fixture/release-week":
            self.week_release.set()
            self.reply({})
        elif url.path == "/System/Info/Public":
            self.reply({"ServerName": "Achievement Recap Fixture", "Version": "12.4.0"})
        elif not self.authorized():
            self.reply({}, 401)
        elif url.path == "/Plugins/AchievementBadges/public-config":
            self.reply({"LeaderboardEnabled": False, "ForcePrivacyMode": True})
        elif url.path == USER_PATH + "/summary":
            self.reply({"Score": 12, "Unlocked": 1, "Total": 5})
        elif url.path == USER_PATH:
            self.reply([])
        elif url.path == USER_PATH + "/recap":
            self.recap(parse_qs(url.query))
        elif url.path == "/Users/Me":
            self.reply({"Id": "viewer", "Name": "Fixture Viewer", "Policy": {"IsAdministrator": False}})
        elif url.path.startswith(("/Users/viewer/Items", "/Users/viewer/Views", "/UserItems/Resume", "/Items", "/Shows")):
            self.reply({"Items": [], "TotalRecordCount": 0})
        else:
            self.reply({}, 404)

    def recap(self, query):
        period = query.get("period", [])
        if len(query) != 1 or len(period) != 1 or period[0] not in RECAPS:
            self.reply({}, 422)
            return
        period = period[0]
        with self.lock:
            self.reads.append({"profile": "viewer", "period": period})
        if period == "week":
            self.week_release.wait(timeout=15)
        try:
            self.reply({"Period": period, **RECAPS[period]})
        finally:
            if period == "week":
                self.week_finished.set()


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_ACHIEVEMENT_RECAP_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
