#!/usr/bin/env python3
"""Serve a Jellyfin and Moonbase release calendar countdown fixture on loopback."""

from datetime import date, datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit
import argparse
import json

NOW = datetime.now(timezone.utc)
LOCAL_TODAY = NOW.astimezone().date()

def airing(days):
    return (NOW + timedelta(days=days)).replace(microsecond=0).isoformat()

EPISODES = [
    {"id": 31, "series": {"title": "Tomorrow Series", "tvdbId": 101}, "title": "The Next Release",
     "seasonNumber": 2, "episodeNumber": 3, "airDateUtc": airing(1)},
    {"id": 32, "series": {"title": "This Week Series", "tvdbId": 102}, "title": "Later This Week",
     "seasonNumber": 2, "episodeNumber": 3, "airDateUtc": airing(3)},
    {"id": 33, "series": {"title": "Ready Series", "tvdbId": 103}, "title": "Available Episode",
     "seasonNumber": 2, "episodeNumber": 3, "airDateUtc": airing(-1), "moonfinEpisodeId": "ready-file"},
]
FILMS = []
PROGRESS = []
AGENDA = False
TRACE = None



def agenda_episode(identifier, series, title, days, season=2):
    return {
        "id": identifier,
        "series": {"title": series, "tvdbId": 1000 + identifier},
        "title": title,
        "seasonNumber": season,
        "episodeNumber": 3,
        "airDate": (LOCAL_TODAY + timedelta(days=days)).isoformat(),
    }


def verify_agenda_requests(path, expect_month_grid=False):
    events = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]
    sources = ("/Moonfin/Seerr/Sonarr/Calendar", "/Moonfin/Seerr/Radarr/Calendar")
    calendar_requests = {source: [] for source in sources}
    for event in events:
        if event["path"] not in sources:
            continue
        query = event["query"]
        if event["method"] != "GET" or not event["viewer"] or set(query) != {"start", "end"}:
            raise ValueError("Agenda calendar reads must carry the authorized viewer and exact dates.")
        dates = (date.fromisoformat(query["start"][0]), date.fromisoformat(query["end"][0]))
        calendar_requests[event["path"]].append(dates)

    expected_reads = 2 if expect_month_grid else 1
    sonarr, radarr = (sorted(calendar_requests[source]) for source in sources)
    if len(sonarr) != expected_reads or sonarr != radarr:
        raise ValueError(f"Expected one authorized read per source per window, received {calendar_requests}.")
    start, end = sonarr[0]
    if (end - start).days != 86:
        raise ValueError("Upcoming and Recently Aired must share the advertised window.")
    if expect_month_grid:
        month_start, month_end = sonarr[1]
        if not (start < month_start < month_end < end and 30 <= (month_end - month_start).days <= 33):
            raise ValueError("The separate Month Grid must use just its own padded calendar month.")
        print(f"One authenticated GET per Calendar source for the separate month {month_start} through {month_end}.")
    if any(event["method"] != "GET" and event["path"] != "/Users/AuthenticateByName" for event in events):
        raise ValueError("Agenda browsing must leave provider state unchanged.")
    if any("PlaybackInfo" in event["path"] or event["path"].startswith("/Sessions/Playing") for event in events):
        raise ValueError("Agenda browsing must not start playback.")
    print(f"One authenticated GET per Calendar source with padded bounds {start} through {end}.")
    print("Mode changes and Details Back reused that range. No provider mutation or playback requests.")


