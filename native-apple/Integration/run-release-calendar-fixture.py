#!/usr/bin/env python3
"""Serve a Jellyfin and Moonbase release calendar fixture on loopback."""

from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit
import json

NOW = datetime.now(timezone.utc)
AIRING = NOW.replace(day=10, hour=20, minute=0, second=0, microsecond=0).isoformat()
RELEASE = NOW.replace(day=11, hour=0, minute=0, second=0, microsecond=0).isoformat()
EPISODES = [
    {"id": 11, "series": {"title": "Fixture Series", "tvdbId": 100}, "title": "The Hidden Twist",
     "overview": "A fixture plot spoiler.", "seasonNumber": 1, "episodeNumber": 2,
     "airDateUtc": AIRING, "moonfinItemId": "series-a"},
    {"id": 12, "series": {"title": "Unfollowed Series", "tvdbId": 101}, "title": "Unrelated Episode",
     "seasonNumber": 1, "episodeNumber": 2, "airDateUtc": AIRING, "moonfinItemId": "series-b"},
]
FILMS = [{"id": 42, "tmdbId": 42, "title": "Fixture Film", "digitalRelease": RELEASE}]
PROGRESS = [
    {"Id": "series-a", "RecursiveItemCount": 8, "UserData": {"UnplayedItemCount": 3}},
    {"Id": "series-b", "RecursiveItemCount": 8, "UserData": {"UnplayedItemCount": 8}},
]



class Fixture(BaseHTTPRequestHandler):
    def send(self, value, status=200):
        payload = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_POST(self):
        if urlsplit(self.path).path == "/Users/AuthenticateByName":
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
            self.send({"ServerName": "Calendar Fixture"})
            return
        if 'Token="fixture-token"' not in self.headers.get("Authorization", ""):
            self.send({}, 401)
            return
        if path == "/Moonfin/Seerr/Status":
            self.send({"enabled": False})
            return
        if path == "/Moonfin/Ping":
            self.send({"installed": True, "calendarAvailable": True, "calendarReminders": True})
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
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_RELEASE_CALENDAR_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
