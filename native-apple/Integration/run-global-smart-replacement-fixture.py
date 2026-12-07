#!/usr/bin/env python3
"""Synthetic authenticated Smart Download replacement with a retryable transfer failure."""

from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import parse_qs, urlsplit

ROOT = Path(__file__).resolve().parents[1]
SHARED = run_path(ROOT / "Integration/run-global-smart-download-fixture.py")


class ReplacementFixture(SHARED["GlobalSmartFixture"]):
    def episode(self, series, index, played=None):
        if series == "fresh" and index == 2:
            played = self.server.saved_watch
        return super().episode(series, index, played)

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if (route.path == "/Users/viewer/Items" and "StartIndex" in query
                and query.get("IncludeItemTypes") == ["Episode"] and query.get("SortBy") == ["DatePlayed"]):
            if not self.authorized():
                return self.reply(401)
            with self.server.lock:
                watched = [(series, 1, date) for series, date in self.server.watches.items()]
                if self.server.saved_watch is not None:
                    watched.append(("fresh", 2, self.server.saved_watch))
                watched.sort(key=lambda row: row[2], reverse=True)
                offset = int(query["StartIndex"][0])
                limit = int(query["Limit"][0])
                self.server.history.append({"owner": "viewer", "offset": offset, "filter": query.get("Filters", [""])[0]})
                rows = [self.episode(series, episode, date) for series, episode, date in watched[offset:offset + limit]]
            return self.data({"Items": rows, "TotalRecordCount": len(watched)})
        if route.path == "/Items/fresh-3/Download":
            if not self.authorized():
                return self.reply(401)
            with self.server.lock:
                first_attempt = "fresh-3" not in self.server.transfers
                if first_attempt:
                    self.server.transfers.append("fresh-3")
            if first_attempt:
                return self.reply(503)
        return super().do_GET()

    def do_POST(self):
        if urlsplit(self.path).path != "/fixture/global-smart-watch-saved-episode":
            return super().do_POST()
        with self.server.lock:
            if "fresh-2" not in self.server.transfers:
                return self.reply(409)
            if self.server.saved_watch is None:
                self.server.saved_watch = datetime.now(timezone.utc)
            frame = {"MessageType": "UserDataChanged", "Data": {"UserId": "viewer",
                     "UserDataList": [{"ItemId": "fresh-2"}]}}
            for peer in self.server.sockets:
                peer.put(frame)
        self.reply(204)


def main():
    with ThreadingHTTPServer(("127.0.0.1", 0), ReplacementFixture) as server:
        server.movie = (ROOT / "Resources/Demo.mp4").read_bytes()
        server.premiere_media = server.premiere_tracks = False
        server.provider = "jellyfin"
        server.episode_count = 4
        server.lock = Lock()
        server.sockets = set()
        server.connected = server.connections = server.peak_connections = 0
        server.dispatched = server.remote_capabilities = 0
        earlier = datetime.now(timezone.utc) - timedelta(days=2)
        server.watches = {"historical": earlier}
        server.foreign = earlier
        server.saved_watch = None
        server.history, server.episode_requests, server.transfers = [], [], []
        print(f"MOONFIN_GLOBAL_SMART_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
