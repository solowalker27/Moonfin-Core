#!/usr/bin/env python3
"""Serve authorized Upcoming Episode metadata beside real native playback media."""

import argparse
import json
import re
import runpy
import tempfile
from datetime import date, timedelta
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Event, Lock
from urllib.parse import parse_qs, unquote, urlsplit


NEXT_UP = runpy.run_path(str(Path(__file__).with_name("run-next-up-fixture.py")))
SHARED = NEXT_UP["SHARED"]
FIRST = NEXT_UP["FIRST"]
SERIES = SHARED["SERIES"]
PARENT = f"/scope/Users/{SHARED['USER']}/Items/{SERIES}"
CALENDAR = "/scope/Moonfin/Seerr/Sonarr/Calendar"
TMDB = "/scope/Moonfin/Tmdb/NextEpisode"
REMINDERS = "/scope/Moonfin/Calendar/Reminders"
REMINDER_KEY = "episode:574:1:2"
REMINDER_MODES = {"reminders", "reminders-tmdb", "reminders-held", "reminders-disabled"}


class UpcomingAirDateFixture(NEXT_UP["NextUpFixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if self.server.mode == "held-selection" and route.path == f"/scope/Shows/{SERIES}/Episodes" and "SeasonId" not in query:
            if not self.authorized("scope"):
                return
            if query.get("UserId") != [SHARED["USER"]]:
                return self.send_error(422)
            return self.page([self.server.rows[FIRST]])
        if route.path == "/scope/Moonfin/Ping":
            if not self.authorized("scope"):
                return
            return self.reply({"Installed": True, "SettingsSyncEnabled": True, "SeerrEnabled": self.server.mode != "tmdb-no-sonarr",
                               "CalendarAvailable": self.server.mode in REMINDER_MODES,
                               "CalendarReminders": self.server.mode in REMINDER_MODES - {"reminders-disabled"},
                               "TmdbAvailable": True})
        if route.path == REMINDERS and self.server.mode in REMINDER_MODES - {"reminders-disabled"}:
            if not self.authorize_reminder():
                return
            self.record("reminder-read", REMINDER_KEY)
            if not self.server.reminders_release.wait(timeout=45):
                return self.send_error(409)
            with self.server.event_lock:
                keys = sorted(self.server.reminders)
            return self.reply({"Reminders": [{"Key": key} for key in keys]})
        if route.path == PARENT and query.get("Fields") == ["ProviderIds"]:
            if not self.authorized("scope"):
                return
            if not self.headers.get("Authorization", "").startswith(self.server.authorization_scheme + " "):
                return self.send_error(403)
            self.record("upcoming-parent", SERIES)
            if self.server.mode == "denied-parent":
                return self.send_error(403)
            return self.reply({"Id": SERIES, "Name": "Tide Lines", "Type": "Series",
                               "ProviderIds": {"Tvdb": "574", "Tmdb": "734", "Imdb": "tt0000734"}})
        if route.path == TMDB:
            if not self.authorized("scope"):
                return
            if not self.headers.get("Authorization", "").startswith("MediaBrowser "):
                return self.send_error(403)
            self.record("upcoming-tmdb", query.get("tmdbId", [""])[0])
            if query != {"tmdbId": ["734"]} or self.server.mode not in ("tmdb", "tmdb-no-sonarr", "reminders-tmdb"):
                return self.send_error(422)
            airing = date.today() + timedelta(days=3)
            return self.reply({"success": True, "airDate": airing.isoformat(), "seasonNumber": 1,
                               "episodeNumber": 2, "name": "The Harbor Returns"})
        if route.path == CALENDAR:
            if not self.authorized("scope"):
                return
            if not self.headers.get("Authorization", "").startswith("MediaBrowser "):
                return self.send_error(403)
            if set(query) != {"start", "end"} or any(len(values) != 1 for values in query.values()):
                return self.send_error(422)
            start, end = (date.fromisoformat(query[field][0]) for field in ("start", "end"))
            if end - start != timedelta(days=90) or abs((date.today() - start).days) > 1:
                return self.send_error(422)
            self.record("upcoming-calendar", "sonarr")
            if self.server.mode in ("tmdb", "reminders-tmdb"):
                return self.reply([])
            if self.server.mode == "tmdb-no-sonarr":
                return self.send_error(422)
            if not self.server.calendar_release.wait(timeout=40):
                return self.send_error(409)
            next_episode = 3 if self.server.mode in ("held-selection", "tmdb-no-adjacency") else 2
            return self.reply([
                self.row(1, 574, -1, 1, next_episode, "Yesterday’s Tide"),
                self.row(2, 110, 1, 1, next_episode, "Wrong Series’ Tide"),
                self.row(3, 574, 3, 1, next_episode, "A Wednesday at Sea"),
                self.row(4, 574, 7, 1, next_episode + 1, "Much Later Tide"),
                self.row(5, 574, 2, 1, next_episode, "Unusable Date", airDateUtc="not-a-date"),
            ])
        if re.search(r"/Moonfin/(Seerr/(?:Radarr|Sonarr)|Calendar/Reminders)", route.path):
            self.record("unexpected-upcoming-read", route.path)
            return self.send_error(422)
        return super().do_GET()

    @staticmethod
    def row(identifier, tvdb, days, season, episode, title, **metadata):
        airing = date.today() + timedelta(days=days)
        return {"id": identifier, "title": title, "series": {"tvdbId": tvdb, "title": "Tide Lines"},
                "seasonNumber": season, "episodeNumber": episode, "airDate": airing.isoformat(),
                "airDateUtc": f"{airing.isoformat()}T12:00:00Z", **metadata}

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/player-upcoming-fixture/release":
            if self.headers.get("X-Moonfin-Fixture") != "release-upcoming-air-date":
                return self.send_error(403)
            self.server.calendar_release.set()
            return self.reply({})
        if path == "/player-upcoming-fixture/release-reminders":
            if self.headers.get("X-Moonfin-Fixture") != "release-upcoming-reminders":
                return self.send_error(403)
            self.server.reminders_release.set()
            return self.reply({})
        if path == REMINDERS and self.server.mode in REMINDER_MODES - {"reminders-disabled"}:
            if not self.authorize_reminder():
                return
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            expected = {"kind": "episode", "title": "Tide Lines",
                        "subtitle": "The Harbor Returns" if self.server.mode == "reminders-tmdb" else "A Wednesday at Sea",
                        "seasonNumber": 1, "episodeNumber": 2, "tvdbId": 574, "tmdbId": 734, "imdbId": "tt0000734"}
            if body != expected:
                self.record("unexpected-upcoming-write", "wrong-reminder-body")
                return self.send_error(422)
            with self.server.event_lock:
                self.server.reminders.add(REMINDER_KEY)
            self.record("reminder-created", REMINDER_KEY)
            return self.reply({})
        if "/Moonfin/Calendar/Reminders" in path or "/Moonfin/Seerr/" in path or "/Moonfin/Tmdb/" in path:
            self.record("unexpected-upcoming-write", path)
            return self.send_error(422)
        return super().do_POST()

    def do_DELETE(self):
        path = unquote(urlsplit(self.path).path)
        if path == f"{REMINDERS}/{REMINDER_KEY}" and self.server.mode in REMINDER_MODES - {"reminders-disabled"}:
            if not self.authorize_reminder():
                return
            with self.server.event_lock:
                self.server.reminders.discard(REMINDER_KEY)
            self.record("reminder-removed", REMINDER_KEY)
            return self.reply({})
        self.record("unexpected-upcoming-write", path)
        return self.send_error(422)

    def authorize_reminder(self):
        if not self.authorized("scope"):
            return False
        if not self.headers.get("Authorization", "").startswith("MediaBrowser "):
            self.send_error(403)
            return False
        return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--mode", choices=("exhausted", "held", "held-selection", "eligible", "denied-parent",
                                         "tmdb", "tmdb-no-sonarr", "tmdb-no-adjacency", *sorted(REMINDER_MODES)),
                        default="exhausted")
    parser.add_argument("--emby", action="store_true")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="moonfin-upcoming-air-date-") as scratch:
        video = SHARED["generate_movie"](Path(scratch) / "episode.mp4")
        with ThreadingHTTPServer(("127.0.0.1", args.port), UpcomingAirDateFixture) as server:
            server.video = video
            server.mode = args.mode
            server.authorization_scheme = "Emby" if args.emby else "MediaBrowser"
            server.track_carry = False
            server.different_audio_default = False
            server.event_lock = Lock()
            server.events = []
            server.edl = None if args.emby else NEXT_UP["EDL"]
            end_ticks = SHARED["RUNTIME"] if args.emby else 1_170_000_000
            server.preview_windows = True
            current = {**NEXT_UP["ROWS"][FIRST], "ProviderIds": {"Tvdb": "110", "Tmdb": "951"},
                       "UserData": {"PlaybackPositionTicks": 300_000_000, "Played": False},
                       "Chapters": [{"Name": name, "StartPositionTicks": end_ticks - offset}
                                    for name, offset in [("Before Upcoming", 12_000_000), ("Inside Extended", 8_000_000),
                                                         ("Inside Minimal", 3_000_000)]]}
            server.rows = {FIRST: current}
            if args.mode == "eligible":
                server.rows[NEXT_UP["SECOND"]] = NEXT_UP["ROWS"][NEXT_UP["SECOND"]]
            if args.mode == "held-selection":
                earlier = NEXT_UP["SECOND"]
                current["IndexNumber"] = 2
                server.rows[earlier] = SHARED["episode"](earlier, "The Earlier Tide", 1, 1, 80_000_000)
            server.stop_release = Event()
            server.stop_release.set()
            server.calendar_release = Event()
            if args.mode not in ("held", "held-selection"):
                server.calendar_release.set()
            server.reminders = set()
            server.reminders_release = Event()
            if args.mode != "reminders-held":
                server.reminders_release.set()
            print(f"MOONFIN_PLAYER_UPCOMING_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
