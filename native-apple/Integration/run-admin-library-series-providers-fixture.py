#!/usr/bin/env python3
"""Verify authorized Series downloader edits while guarding Season and Episode settings."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-metadata-fetchers-fixture.py")))
TMDB = BASE["TMDB"]
TVDB = BASE["TVDB"]
OMDB = BASE["OMDB"]
RETIRED = "Historical Series Downloader"
SERIES_ID = "fixture+series"
SEASON = {"Type": "Season", "MetadataFetchers": ["Season-only downloader"], "MetadataFetcherOrder": ["Season priority"],
          "ImageFetcherOrder": ["Season artwork"], "ImageOptions": [{"Type": "Primary", "Limit": 2, "Future": ["keep"]}]}
EPISODE = {"Type": "Episode", "MetadataFetchers": ["Episode-only downloader"], "MetadataFetcherOrder": ["Episode priority"],
           "ImageFetcherOrder": ["Episode artwork"], "ImageOptions": [{"Type": "Primary", "Limit": 3}]}
SERIES = {"Type": "Series", "MetadataFetchers": [RETIRED, TMDB], "MetadataFetcherOrder": ["", TMDB, None, RETIRED],
          "ImageFetchers": ["Series image provider"], "ImageFetcherOrder": ["Series artwork priority"],
          "ImageOptions": [{"Type": "Primary", "Limit": 4}], "FutureTypeOptions": {"legacy": [None, True, "retained"]}}


class SeriesProviders:
    libraries = deepcopy(BASE["MetadataFetchers"].libraries)
    events = []
    options_writes = []
    options_rejected = []

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/library-series-providers-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                selected = self.libraries[0]["LibraryOptions"]
                series = next((row for row in selected["TypeOptions"] if row["Type"] == "Series"), None)
                if action == "state":
                    return self.reply({"events": self.events, "posts": self.options_writes, "libraries": self.libraries,
                                       "rejected": self.options_rejected + self.rejected_paths, "otherWrites": self.writes + self.writes_to_paths})
                if action == "configure":
                    if self.prefix or series is not None:
                        return self.reply({}, 409)
                    selected["TypeOptions"].insert(1, deepcopy(SERIES))
                    return self.reply({})
                if action == "concurrent":
                    selected["FutureOptions"]["revision"] = 2
                    selected["PathInfos"][0]["NetworkPath"] = "/fixtures/fresh"
                    selected["PathInfos"].append({"Path": "/new/series", "OpaqueFolderOption": [2, 1]})
                    self.libraries[0]["Locations"].append("/new/series")
                    selected["TypeOptions"][0]["ImageFetcherOrder"] = ["Fresh Season artwork"]
                    series["ImageFetcherOrder"] = ["Fresh Series artwork"]
                    return self.reply({})
                if action == "stale":
                    series["MetadataFetcherOrder"] = ([TMDB, "New opaque priority", TVDB, OMDB]
                                                        if self.prefix else [TMDB, "New opaque priority", OMDB])
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        if path == BASE["AVAILABLE"]:
            with self.lock:
                query = {"IsNewLibrary": ["false"], "LibraryContentType": ["tvshows"]} if self.prefix else {
                    "isNewLibrary": ["false"], "libraryContentType": ["tvshows"]
                }
                if (target.path != self.prefix + path or parse_qs(target.query) != query
                        or not self.is_admin() or self.revoked or self.headers.get("Cache-Control") != "no-store"):
                    self.options_rejected.append("Unexpected scoped Series catalog read")
                    return self.reply({}, 403)
                self.events.append("catalog")
                names = [TVDB, TMDB, OMDB] if self.prefix else [TMDB, OMDB]
                providers = [{"Name": name, "DefaultEnabled": not self.prefix or name != OMDB} for name in names]
                return self.reply({"TypeOptions": [
                    {"Type": "Season", "MetadataFetchers": [{"Name": "Season-only downloader", "DefaultEnabled": True}]},
                    {"Type": "Series", "MetadataFetchers": providers},
                    {"Type": "Episode", "MetadataFetchers": [{"Name": "Episode-only downloader", "DefaultEnabled": True}]},
                ]})
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != BASE["BASE"]["CHANGE"]:
            return super().do_POST()
        with self.lock:
            if (target.path != self.prefix + path or target.query or not self.is_admin() or self.revoked
                    or len(self.options_writes) >= 2 or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected Series mutation or replay")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            expected = deepcopy(self.libraries[0]["LibraryOptions"])
            series = next((row for row in expected["TypeOptions"] if row["Type"] == "Series"), None)
            if series is None:
                self.options_rejected.append("App attempted to configure an inherited Series row")
                return self.reply({}, 403)
            if not self.options_writes:
                series["MetadataFetchers"] = [RETIRED]
            else:
                series["MetadataFetcherOrder"] = (["", TVDB, None, RETIRED, TMDB, OMDB]
                                                  if self.prefix else ["", OMDB, None, RETIRED, TMDB])
            if body != {"Id": SERIES_ID, "LibraryOptions": expected}:
                self.options_rejected.append("Incorrect Series values or changed unrelated Season, Episode, or library options")
                return self.reply({}, 422)
            self.options_writes.append(deepcopy(body))
            self.libraries[0]["LibraryOptions"] = expected
            self.events.append("post")
            return self.reply({}, 503 if len(self.options_writes) == 1 else 204)


class Emby(SeriesProviders, BASE["Emby"]):
    pass


class Jellyfin(SeriesProviders, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    provider = parser.parse_args().provider
    handler = Emby if provider == "emby" else Jellyfin
    handler.libraries[0].update({"ItemId": SERIES_ID, "Name": "Fixture Series", "CollectionType": "tvshows"})
    handler.libraries[1].update({"Name": "Fixture Music", "CollectionType": "music"})
    rows = [SEASON, SERIES, EPISODE] if provider == "emby" else [SEASON, EPISODE]
    handler.libraries[0]["LibraryOptions"]["TypeOptions"] = deepcopy(rows)
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_SERIES_PROVIDERS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
