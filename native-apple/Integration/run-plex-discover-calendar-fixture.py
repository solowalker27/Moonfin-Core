#!/usr/bin/env python3
"""Run separate Plex Media Server and Moonbase endpoints for native connection tests."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from datetime import datetime, timedelta, timezone
import json
from threading import Lock, Thread
from urllib.parse import parse_qs, urlsplit

PLEX_TOKEN = "fixture-pms"
HOME_TOKEN = "fixture-home-pms"
CALENDAR_ONLY = "fixture-calendar-pms"
CLOUD_TOKENS = {PLEX_TOKEN: "fixture-cloud", HOME_TOKEN: "fixture-home-cloud"}
LOCK = Lock()
SIGNED_IN = set()
TEST_DATE = datetime.now(timezone.utc) + timedelta(days=1)


class JSONFixture(BaseHTTPRequestHandler):
    def token(self):
        return self.headers.get("X-Plex-Token")

    def write_json(self, payload, status=200):
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class PlexFixture(JSONFixture):
    def do_GET(self):
        if self.token() not in {PLEX_TOKEN, HOME_TOKEN, CALENDAR_ONLY}:
            self.write_json({}, 401)
        elif urlsplit(self.path).path == "/library/sections":
            self.write_json({"MediaContainer": {"Directory": [{"key": "5", "type": "show", "title": "Fixture TV"}]}})
        elif urlsplit(self.path).path == "/library/metadata/501":
            self.write_json({"MediaContainer": {"Metadata": [{
                "ratingKey": "501", "type": "show", "title": "In Progress",
                "leafCount": 12, "viewedLeafCount": 3, "userRating": 10,
            }]}})
        else:
            self.write_json({}, 404)


class MoonbaseFixture(JSONFixture):
    def do_GET(self):
        if self.token() not in {PLEX_TOKEN, HOME_TOKEN, CALENDAR_ONLY} or self.headers.get("Authorization"):
            self.write_json({}, 401)
            return
        url = urlsplit(self.path)
        if url.path == "/gateway/Moonfin/Ping":
            self.write_json({"installed": True, "seerrEnabled": self.token() in CLOUD_TOKENS,
                             "settingsSyncEnabled": False, "calendarAvailable": True, "calendarDaysBack": 7, "calendarDaysAhead": 21,
                             "calendarReminders": False, "arrQueueAvailable": True})
        elif url.path == "/gateway/Moonfin/Seerr/Status":
            with LOCK:
                signed_in = self.token() in SIGNED_IN
            self.write_json({"enabled": self.token() in CLOUD_TOKENS, "authenticated": signed_in,
                             "seerrUserId": 83 if signed_in else None})
        elif url.path == "/gateway/Moonfin/Seerr/Api/discover/trending":
            with LOCK:
                signed_in = self.token() in SIGNED_IN
            if signed_in:
                self.write_json({"page": 1, "totalPages": 1, "results": [
                    {"id": 104, "mediaType": "movie", "title": "Plex Discover Fixture"}
                ]})
            else:
                self.write_json({}, 403)
        elif url.path == "/gateway/Moonfin/Seerr/Api/settings/discover":
            with LOCK:
                signed_in = self.token() in SIGNED_IN
            if signed_in:
                self.write_json([{"id": 67, "type": 14, "title": "Companion Picks", "data": "31", "enabled": True}])
            else:
                self.write_json({}, 403)
        elif url.path in {"/gateway/Moonfin/Seerr/Radarr/Calendar", "/gateway/Moonfin/Seerr/Sonarr/Calendar"}:
            query = parse_qs(url.query)
            if not (query.get("start") and query.get("end")):
                self.write_json({}, 400)
                return
            if "/Radarr/" in url.path:
                self.write_json([{"id": 34, "tmdbId": 204, "title": "Calendar Film",
                                  "digitalRelease": TEST_DATE.date().isoformat()}])
            else:
                self.write_json([{"id": 53, "seasonNumber": 2, "episodeNumber": 4, "title": "Fixture Episode",
                                  "airDateUtc": TEST_DATE.isoformat(), "moonfinItemId": "501",
                                  "series": {"title": "Calendar Series", "tvdbId": 480}}])
        elif url.path == "/gateway/Moonfin/Seerr/Radarr/Queue" and parse_qs(url.query) == {"tmdbId": ["204"]}:
            self.write_json({"service": "radarr", "inArr": True, "canRemove": False, "items": []})
        else:
            self.write_json({}, 404)

    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        if (urlsplit(self.path).path != "/gateway/Moonfin/Seerr/Login" or self.token() not in CLOUD_TOKENS
                or self.headers.get("Authorization")
                or data != {"authType": "plex", "authToken": CLOUD_TOKENS.get(self.token())}):
            self.write_json({}, 403)
            return
        with LOCK:
            if self.token() in SIGNED_IN:
                self.write_json({}, 409)
                return
            SIGNED_IN.add(self.token())
        self.write_json({"success": True, "seerrUserId": 83})


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), PlexFixture) as pms, (
        ThreadingHTTPServer(("127.0.0.1", 0), MoonbaseFixture)
    ) as companion:
        Thread(target=pms.serve_forever, daemon=True).start()
        print(f"MOONFIN_PLEX_DISCOVER_PMS=http://127.0.0.1:{pms.server_address[1]}", flush=True)
        print(f"MOONFIN_PLEX_DISCOVER_COMPANION=http://127.0.0.1:{companion.server_address[1]}/gateway", flush=True)
        companion.serve_forever()
