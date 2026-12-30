#!/usr/bin/env python3
"""Serve Calendar independently of Seerr for a signed test profile."""

from base64 import b64decode
from datetime import date, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Lock
import json
import sys
from urllib.parse import parse_qs, urlsplit

MONTH = date.today()
PREMIERE = MONTH.replace(day=15).isoformat()
CINEMA = MONTH.replace(day=12).isoformat()
DIGITAL = MONTH.replace(day=20).isoformat()
APPEARANCE = "--appearance" in sys.argv
LIBRARY_FILTER = "--library-filter" in sys.argv
IPAD_MONTH_LAYOUT = "--ipad-month-layout" in sys.argv
IPAD_AGENDA_LAYOUT = "--ipad-agenda-layout" in sys.argv
IPAD_CALENDAR_LAYOUT = IPAD_MONTH_LAYOUT or IPAD_AGENDA_LAYOUT
CALENDAR_LIBRARIES = [
    {"Id": identifier, "Name": name, "Type": "CollectionFolder", "CollectionType": collection, "IsFolder": True}
    for identifier, name, collection in (
        ("films", "Films", "movies"), ("shows", "Shows", "tvshows"), ("mixed", "Mixed Releases", "mixed"),
        ("music", "Music Catalog", "music"), ("archive", "Hidden Film Archive", "movies"),
    )
]
IMAGE = b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWM4fUt/HwAFYgJSU9I0lwAAAABJRU5ErkJggg==")


