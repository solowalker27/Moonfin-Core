#!/usr/bin/env python3
"""Serve exact authorized Season and Episode downloader catalogs and library settings."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-series-providers-fixture.py")))
TMDB, TVDB, OMDB = (BASE[key] for key in ("TMDB", "TVDB", "OMDB"))
SELECTED = BASE["SERIES_ID"]
SEASON_RETIRED = "Retired Season Downloader"
EPISODE_RETIRED = "Retired Episode Downloader"
SEASON = {**BASE["SEASON"], "MetadataFetchers": [SEASON_RETIRED, TMDB],
          "MetadataFetcherOrder": ["", TMDB, None, SEASON_RETIRED]}
EPISODE = {**BASE["EPISODE"], "MetadataFetchers": [EPISODE_RETIRED, TMDB],
           "MetadataFetcherOrder": ["", TMDB, None, EPISODE_RETIRED]}
MOVIE_FETCHERS = BASE["BASE"]


class TVChildProviders:
    libraries = deepcopy(BASE["SeriesProviders"].libraries)
    events = []
    options_writes = []
    options_rejected = []

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/library-tv-child-providers-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                options = self.libraries[0]["LibraryOptions"]
                rows = options["TypeOptions"]
                if action == "state":
                    return self.reply({"events": self.events, "posts": self.options_writes, "libraries": self.libraries,
                                       "rejected": self.options_rejected + self.rejected_paths, "otherWrites": self.writes + self.writes_to_paths})
                if action == "configure":
                    if any(row["Type"] == "Season" for row in rows):
                        return self.reply({}, 409)
                    rows.insert(1, deepcopy(SEASON))
                    return self.reply({})
                if action == "concurrent":
                    options["FutureOptions"]["revision"] = 2
                    options["PathInfos"][0]["NetworkPath"] = "/fixtures/fresh"
                    rows[0]["ImageFetcherOrder"] = ["Fresh Series artwork"]
                    return self.reply({})
                if action == "stale":
                    rows[-1]["MetadataFetcherOrder"][0] = "New opaque Episode slot"
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        if path == MOVIE_FETCHERS["AVAILABLE"]:
            with self.lock:
                query = {"IsNewLibrary": ["false"], "LibraryContentType": ["tvshows"]} if self.prefix else {
                    "isNewLibrary": ["false"], "libraryContentType": ["tvshows"]
                }
                if (target.path != self.prefix + path or parse_qs(target.query) != query
                        or not self.is_admin() or self.revoked or self.headers.get("Cache-Control") != "no-store"):
                    self.options_rejected.append("Unexpected scoped downloader catalog read")
                    return self.reply({}, 403)
                self.events.append("catalog")
                series = [(TVDB, True), (TMDB, True), (OMDB, False)] if self.prefix else [(TMDB, True), (OMDB, True)]
                season = [(TMDB, False), (TVDB, True)] if self.prefix else [(TMDB, True)]
                episode = [(TVDB, True), (TMDB, False), (OMDB, False)] if self.prefix else [(TMDB, True), (OMDB, True)]
                return self.reply({"TypeOptions": [
                    {"Type": scope, "MetadataFetchers": [{"Name": name, "DefaultEnabled": enabled} for name, enabled in providers]}
                    for scope, providers in (("Series", series), ("Season", season), ("Episode", episode))
                ]})
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != MOVIE_FETCHERS["BASE"]["CHANGE"]:
            return super().do_POST()
        with self.lock:
            if (target.path != self.prefix + path or target.query or not self.is_admin() or self.revoked
                    or len(self.options_writes) >= 2 or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected Season or Episode mutation or replay")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            options = deepcopy(self.libraries[0]["LibraryOptions"])
            scope = "Episode" if self.options_writes else "Season"
            row = next((row for row in options["TypeOptions"] if row["Type"] == scope), None)
            if row is None:
                self.options_rejected.append("Attempted to configure an inherited row")
                return self.reply({}, 403)
            if scope == "Season":
                row["MetadataFetchers"] = [SEASON_RETIRED]
            else:
                row["MetadataFetcherOrder"] = (["", TVDB, None, EPISODE_RETIRED, TMDB, OMDB] if self.prefix
                                               else ["", OMDB, None, EPISODE_RETIRED, TMDB])
            if body != {"Id": SELECTED, "LibraryOptions": options}:
                self.options_rejected.append("Incorrect exact scope or modified unrelated library options")
                return self.reply({}, 422)
            self.options_writes.append(deepcopy(body))
            self.libraries[0]["LibraryOptions"] = options
            self.events.append(f"post {scope}")
            return self.reply({}, 503 if scope == "Episode" else 204)


class Emby(TVChildProviders, BASE["Emby"]):
    pass


class Jellyfin(TVChildProviders, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    is_emby = parser.parse_args().provider == "emby"
    handler = Emby if is_emby else Jellyfin
    handler.libraries[0].update({"ItemId": SELECTED, "Name": "Fixture Series", "CollectionType": "tvshows"})
    handler.libraries[1].update({"Name": "Fixture Music", "CollectionType": "music"})
    rows = [BASE["SERIES"], SEASON, EPISODE] if is_emby else [BASE["SERIES"], EPISODE]
    handler.libraries[0]["LibraryOptions"]["TypeOptions"] = deepcopy(rows)
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_TV_CHILD_PROVIDERS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
