#!/usr/bin/env python3
"""Serve Calendar independently of Seerr for a signed test profile."""

from base64 import b64decode
from datetime import date, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import sys
from urllib.parse import urlsplit

MONTH = date.today()
PREMIERE = MONTH.replace(day=15).isoformat()
CINEMA = MONTH.replace(day=12).isoformat()
DIGITAL = MONTH.replace(day=20).isoformat()
APPEARANCE = "--appearance" in sys.argv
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
        if urlsplit(self.path).path != "/Users/AuthenticateByName":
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
        path = urlsplit(self.path).path
        if APPEARANCE and path.startswith("/fixture-art/"):
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(IMAGE)))
            self.end_headers()
            self.wfile.write(IMAGE)
            return
        if path == "/System/Info/Public":
            self.respond({"ServerName": "Calendar Preferences Fixture"})
            return
        if 'Token="fixture-calendar-token"' not in self.headers.get("Authorization", ""):
            self.respond({}, 401)
            return
        if path == "/Moonfin/Ping":
            self.respond({"installed": True, "settingsSyncEnabled": True, "calendarAvailable": True,
                          "seerrEnabled": False, "calendarReminders": False})
        elif path == "/Moonfin/Seerr/Status":
            self.respond({"enabled": False, "authenticated": False})
        elif path == "/Moonfin/Seerr/Sonarr/Calendar":
            if APPEARANCE:
                self.respond(self.appearance_episodes())
                return
            self.respond([{"id": 303, "title": "Season Opener", "seasonNumber": 2, "episodeNumber": 1,
                           "airDate": PREMIERE, "series": {"title": "Profile Series", "tvdbId": 700}}])
        elif path == "/Moonfin/Seerr/Radarr/Calendar":
            if APPEARANCE:
                self.respond({"message": "Radarr is unavailable"}, 503)
                return
            self.respond([{"id": 401, "title": "Cinema Fixture", "inCinemas": CINEMA},
                          {"id": 402, "title": "Digital Fixture", "digitalRelease": DIGITAL}])
        elif path == "/Users/viewer/Items/Latest":
            self.respond([])
        elif path.startswith(("/Items", "/Shows", "/UserItems/Resume", "/Users/viewer/Items", "/Users/viewer/Views")):
            self.respond({"Items": [], "TotalRecordCount": 0})
        else:
            self.respond({}, 404)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        key = "MOONFIN_CALENDAR_APPEARANCE_URL" if APPEARANCE else "MOONFIN_CALENDAR_PREFERENCES_URL"
        print(f"{key}=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
