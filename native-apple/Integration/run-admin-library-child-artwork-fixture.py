#!/usr/bin/env python3
"""Serve distinct stock-shaped Season and Episode artwork offers and exact library edits."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-series-artwork-fixture.py")))
SERIES = BASE["BASE"]
TMDB, TVDB, OMDB, FANART = (BASE[key] for key in ("TMDB", "TVDB", "OMDB", "FANART"))
SEASON_RETIRED = "Retired Season Artwork"
EPISODE_RETIRED = "Retired Episode Artwork"
EMBEDDED = "Embedded Image Extractor"


def child_row(scope, is_emby):
    first = TVDB if is_emby else TMDB
    retired = SEASON_RETIRED if scope == "Season" else EPISODE_RETIRED
    return {**deepcopy(SERIES[scope.upper()]), "ImageFetchers": [retired, first],
            "ImageFetcherOrder": ["", first, None, retired],
            "ImageOptions": [{"Type": "Primary", "Limit": 3, "MinWidth": 120}]}


class ChildArtwork:
    libraries = deepcopy(BASE["SeriesArtwork"].libraries)
    events = []
    options_writes = []
    options_rejected = []

    def do_GET(self):
        path = urlsplit(self.path).path.removeprefix(self.prefix)
        if path.startswith("/library-child-artwork-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                options = self.libraries[0]["LibraryOptions"]
                rows = options["TypeOptions"]
                if action == "state":
                    return self.reply({"events": self.events, "posts": self.options_writes, "libraries": self.libraries,
                                       "rejected": self.options_rejected + self.rejected_paths, "otherWrites": self.writes + self.writes_to_paths})
                if action == "configure" and not self.prefix and not any(row["Type"] == "Season" for row in rows):
                    rows.insert(1, child_row("Season", False))
                    return self.reply({})
                if action == "concurrent":
                    options["FutureOptions"]["revision"] = 2
                    options["PathInfos"][0]["NetworkPath"] = "/fixtures/fresh"
                    options["PathInfos"].append({"Path": "/new/child-artwork", "FutureFolderData": [2, 5]})
                    self.libraries[0]["Locations"].append("/new/child-artwork")
                    rows[0]["ImageOptions"] = [{"Type": "Primary", "Limit": 9, "MinWidth": 180}]
                    rows[1]["MetadataFetcherOrder"] = ["", "Fresh Season Metadata", None]
                    rows[2]["ImageOptions"] = [{"Type": "Primary", "Limit": 8, "MinWidth": 360}]
                    return self.reply({})
                if action == "stale":
                    rows[2]["ImageFetcherOrder"].insert(0, "Fresh opaque Episode priority")
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != SERIES["BASE"]["BASE"]["CHANGE"]:
            return super().do_POST()
        with self.lock:
            if (target.path != self.prefix + path or target.query or not self.is_admin() or self.revoked
                    or len(self.options_writes) >= 2 or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected child artwork mutation or replay")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            options = deepcopy(self.libraries[0]["LibraryOptions"])
            scope = "Episode" if self.options_writes else "Season"
            row = next((row for row in options["TypeOptions"] if row["Type"] == scope), None)
            if row is None:
                self.options_rejected.append("Attempted to create an inherited child artwork row")
                return self.reply({}, 403)
            if scope == "Season":
                row["ImageFetchers"] = [SEASON_RETIRED]
            else:
                row["ImageFetchers"] = [EPISODE_RETIRED, TVDB, TMDB] if self.prefix else [EPISODE_RETIRED, TMDB, OMDB]
                row["ImageFetcherOrder"] = (["", TMDB, None, EPISODE_RETIRED, TVDB, OMDB, "Image Capture"] if self.prefix
                                            else ["", OMDB, None, EPISODE_RETIRED, TMDB, EMBEDDED, "Screen Grabber"])
            if body != {"Id": SERIES["SERIES_ID"], "LibraryOptions": options}:
                self.options_rejected.append("Incorrect exact child artwork target or changed unrelated settings")
                return self.reply({}, 422)
            self.options_writes.append(deepcopy(body))
            self.libraries[0]["LibraryOptions"] = options
            self.events.append(f"post {scope}")
            return self.reply({}, 503 if scope == "Episode" else 204)


class Emby(ChildArtwork, BASE["Emby"]):
    pass


class Jellyfin(ChildArtwork, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    is_emby = parser.parse_args().provider == "emby"
    handler = Emby if is_emby else Jellyfin
    handler.libraries[0].update({"ItemId": SERIES["SERIES_ID"], "Name": "Fixture Series", "CollectionType": "tvshows"})
    handler.libraries[1].update({"Name": "Fixture Music", "CollectionType": "music"})
    rows = [BASE["series_row"](is_emby), child_row("Episode", is_emby)]
    if is_emby:
        rows.insert(1, child_row("Season", True))
    handler.libraries[0]["LibraryOptions"]["TypeOptions"] = rows
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_CHILD_ARTWORK_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
