#!/usr/bin/env python3
"""Exercise signed global Smart Downloads with isolated authenticated watch events."""

import argparse
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import parse_qs, urlsplit

ROOT = Path(__file__).resolve().parents[1]
SHARED = run_path(ROOT / "Integration/run-followed-events-fixture.py")
wire_date = SHARED["FOLLOW"]["wire_date"]

OLD, FRESH, PAUSED, FOREIGN = "historical", "fresh", "paused", "foreign"


class GlobalSmartFixture(SHARED["ForegroundFixture"]):
    def episode(self, series, index, played=None):
        episode = {
            "Id": f"{series}-{index}", "Name": f"{series.title()} Episode {index}", "Type": "Episode",
            "ParentIndexNumber": 1, "IndexNumber": index, "RunTimeTicks": 240_000_000,
            "SeriesId": series, "SeriesName": f"{series.title()} Global Smart",
            "MediaSources": [{"Id": f"source-{series}-{index}", "Size": len(self.server.movie), "Container": "mp4"}],
        }
        if played:
            episode["UserData"] = {"Played": True, "LastPlayedDate": wire_date(played)}
        return episode

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if route.path == "/System/Info/Public":
            product = "Emby Server" if self.server.provider == "emby" else "Jellyfin Server"
            return self.data({"ServerName": "Global Smart Fixture", "ProductName": product})
        if route.path == "/fixture/global-smart-state":
            with self.server.lock:
                return self.data({"history": self.server.history[:], "episodes": self.server.episode_requests[:],
                                  "transfers": self.server.transfers[:], "connected": len(self.server.sockets),
                                  "remoteCapabilities": self.server.remote_capabilities})
        if route.path in ("/socket", "/embywebsocket"):
            return self.relay(route)
        if not self.authorized():
            return self.reply(401)
        if (route.path.startswith("/Users/") and route.path.endswith("/Items")
                and query.get("IncludeItemTypes") == ["Episode"] and query.get("SortBy") == ["DatePlayed"]):
            user = route.path.split("/")[2]
            with self.server.lock:
                owned = self.server.watches.items() if user == "viewer" else {FOREIGN: self.server.foreign}.items()
                watched = [self.episode(series, 1, date) for series, date in sorted(owned, key=lambda pair: -pair[1].timestamp())]
                if "StartIndex" in query:
                    self.server.history.append({"owner": user, "offset": int(query["StartIndex"][0]),
                                                "filter": query.get("Filters", [""])[0]})
                offset = int(query.get("StartIndex", ["0"])[0])
                limit = int(query.get("Limit", ["100"])[0])
                return self.data({"Items": watched[offset:offset + limit], "TotalRecordCount": len(watched)})
        if route.path.startswith("/Shows/") and route.path.endswith("/Episodes"):
            series = route.path.split("/")[2]
            if series in (OLD, FRESH, PAUSED, FOREIGN):
                with self.server.lock:
                    # Home's Next Up can also fetch episodes. Record only the
                    # automatic download query so it cannot mask historical regressions.
                    if query.get("EnableImages") == ["false"] and query.get("Fields") == ["MediaSources"]:
                        self.server.episode_requests.append(series)
                    watched_at = self.server.watches.get(series)
                    rows = [self.episode(series, number, watched_at if number == 1 else None)
                            for number in range(1, self.server.episode_count + 1)]
                    return self.data({"Items": rows, "TotalRecordCount": len(rows)})
        if route.path.startswith("/Items/") and route.path.endswith("/Download"):
            item = route.path.split("/")[2]
            if item.split("-")[0] in (OLD, FRESH, PAUSED, FOREIGN):
                with self.server.lock:
                    self.server.transfers.append(item)
                return self.serve_movie()
        return super().do_GET()

    def do_POST(self):
        if urlsplit(self.path).path != "/fixture/global-smart-watch":
            return super().do_POST()
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if request not in (FRESH, PAUSED, FOREIGN):
            return self.reply(400)
        with self.server.lock:
            if request == FOREIGN:
                self.server.foreign = datetime.now(timezone.utc)
            else:
                self.server.watches[request] = datetime.now(timezone.utc)
            frame = {"MessageType": "UserDataChanged", "Data": {
                "UserId": "other" if request == FOREIGN else "viewer", "UserDataList": [{"ItemId": f"{request}-1"}]}}
            for peer in self.server.sockets:
                peer.put(frame)
        self.reply(204)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=("jellyfin", "emby"), default="jellyfin")
    parser.add_argument("--episode-count", type=int, choices=range(3, 8), default=3)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", 0), GlobalSmartFixture) as server:
        server.movie = (ROOT / "Resources/Demo.mp4").read_bytes()
        server.premiere_media = server.premiere_tracks = False
        server.provider = args.provider
        server.episode_count = args.episode_count
        server.lock = Lock()
        server.sockets = set()
        server.connected = server.connections = server.peak_connections = 0
        server.dispatched = server.remote_capabilities = 0
        earlier = datetime.now(timezone.utc) - timedelta(days=2)
        server.watches = {OLD: earlier}
        server.foreign = earlier
        server.history, server.episode_requests, server.transfers = [], [], []
        print(f"MOONFIN_GLOBAL_SMART_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
