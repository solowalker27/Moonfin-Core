#!/usr/bin/env python3
"""Exercise Calendar actions through a signed Jellyfin profile and Seerr."""

from collections import Counter
from datetime import date
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
from threading import Lock
from urllib.parse import parse_qs, urlsplit

MEDIA = (Path(__file__).resolve().parents[1] / "Resources" / "Demo.mp4").read_bytes()
TOKEN = "calendar-actions-fixture-token"
RUNTIME = 180000000
READY = {"Id": "calendar-ready", "Type": "Movie", "Name": "Calendar Library Film",
         "RunTimeTicks": RUNTIME, "MediaType": "Video"}
SERIES = {"Id": "calendar-series", "Type": "Series", "Name": "Calendar Library Series"}


class Fixture(BaseHTTPRequestHandler):
    counts = Counter()
    lock = Lock()

    def json(self, value, status=200):
        payload = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def record(self, key):
        with self.lock:
            self.counts[key] += 1

    def body(self):
        size = int(self.headers.get("Content-Length", "0"))
        return self.rfile.read(size)

    def authorized(self):
        return f'Token="{TOKEN}"' in self.headers.get("Authorization", "")

    def do_POST(self):
        path = urlsplit(self.path).path
        body = self.body()
        if path == "/Users/AuthenticateByName":
            if json.loads(body) == {"Username": "viewer", "Pw": ""}:
                self.json({"User": {"Id": "viewer", "Name": "Calendar Actions Profile"}, "AccessToken": TOKEN})
            else:
                self.json({}, 401)
        elif not self.authorized():
            self.json({}, 401)
        elif path == "/Items/calendar-ready/PlaybackInfo":
            self.record("playbackInfo")
            self.json({"PlaySessionId": "calendar-action-session", "MediaSources": [
                {"Id": "calendar-source", "RunTimeTicks": RUNTIME, "SupportsDirectPlay": True}
            ]})
        elif path.startswith("/Sessions/Playing"):
            self.send_response(204)
            self.end_headers()
        else:
            self.json({}, 404)

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path
        if path == "/System/Info/Public":
            self.json({"ServerName": "Calendar Actions Fixture"})
            return
        if path == "/fixture/state":
            with self.lock:
                self.json(dict(self.counts))
            return
        if path == "/Videos/calendar-ready/stream" and parse_qs(target.query).get("api_key") == [TOKEN]:
            self.serve_media()
            return
        if not self.authorized():
            self.json({}, 401)
            return

        seerr = "/Moonfin/Seerr/Api"
        if path == "/Moonfin/Ping":
            self.json({"installed": True, "settingsSyncEnabled": True, "calendarAvailable": True,
                       "seerrEnabled": True, "calendarReminders": False})
        elif path == "/Moonfin/Seerr/Status":
            self.json({"enabled": True, "authenticated": True, "seerrUserId": 42})
        elif path == "/Moonfin/Seerr/Sonarr/Calendar":
            shows_unmonitored = parse_qs(target.query).get("unmonitored") == ["true"]
            self.json([{"id": 105, "title": "Keep the Episode Plot Hidden", "seasonNumber": 2, "episodeNumber": 1,
                        "moonfinItemId": "calendar-series", "airDate": date.today().isoformat(),
                        "series": {"title": "Unmonitored Series", "tmdbId": 701, "tvdbId": 802, "monitored": False}}]
                      if shows_unmonitored else [])
        elif path == "/Moonfin/Seerr/Radarr/Calendar":
            self.json([{"id": 101, "title": "Ready Film", "digitalRelease": date.today().isoformat(),
                        "moonfinItemId": "calendar-ready", "hasFile": True},
                       {"id": 102, "title": "Missing Film", "digitalRelease": date.today().isoformat(),
                        "tmdbId": 42}])
        elif path == "/Users/viewer/Items/calendar-ready":
            self.record("verifiedItem")
            self.json(READY)
        elif path == "/Users/viewer/Items/calendar-series":
            self.json(SERIES)
        elif path == "/Users/viewer/Items" and parse_qs(target.query).get("Ids") == ["calendar-series"]:
            self.json({"Items": [{**SERIES, "RecursiveItemCount": 8,
                                  "UserData": {"PlayedPercentage": 20, "UnplayedItemCount": 7}}]})
        elif path == f"{seerr}/movie/42":
            self.record("seerrMovie")
            self.json({"id": 42, "title": "Seerr Movie Fixture", "overview": "Authenticated film details."})
        elif path == f"{seerr}/tv/701":
            self.record("seerrTV")
            self.json({"id": 701, "name": "Seerr Series Fixture", "overview": "Authenticated series details.",
                       "seasons": [{"seasonNumber": 1}, {"seasonNumber": 2}]})
        elif path == f"{seerr}/auth/me":
            self.json({"id": 42, "permissions": 0})
        elif path == f"{seerr}/settings/public":
            self.json({})
        elif path.startswith(seerr + "/"):
            self.json({"page": 1, "totalPages": 1, "results": []})
        elif path == "/Users/viewer/Items/Latest":
            self.json([])
        elif path.startswith(("/Items", "/Shows", "/UserItems/Resume", "/Users/viewer/Items", "/Users/viewer/Views")):
            self.json({"Items": [], "TotalRecordCount": 0})
        else:
            self.json({}, 404)

    def serve_media(self):
        content = MEDIA
        bounds = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        if bounds:
            start = int(bounds.group(1))
            end = min(int(bounds.group(2) or len(content)), len(content) - 1)
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {start}-{end}/{len(content)}")
            content = content[start:end + 1]
        else:
            self.send_response(200)
        self.send_header("Content-Length", str(len(content)))
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Accept-Ranges", "bytes")
        self.end_headers()
        if self.command != "HEAD":
            self.record("mediaRequests")
            try:
                self.wfile.write(content)
            except (BrokenPipeError, ConnectionResetError):
                pass


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_CALENDAR_ACTIONS_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