class Fixture(BaseHTTPRequestHandler):
    def respond(self, payload, status=200):
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        path = urlsplit(self.path).path
        if path != "/Users/AuthenticateByName":
            if IPAD_CALENDAR_LAYOUT and (path.startswith(("/Sessions/Playing", "/Moonfin/Calendar/Reminders"))
                                         or path.endswith("/PlaybackInfo")):
                with self.server.lock:
                    self.server.receipt["mutations"].append(path)
            self.respond({}, 404)
            return
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        if body != {"Username": "viewer", "Pw": ""}:
            self.respond({}, 401)
            return
        self.respond({"User": {"Id": "viewer", "Name": "Calendar Profile"},
                      "AccessToken": "fixture-calendar-token"})

    def appearance_episodes(self):
        artwork = f"http://127.0.0.1:{self.server.server_address[1]}/fixture-art"
        return [
            {
                "id": identifier, "title": "Fixture Episode", "seasonNumber": 1, "episodeNumber": identifier - 900,
                "airDate": (date.today() + timedelta(days=offset)).isoformat(), "moonfinEpisodeId": playable,
                "series": {"title": title, "tvdbId": identifier,
                           "images": [{"coverType": cover, "remoteUrl": f"{artwork}/{identifier}-{cover}.png"}
                                      for cover in ("poster", "fanart")]},
                "images": [{"coverType": "screenshot", "remoteUrl": f"{artwork}/{identifier}-still.png"}],
            }
            for identifier, title, offset, playable in (
                (901, "Painted Premiere", 0, None),
                (902, "Weekly Canvas", 2, None),
                (903, "Ready Exhibit", -1, "playable-903"),
            )
        ]

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        if APPEARANCE and path.startswith("/fixture-art/"):
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(IMAGE)))
            self.end_headers()
            self.wfile.write(IMAGE)
            return
        if (IPAD_MONTH_LAYOUT and path == "/fixture/month-layout"
                or IPAD_AGENDA_LAYOUT and path == "/fixture/agenda-layout"):
            with self.server.lock:
                self.respond(self.server.receipt)
            return
        if path == "/System/Info/Public":
            self.respond({"ServerName": "Calendar Preferences Fixture"})
            return
        if 'Token="fixture-calendar-token"' not in self.headers.get("Authorization", ""):
            if IPAD_CALENDAR_LAYOUT and path.endswith("/Calendar"):
                with self.server.lock:
                    self.server.receipt["unauthorizedCalendarReads"] += 1
            self.respond({}, 401)
            return
        if path == "/Moonfin/Ping":
            self.respond({"installed": True, "settingsSyncEnabled": True, "calendarAvailable": True,
                          "seerrEnabled": False, "calendarReminders": False})
        elif path == "/Moonfin/Seerr/Status":
            self.respond({"enabled": False, "authenticated": False})
        elif path == "/Moonfin/Seerr/Sonarr/Calendar":
            if IPAD_CALENDAR_LAYOUT:
                query = parse_qs(url.query)
                self.record_calendar("sonarr", query)
                if IPAD_AGENDA_LAYOUT and self.is_agenda_range(query):
                    self.respond(self.agenda_episodes())
                    return
                self.respond([
                    {"id": 303, "title": "Tablet Day One", "overview": "Exact overview for the selected tablet day.",
                     "seasonNumber": 2, "episodeNumber": 1, "airDate": PREMIERE,
                     "series": {"title": "Tablet Calendar Series", "tvdbId": 730}, "moonfinLibraryIds": ["shows"]},
                    {"id": 304, "title": "Tablet Day Two", "overview": "A different authorized release.",
                     "seasonNumber": 2, "episodeNumber": 2, "airDate": DIGITAL,
                     "series": {"title": "Tablet Next Series", "tvdbId": 731}, "moonfinLibraryIds": ["shows"]},
                ])
                return
            if APPEARANCE:
                self.respond(self.appearance_episodes())
                return
            episode = {"id": 303, "title": "Season Opener", "seasonNumber": 2, "episodeNumber": 1,
                       "airDate": PREMIERE, "series": {"title": "Profile Series", "tvdbId": 700}}
            if LIBRARY_FILTER:
                episode.update(airDate=MONTH.isoformat(), moonfinLibraryIds=["shows"])
            self.respond([episode])
        elif path == "/Moonfin/Seerr/Radarr/Calendar":
            if IPAD_CALENDAR_LAYOUT:
                query = parse_qs(url.query)
                self.record_calendar("radarr", query)
                if IPAD_AGENDA_LAYOUT and self.is_agenda_range(query):
                    self.respond([{"id": 451, "title": "Today Tablet Film", "inCinemas": MONTH.isoformat(),
                                   "moonfinLibraryIds": ["films"]}])
                    return
                self.respond([
                    {"id": 401, "title": "Excluded Tablet Cinema", "inCinemas": PREMIERE, "moonfinLibraryIds": ["films"]},
                    {"id": 402, "title": "Excluded Tablet Digital", "digitalRelease": DIGITAL, "moonfinLibraryIds": ["films"]},
                ])
                return
            if APPEARANCE:
                self.respond({"message": "Radarr is unavailable"}, 503)
                return
            if LIBRARY_FILTER:
                self.respond([
                    {"id": 401, "title": "Cinema Fixture", "inCinemas": MONTH.isoformat(), "moonfinLibraryIds": ["films"]},
                    {"id": 402, "title": "Archive Fixture", "digitalRelease": MONTH.isoformat(), "moonfinLibraryIds": ["archive"]},
                    {"id": 403, "title": "Unassigned Fixture", "digitalRelease": MONTH.isoformat()},
                ])
            else:
                self.respond([{"id": 401, "title": "Cinema Fixture", "inCinemas": CINEMA},
                              {"id": 402, "title": "Digital Fixture", "digitalRelease": DIGITAL}])
        elif (LIBRARY_FILTER or IPAD_CALENDAR_LAYOUT) and path == "/Users/viewer/Views":
            include_hidden = parse_qs(url.query).get("IncludeHidden") == ["true"]
            libraries = CALENDAR_LIBRARIES if include_hidden else CALENDAR_LIBRARIES[:-1]
            self.respond({"Items": libraries, "TotalRecordCount": len(libraries)})
        elif path == "/Users/viewer/Items/Latest":
            self.respond([])
        elif path.startswith(("/Items", "/Shows", "/UserItems/Resume", "/Users/viewer/Items", "/Users/viewer/Views")):
            self.respond({"Items": [], "TotalRecordCount": 0})
        else:
            self.respond({}, 404)

    def is_agenda_range(self, query):
        start = date.fromisoformat(query["start"][0])
        end = date.fromisoformat(query["end"][0])
        return (end - start).days > 45

    def agenda_episodes(self):
        return [
            {"id": identifier, "title": title, "overview": overview, "seasonNumber": 2,
             "episodeNumber": identifier - 500, "airDate": (MONTH + timedelta(days=offset)).isoformat(),
             "series": {"title": series, "tvdbId": 810 + identifier // 10}, "moonfinLibraryIds": ["shows"]}
            for identifier, offset, title, series, overview in (
                (501, 1, "Next Tablet Episode", "Tablet Upcoming Series", "The first upcoming tablet episode."),
                (502, 40, "Later Tablet Episode", "Tablet Upcoming Series", "A release beyond this month."),
                (511, -1, "Newest Tablet Episode", "Tablet Recent Series", "The newest aired tablet episode."),
                (512, -5, "Earlier Tablet Episode", "Tablet Recent Series", "The exact earlier tablet episode."),
            )
        ]

    def record_calendar(self, source, query):
        with self.server.lock:
            self.server.receipt["calendarReads"].append({
                "source": source, "start": query.get("start", [""])[0], "end": query.get("end", [""])[0],
            })


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        if IPAD_CALENDAR_LAYOUT:
            server.lock = Lock()
            server.receipt = {"calendarReads": [], "unauthorizedCalendarReads": 0, "mutations": []}
            key = ("MOONFIN_CALENDAR_IPAD_AGENDA_URL" if IPAD_AGENDA_LAYOUT
                   else "MOONFIN_CALENDAR_IPAD_LAYOUT_URL")
        elif APPEARANCE:
            key = "MOONFIN_CALENDAR_APPEARANCE_URL"
        elif LIBRARY_FILTER:
            key = "MOONFIN_CALENDAR_LIBRARY_FILTER_URL"
        else:
            key = "MOONFIN_CALENDAR_PREFERENCES_URL"
        print(f"{key}=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
