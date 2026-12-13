#!/usr/bin/env python3
"""Exercise authenticated Moonfin Jellyfin achievements on a disposable server."""

import argparse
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
QUESTS = {
    "Daily": [{
        "Id": "daily-watch", "Title": "Watch two stories", "Description": "Finish four items today.",
        "Icon": "play_circle", "Reward": 25, "Target": 4, "Current": 2, "Completed": False,
    }],
    "Weekly": [{
        "Id": "weekly-series", "Title": "Try a weekly series", "Description": "Finish three episodes this week.",
        "Icon": "tv", "Reward": 100, "Target": 3, "Current": 3, "Completed": True,
    }],
}
STALE_QUESTS = {"Daily": [{**QUESTS["Daily"][0], "Title": "Stale daily quest"}], "Weekly": []}
FRESH_DAILY = [{
    "Id": "daily-fresh", "Title": "A fresh day", "Description": "Complete two new stories.",
    "Icon": "refresh", "Reward": 30, "Target": 2, "Current": 0, "Completed": False,
}]
REROLL_PATHS = {
    USER_PATH + "/quests/daily/reroll": "daily",
    USER_PATH + "/quests/weekly/reroll": "weekly",
}


class Fixture(BaseHTTPRequestHandler):
    lock = Lock()
    week_release = Event()
    week_finished = Event()
    quest_release = Event()
    quest_finished = Event()
    reroll_release = Event()
    daily_used = Event()
    weekly_used = Event()
    reads = []
    quest_reads = []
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
        route = urlsplit(self.path)
        path = route.path
        if path == "/Users/AuthenticateByName":
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
            if body == {"Username": "viewer", "Pw": ""}:
                self.reply({"User": {"Id": "viewer", "Name": "Fixture Viewer"}, "AccessToken": "fixture-viewer"})
            else:
                self.reply({}, 401)
        elif path == USER_PATH + "/login-ping" and self.authorized():
            self.reply({})
        elif path in REROLL_PATHS and self.server.quests_mode in ("reroll", "reroll404"):
            self.reroll(path, route.query)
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
                self.reply({"reads": self.reads, "writes": self.writes, "weekFinished": self.week_finished.is_set(),
                            "questReads": self.quest_reads, "questFinished": self.quest_finished.is_set()})
        elif url.path == "/fixture/release-week":
            self.week_release.set()
            self.reply({})
        elif url.path == "/fixture/release-quest":
            self.quest_release.set()
            self.reply({})
        elif url.path == "/fixture/release-reroll":
            self.reroll_release.set()
            self.reply({})
        elif url.path == "/System/Info/Public":
            self.reply({"ServerName": "Achievement Recap Fixture", "Version": "12.4.0"})
        elif not self.authorized():
            self.reply({}, 401)
        elif url.path == "/Plugins/AchievementBadges/public-config":
            self.reply({"LeaderboardEnabled": False, "ForcePrivacyMode": True,
                        "QuestsEnabled": self.server.quests_mode != "disabled"})
        elif url.path == USER_PATH + "/summary":
            self.reply({"Score": 12, "Unlocked": 1, "Total": 5})
        elif url.path == USER_PATH:
            self.reply([])
        elif url.path == USER_PATH + "/recap":
            self.recap(parse_qs(url.query))
        elif url.path == USER_PATH + "/quests":
            self.quests(url.query)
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

    def quests(self, query):
        if query:
            self.reply({}, 422)
            return
        with self.lock:
            self.quest_reads.append({"profile": "viewer", "method": self.command})
            held = self.server.quests_mode == "held" and len(self.quest_reads) == 1
        if held:
            self.quest_release.wait(timeout=20)
            self.reply(STALE_QUESTS)
            self.quest_finished.set()
        elif self.server.quests_mode in ("ready", "held"):
            self.reply(QUESTS)
        elif self.server.quests_mode in ("reroll", "reroll404"):
            self.reply({**QUESTS, "Daily": FRESH_DAILY if self.daily_used.is_set() else QUESTS["Daily"],
                        "DailyRerollsRemaining": int(not self.daily_used.is_set()),
                        "WeeklyRerollsRemaining": int(not self.weekly_used.is_set())})
        else:
            self.reply({}, 404)

    def reroll(self, path, query):
        with self.lock:
            self.writes.append(f"{self.command} {path}")
            count = self.writes.count(f"{self.command} {path}")
        if not self.authorized() or query or int(self.headers.get("Content-Length", "0")):
            self.reply({}, 403)
        elif self.server.quests_mode == "reroll404":
            self.reply({}, 404)
        elif REROLL_PATHS[path] == "weekly" or count > 1:
            if REROLL_PATHS[path] == "weekly":
                self.weekly_used.set()
            self.reply({"Message": "Already used."}, 429)
        elif self.reroll_release.wait(timeout=12):
            self.daily_used.set()
            self.reply({"Quests": FRESH_DAILY, "RerollsRemaining": 0})
        else:
            self.reply({}, 503)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--quests", choices=("ready", "held", "disabled", "reroll", "reroll404"))
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.quests_mode = args.quests
        suffix = f"QUESTS_{args.quests.upper()}" if args.quests else "RECAP"
        print(f"MOONFIN_ACHIEVEMENT_{suffix}_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
