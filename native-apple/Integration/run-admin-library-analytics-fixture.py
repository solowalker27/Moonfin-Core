#!/usr/bin/env python3
"""Serve read-only administrator Content Analytics on disposable loopback."""

import runpy
from pathlib import Path
from threading import Event
from urllib.parse import parse_qs, urlsplit

BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-media-summary-fixture.py")))
LIBRARIES = [{"ItemId": item_id, "Name": name, "CollectionType": collection_type} for item_id, name, collection_type in (
    ("m1", "Films", "movies"), ("h1", "Camera Roll", "homevideos"), ("c1", "Collections", "boxsets"),
    ("p1", "Playlists", "playlists"), ("v1", "Broadcasts", "live tv"),
)]
COUNTS = {("m1", "Movie"): 301, ("h1", "Video"): 4, ("h1", "Photo"): 0}
COMMON_QUERY = {"Recursive": ["true"], "EnableTotalRecordCount": ["true"]}
PAGE_QUERY = {"ParentId": ["m1"], "IncludeItemTypes": ["Movie"], **COMMON_QUERY, "Fields": ["Genres,MediaSources"],
              "SortBy": ["SortName"], "SortOrder": ["Ascending"], "Limit": ["300"],
              "EnableImageTypes": ["Primary"], "ImageTypeLimit": ["1"]}


class Fixture(BASE["Fixture"]):
    analytics = []
    rejected = []
    held = Event()
    released = Event()
    revoked = Event()

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        if path.startswith("/analytics-fixture/"):
            command = path.rsplit("/", 1)[-1]
            if command == "state":
                with self.lock:
                    return self.reply({"reads": self.analytics, "writes": self.writes,
                                       "held": self.held.is_set(), "rejected": self.rejected})
            if command == "revoke-and-release":
                self.revoked.set()
                self.released.set()
                return self.reply({})
            if command == "restore":
                self.revoked.clear()
                return self.reply({})
            return self.reply({}, 404)
        auth = self.headers.get("Authorization", "")
        admin = 'Token="fixture-admin"' in auth
        if path == "/Users/Me" and admin and self.revoked.is_set():
            return self.reply({"Id": "admin", "Policy": {"IsAdministrator": False, "IsDisabled": False}})
        if path == "/Library/VirtualFolders" and admin and not self.revoked.is_set():
            return self.reply(LIBRARIES)
        query = parse_qs(url.query)
        if path != "/Items" or query == BASE["BOOK_QUERY"]:
            return super().do_GET()
        parent = query.get("ParentId", [""])[0]
        item_type = query.get("IncludeItemTypes", [""])[0]
        with self.lock:
            self.analytics.append({"path": path, "query": query})
            if not admin or self.revoked.is_set():
                self.rejected.append("An unauthorized profile read analytics")
                return self.reply({}, 403)
        count_query = {"ParentId": [parent], "IncludeItemTypes": [item_type], "Limit": ["1"], **COMMON_QUERY}
        if query == count_query and (parent, item_type) in COUNTS:
            return self.reply({"TotalRecordCount": COUNTS[(parent, item_type)], "Items": []})
        start = query.get("StartIndex", [""])[0]
        if start in {"0", "300"} and query == {**PAGE_QUERY, "StartIndex": [start]}:
            if start == "0" and not self.held.is_set():
                self.held.set()
                self.released.wait(45)
            rows = [{"Id": f"film-{index}", "Name": f"Film {index}", "Type": "Movie", "ProductionYear": 2024,
                     "OfficialRating": "PG", "Genres": ["Drama"],
                     "MediaSources": [{"Container": "mkv", "MediaStreams": [{"Type": "Video", "Codec": "hevc"}]}]}
                    for index in range(int(start), min(int(start) + 300, 301))]
            try:
                return self.reply({"Items": rows, "TotalRecordCount": 301})
            except (BrokenPipeError, ConnectionResetError):
                return
        with self.lock:
            self.rejected.append(f"Unexpected analytics read: {self.path}")
        return self.reply({}, 422)


if __name__ == "__main__":
    with BASE["ThreadingHTTPServer"](("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_ANALYTICS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