class Fixture(BaseHTTPRequestHandler):
    def log_request(self, code="-", size="-"):
        url = urlsplit(self.path)
        self.record(url.path, parse_qs(url.query))
        super().log_request(code, size)

    def record(self, path, query=None):
        if TRACE is not None:
            event = {"method": self.command, "path": path, "query": query or {},
                     "viewer": 'Token="fixture-token"' in self.headers.get("Authorization", "")}
            with TRACE.open("a", encoding="utf-8") as output:
                output.write(json.dumps(event, sort_keys=True) + "\n")

    def send(self, value, status=200):
        payload = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/Users/AuthenticateByName":
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if body == {"Username": "viewer", "Pw": ""}:
                self.send({"User": {"Id": "viewer", "Name": "Fixture Viewer"}, "AccessToken": "fixture-token"})
            else:
                self.send({}, 401)
        else:
            self.send({}, 404)

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        if path == "/System/Info/Public":
            self.send({"ServerName": "Countdown Fixture"})
            return
        if 'Token="fixture-token"' not in self.headers.get("Authorization", ""):
            self.send({}, 401)
            return
        if path == "/Moonfin/Seerr/Status":
            self.send({"enabled": True, "authenticated": True, "seerrUserId": 42})
            return
        if path == "/Moonfin/Ping":
            days_back, days_ahead = (40, 43) if AGENDA else (7, 15)
            self.send({"installed": True, "calendarAvailable": True,
                       "calendarDaysBack": days_back, "calendarDaysAhead": days_ahead})
        elif path == "/Moonfin/Seerr/Sonarr/Calendar":
            self.send(EPISODES)
        elif path == "/Moonfin/Seerr/Radarr/Calendar":
            self.send(FILMS)
        elif path == "/Moonfin/Calendar/Reminders":
            self.send({"Reminders": []})
        elif path == "/Users/viewer/Items" and "Ids" in parse_qs(url.query):
            ids = parse_qs(url.query)["Ids"][0].split(",")
            self.send({"Items": [item for item in PROGRESS if item["Id"] in ids]})
        elif path == "/Users/viewer/Items/Latest":
            self.send([])
        elif path.startswith(("/Items", "/Shows", "/UserItems/Resume", "/Users/viewer/Items", "/Users/viewer/Views")):
            self.send({"Items": [], "TotalRecordCount": 0})
        else:
            self.send({"unknown": path}, 404)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--home-see-all", action="store_true", help="Populate both Upcoming shelves for Home card tests.")
    modes.add_argument("--agenda", action="store_true", help="Populate both Agenda periods across calendar months.")
    modes.add_argument("--verify-agenda-trace", type=Path, help="Verify a captured Agenda scenario request trace.")
    parser.add_argument("--trace", type=Path, help="Record sanitized fixture requests.")
    parser.add_argument("--expect-month-grid", action="store_true",
                        help="The trace should also include one read per source for the separate Month Grid.")
    options = parser.parse_args()
    if options.verify_agenda_trace:
        verify_agenda_requests(options.verify_agenda_trace, expect_month_grid=options.expect_month_grid)
        raise SystemExit(0)
    TRACE = options.trace
    variable = "MOONFIN_CALENDAR_COUNTDOWN_FIXTURE_URL"
    if options.home_see_all:
        FILMS = [{"id": 51, "tmdbId": 151, "title": "Midweek Movie", "digitalRelease": airing(2)}]
        variable = "MOONFIN_CALENDAR_HOME_CARDS_FIXTURE_URL"
    if options.agenda:
        AGENDA = True
        EPISODES = [
            agenda_episode(71, "Today Agenda Series", "Today Agenda Episode", 0),
            agenda_episode(73, "Recent Agenda Series", "Recent Agenda Episode", -1),
            agenda_episode(74, "Earlier Agenda Series", "Earlier Agenda Episode", -34),
            agenda_episode(75, "Out of Range Future Series", "Out of Range Future Episode", 50),
            agenda_episode(76, "Out of Range Past Series", "Out of Range Past Episode", -50),
            agenda_episode(77, "Agenda Specials Series", "Agenda Special Episode", 1, season=0),
        ]
        FILMS = [{"id": 72, "tmdbId": 72, "title": "Later Agenda Movie",
                  "digitalRelease": (LOCAL_TODAY + timedelta(days=34)).isoformat()}]
        variable = "MOONFIN_CALENDAR_AGENDA_FIXTURE_URL"
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"{variable}=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
