#!/usr/bin/env python3
"""Serve Calendar independently of Seerr for a signed test profile."""

from datetime import date
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from urllib.parse import urlsplit

MONTH = date.today()
PREMIERE = MONTH.replace(day=15).isoformat()
CINEMA = MONTH.replace(day=12).isoformat()
DIGITAL = MONTH.replace(day=20).isoformat()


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

    def do_GET(self):
        path = urlsplit(self.path).path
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
            self.respond([{"id": 303, "title": "Season Opener", "seasonNumber": 2, "episodeNumber": 1,
                           "airDate": PREMIERE, "series": {"title": "Profile Series", "tvdbId": 700}}])
        elif path == "/Moonfin/Seerr/Radarr/Calendar":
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
        print(f"MOONFIN_CALENDAR_PREFERENCES_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
