#!/usr/bin/env python3
"""Serve a Jellyfin and Moonbase release calendar countdown fixture on loopback."""

from datetime import date, datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Lock
from urllib.parse import parse_qs, unquote, urlsplit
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
REMINDERS = False
AGENDA_SERIES = False
SERIES_READS = []
SERIES_VIEWER_PATH = "/Users/viewer/Items/"
SERIES_PARENTS = {"agenda-series": 200, "agenda-denied": 403, "agenda-wrong-kind": 200}
SERIES_LOCK = Lock()
TRACE = None
REMINDER_PATH = "/Moonfin/Calendar/Reminders"
REMINDER_KEYS = {"viewer": {"movie:72"}, "peer": {"episode:1071:2:3"}}
REMINDER_LOCK = Lock()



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


def verify_agenda_reminders(path):
    events = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]
    actions = [event for event in events if "reminder" in event]
    mutations = [(event["method"], event["reminder"]) for event in actions if event["method"] != "GET"]
    expected = [("POST", {"owner": "viewer", "key": "episode:1071:2:3", "status": 503}),
                ("DELETE", {"owner": "viewer", "key": "movie:72", "status": 204}),
                ("POST", {"owner": "viewer", "key": "episode:1073:2:3", "status": 403})]
    if mutations != expected:
        raise ValueError(f"Unexpected reminder mutation receipts: {mutations}")
    viewer_actions = [event for event in actions if event["reminder"]["owner"] == "viewer"]
    expected_keys = [["movie:72"], ["episode:1071:2:3", "movie:72"], ["episode:1071:2:3"], ["episode:1071:2:3"]]
    writes = [index for index, event in enumerate(viewer_actions) if event["method"] != "GET"]
    for index, before, after in zip(writes, expected_keys, expected_keys[1:]):
        earlier, later = viewer_actions[index - 1:index], viewer_actions[index + 1:index + 2]
        if not earlier or earlier[0]["method"] != "GET" or not later or later[0]["method"] != "GET":
            raise ValueError("Each write requires a separate viewer read before and after it.")
        if earlier[0]["reminder"]["keys"] != before or later[0]["reminder"]["keys"] != after:
            raise ValueError(f"Incorrect write verification: {earlier[0]['reminder']} → {later[0]['reminder']}")
    final_keys = {"viewer": ["episode:1071:2:3"], "peer": ["episode:1071:2:3"]}
    for viewer, keys in final_keys.items():
        reads = [event["reminder"]["keys"] for event in actions
                 if event["method"] == "GET" and event["reminder"]["owner"] == viewer]
        if not reads or reads[-1] != keys:
            raise ValueError(f"Incorrect final readback for fixture {viewer}: {reads}")
    if any("PlaybackInfo" in event["path"] or event["path"].startswith("/Sessions/Playing") for event in events):
        raise ValueError("Agenda reminder controls must not start playback.")
    if any(event["method"] != "GET" and not (
        "reminder" in event or event["path"] == "/Users/AuthenticateByName"
    ) for event in events):
        raise ValueError("Agenda reminder controls must leave unrelated provider state untouched.")
    print("One accepted Episode create despite an interrupted response, one accepted Film removal, and one refused recent Episode create.")
    print("Every write used the active viewer. Final viewer and peer reminders were read back, with no playback requests.")


def verify_agenda_series(path):
    events = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]
    lookups = [event for event in events if event["path"].startswith(SERIES_VIEWER_PATH)
               and event["path"].removeprefix(SERIES_VIEWER_PATH) in SERIES_PARENTS]
    parents = [event["path"].removeprefix(SERIES_VIEWER_PATH) for event in lookups]
    if not all(event["viewer"] and event["method"] == "GET" for event in lookups):
        raise ValueError("Every Calendar parent lookup must be an exact viewer-authorized read.")
    if len(parents) < 3 or parents[:-2] != ["agenda-series"] * (len(parents) - 2) or parents[-2:] != [
        "agenda-denied", "agenda-wrong-kind"
    ]:
        raise ValueError(f"Unexpected Calendar parent lookups: {parents}")
    if any("PlaybackInfo" in event["path"] or event["path"].startswith("/Sessions/Playing") for event in events):
        raise ValueError("Go to Series must not start playback.")
    if any(event["method"] != "GET" and event["path"] != "/Users/AuthenticateByName" for event in events):
        raise ValueError("Go to Series must not mutate provider state.")
    print(f"Viewer-authorized parent paths: {parents}.")
    print("No playback requests or provider mutations.")


