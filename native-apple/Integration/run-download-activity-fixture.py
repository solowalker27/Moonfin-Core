#!/usr/bin/env python3
"""Record activity and media routing from normal native Downloads screens."""

import json
import re
import time
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import parse_qs, urlsplit

ROOT = Path(__file__).resolve().parents[1]
SHARED = run_path(ROOT / "Integration/run-native-track-fixture.py")
MOVIES = {
    item: {"Id": item, "Name": title, "Type": "Movie", "RunTimeTicks": 240_000_000}
    for item, title in (("manual", "Activity Manual"), ("original", "Activity Original"), ("silent", "Activity Silent"),
                        ("canceled", "Activity Canceled"), ("interrupted", "Activity Interrupted"),
                        ("refused", "Activity Refused"))
}
SERIES = {"Id": "series", "Name": "Activity Series", "Type": "Series", "ChildCount": 1}
EPISODE = {"Id": "episode", "Name": "Activity Episode", "Type": "Episode", "RunTimeTicks": 240_000_000,
           "ParentIndexNumber": 1, "IndexNumber": 1, "SeriesId": SERIES["Id"], "SeriesName": SERIES["Name"]}
ITEMS = {**MOVIES, "series": SERIES, "episode": EPISODE}
BOOKMARK = 90_000_003


class ActivityFixture(SHARED["Fixture"]):
    @property
    def device(self):
        match = re.search(r'DeviceId="([^"]+)"', self.headers.get("Authorization", ""))
        return match.group(1) if match else None

    def describe(self, item):
        return {**item, "UserData": {"PlaybackPositionTicks": BOOKMARK, "Played": False},
                "MediaSources": [{"Id": "source-" + item["Id"], "Size": len(self.server.movie), "Container": "mp4"}]}

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if route.path == "/System/Info/Public":
            return self.data({"ServerName": "Activity Fixture", "ProductName": "Jellyfin Server"})
        if route.path == "/fixture/activity":
            with self.server.lock:
                return self.data({"requests": self.server.requests.copy(), "events": self.server.events.copy(),
                                  "device": self.server.viewer_device, "forbiddenRedirects": self.server.forbidden_redirects})
        if route.path == "/fixture/forbidden":
            with self.server.lock:
                self.server.forbidden_redirects += 1
            return self.reply(500)
        if not self.authorized():
            return self.reply(401)
        if route.path == "/fixture/same-redirect":
            return self.reply(302, headers={"Location": "/fixture/redirected-file"})
        if route.path == "/fixture/cross-redirect":
            return self.reply(302, headers={"Location": f"http://localhost:{self.server.server_address[1]}/fixture/forbidden"})
        if route.path == "/fixture/redirected-file":
            return self.serve_movie()
        if route.path == "/Users/viewer/Items" and (search := query.get("SearchTerm")):
            matches = [self.describe(item) for item in ITEMS.values() if search[0].lower() in item["Name"].lower()]
            return self.data({"Items": matches, "TotalRecordCount": len(matches)})
        if route.path.startswith("/Users/viewer/Items/") and (item := ITEMS.get(route.path.split("/")[-1])):
            return self.data(self.describe(item))
        if route.path == "/Shows/series/Episodes":
            return self.data({"Items": [self.describe(EPISODE)], "TotalRecordCount": 1})
        match = re.fullmatch(r"/(?:Videos/([^/]+)/stream.mp4|Items/([^/]+)/Download)", route.path)
        if not match:
            return super().do_GET()
        converted, original = match.groups()
        item = converted or original
        if item not in ITEMS:
            return self.reply(404)
        if converted and (query.get("Static") != ["false"] or query.get("DeviceId") != [self.device]):
            return self.reply(422)
        with self.server.lock:
            self.server.requests.append({"item": item, "device": self.device,
                                         "session": query.get("PlaySessionId", [None])[0],
                                         "source": query.get("MediaSourceId", [None])[0]})
        if item == "refused":
            return self.reply(401)
        if item not in ("manual", "canceled", "interrupted"):
            return self.serve_movie()
        session = query["PlaySessionId"][0]
        self.send_response(200)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Content-Length", str(len(self.server.movie)))
        self.end_headers()
        first_chunk = 32_768
        self.wfile.write(self.server.movie[:first_chunk])
        self.wfile.flush()
        until = "Stopped" if item == "canceled" else "Progress"
        for _ in range(125):
            with self.server.lock:
                progressed = any(event["event"] == until and event["session"] == session
                                 for event in self.server.events)
            if progressed:
                break
            time.sleep(0.2)
        if item in ("canceled", "interrupted"):
            self.close_connection = True
            return
        try:
            self.wfile.write(self.server.movie[first_chunk:])
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/Users/AuthenticateByName":
            with self.server.lock:
                self.server.viewer_device = self.device
            return super().do_POST()
        if path not in ("/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"):
            return super().do_POST()
        if not self.authorized():
            return self.reply(401)
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or "{}")
        with self.server.lock:
            self.server.events.append({
                "event": path.split("/")[-1], "item": payload.get("Item", {}).get("Id"),
                "session": payload.get("PlaySessionId"), "device": self.device,
                "source": payload.get("MediaSourceId"), "ticks": payload.get("PositionTicks"),
                "usesWritableItem": "ItemId" in payload or "Failed" in payload,
            })
        self.reply(204)


def main():
    with ThreadingHTTPServer(("127.0.0.1", 0), ActivityFixture) as server:
        server.movie = (ROOT / "Resources/Demo.mp4").read_bytes()
        server.premiere_media = False
        server.premiere_tracks = False
        server.lock = Lock()
        server.requests = []
        server.events = []
        server.viewer_device = None
        server.forbidden_redirects = 0
        print(f"MOONFIN_DOWNLOAD_ACTIVITY_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