class Fixture(BaseHTTPRequestHandler):
    reminder = None

    def reminder_owner(self):
        auth = self.headers.get("Authorization", "")
        return next((name for name, token in (("viewer", "fixture-token"), ("peer", "fixture-peer-token"))
                     if f'Token="{token}"' in auth), None)

    def reminder_response(self, path):
        owner = self.reminder_owner()
        if owner is None:
            self.send({}, 401)
            return
        with REMINDER_LOCK:
            keys = REMINDER_KEYS[owner]
            if self.command == "GET" and path == REMINDER_PATH:
                self.reminder = {"owner": owner, "keys": sorted(keys)}
                self.send({"Reminders": [{"Key": key} for key in sorted(keys)]})
                return
            key, status = None, 403
            if self.command == "POST" and path == REMINDER_PATH:
                payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                if payload.get("kind") == "episode":
                    key = "episode:{tvdbId}:{seasonNumber}:{episodeNumber}".format(**payload)
                if owner == "viewer" and payload == {"kind": "episode", "title": "Agenda Reminder Episode",
                    "subtitle": "Exact Reminder Episode", "seasonNumber": 2, "episodeNumber": 3, "tvdbId": 1071}:
                    keys.add(key)
                    status = 503  # The accepted write lost a usable acknowledgement.
            elif self.command == "DELETE" and path.startswith(REMINDER_PATH + "/"):
                key = unquote(path.removeprefix(REMINDER_PATH + "/"))
                if owner == "viewer" and key == "movie:72" and key in keys:
                    keys.remove(key)
                    status = 204
            self.reminder = {"owner": owner, "key": key, "status": status}
            self.send({}, status)

    def do_DELETE(self):
        path = urlsplit(self.path).path
        if REMINDERS and path.startswith(REMINDER_PATH + "/"):
            self.reminder_response(path)
        else:
            self.send({}, 404)

    def log_request(self, code="-", size="-"):
        url = urlsplit(self.path)
        self.record(url.path, parse_qs(url.query))
        if AGENDA_SERIES and url.path.startswith(SERIES_VIEWER_PATH):
            parent = url.path.removeprefix(SERIES_VIEWER_PATH)
            if parent in SERIES_PARENTS:
                with SERIES_LOCK:
                    SERIES_READS.append({"item": parent, "status": int(code), "authorized": self.reminder_owner() == "viewer"})
        super().log_request(code, size)

    def record(self, path, query=None):
        if TRACE is not None:
            event = {"method": self.command, "path": path, "query": query or {},
                     "viewer": 'Token="fixture-token"' in self.headers.get("Authorization", "")}
            if self.reminder is not None:
                event["reminder"] = self.reminder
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
        if REMINDERS and path == REMINDER_PATH:
            self.reminder_response(path)
            return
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
        if REMINDERS and path == REMINDER_PATH:
            self.reminder_response(path)
            return
        if AGENDA_SERIES and path == "/fixture/agenda-series":
            if self.headers.get("X-Moonfin-Fixture-Key") != "calendar-agenda-series-proof":
                self.send({}, 401)
                return
            with SERIES_LOCK:
                receipt = list(SERIES_READS)
            self.send(receipt)
            return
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
                       "calendarDaysBack": days_back, "calendarDaysAhead": days_ahead,
                       "calendarReminders": REMINDERS})
        elif path == "/Moonfin/Seerr/Sonarr/Calendar":
            self.send(EPISODES)
        elif path == "/Moonfin/Seerr/Radarr/Calendar":
            self.send(FILMS)
        elif path == "/Moonfin/Calendar/Reminders":
            self.send({"Reminders": []})
        elif path == "/Users/viewer/Items" and "Ids" in parse_qs(url.query):
            ids = parse_qs(url.query)["Ids"][0].split(",")
            self.send({"Items": [item for item in PROGRESS if item["Id"] in ids]})
        elif AGENDA_SERIES and path.startswith(SERIES_VIEWER_PATH) and path.removeprefix(SERIES_VIEWER_PATH) in SERIES_PARENTS:
            parent = path.removeprefix(SERIES_VIEWER_PATH)
            if parent == "agenda-denied":
                self.send({}, 403)
            elif parent == "agenda-wrong-kind":
                self.send({"Id": parent, "Type": "Movie", "Name": "Wrong response type decoy"})
            else:
                self.send({"Id": parent, "Type": "Series", "Name": "Authorized Agenda Parent",
                           "Overview": "Exact authorized Agenda Series synopsis", "ChildCount": 1})
        elif AGENDA_SERIES and path == SERIES_VIEWER_PATH + "agenda-ready-episode":
            self.send({"Id": "agenda-ready-episode", "Type": "Episode", "Name": "Jellyfin Ready Episode",
                       "SeriesId": "agenda-series", "ParentIndexNumber": 2, "IndexNumber": 3})
        elif AGENDA_SERIES and path == "/Shows/agenda-series/Seasons":
            self.send({"Items": [{"Id": "agenda-season", "Type": "Season", "Name": "Season 2",
                                  "SeriesId": "agenda-series", "IndexNumber": 2}], "TotalRecordCount": 1})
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
    modes.add_argument("--agenda-series", action="store_true", help="Serve authorized and refused Calendar Series parents.")
    modes.add_argument("--verify-agenda-series", type=Path, help="Verify the signed Agenda Series request trace.")
    modes.add_argument("--agenda-reminders", action="store_true", help="Serve owned inline Calendar reminder state.")
    modes.add_argument("--verify-agenda-reminders", type=Path, help="Verify the signed Agenda reminder request trace.")
    modes.add_argument("--verify-agenda-trace", type=Path, help="Verify a captured Agenda scenario request trace.")
    parser.add_argument("--trace", type=Path, help="Record sanitized fixture requests.")
    parser.add_argument("--expect-month-grid", action="store_true",
                        help="The trace should also include one read per source for the separate Month Grid.")
    options = parser.parse_args()
    if options.verify_agenda_trace:
        verify_agenda_requests(options.verify_agenda_trace, expect_month_grid=options.expect_month_grid)
        raise SystemExit(0)
    if options.verify_agenda_reminders:
        verify_agenda_reminders(options.verify_agenda_reminders)
        raise SystemExit(0)
    if options.verify_agenda_series:
        verify_agenda_series(options.verify_agenda_series)
        raise SystemExit(0)
    TRACE = options.trace
    variable = "MOONFIN_CALENDAR_COUNTDOWN_FIXTURE_URL"
    if options.home_see_all:
        FILMS = [{"id": 51, "tmdbId": 151, "title": "Midweek Movie", "digitalRelease": airing(2)}]
        variable = "MOONFIN_CALENDAR_HOME_CARDS_FIXTURE_URL"
    if options.agenda or options.agenda_reminders or options.agenda_series:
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
    if options.agenda_reminders:
        REMINDERS = True
        ready = agenda_episode(78, "Agenda Ready Episode", "Playable episode", 0)
        ready["moonfinEpisodeId"] = "agenda-playable"
        unkeyed = agenda_episode(79, "Agenda Unknown Episode", "No stable episode identity", 0)
        del unkeyed["series"]["tvdbId"]
        EPISODES = [agenda_episode(71, "Agenda Reminder Episode", "Exact Reminder Episode", 0),
                    agenda_episode(73, "Agenda Refused Episode", "Refused recent reminder", -1), ready, unkeyed]
        FILMS = [{"id": 72, "tmdbId": 72, "title": "Agenda Reminder Movie", "digitalRelease": LOCAL_TODAY.isoformat()}]
        variable = "MOONFIN_CALENDAR_AGENDA_REMINDERS_URL"
    if options.agenda_series:
        AGENDA_SERIES = True
        authorized = agenda_episode(81, "A Agenda Episode Release", "Exact release episode summary", 0)
        authorized.update(moonfinItemId="agenda-series", moonfinEpisodeId="agenda-ready-episode")
        denied = agenda_episode(82, "B Denied Agenda Release", "Restricted parent", 0)
        denied["moonfinItemId"] = "agenda-denied"
        mistyped = agenda_episode(83, "C Wrong Kind Agenda Release", "Wrong-kind parent", 0)
        mistyped["moonfinItemId"] = "agenda-wrong-kind"
        EPISODES = [authorized, denied, mistyped]
        FILMS = []
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"{variable}=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
