#!/usr/bin/env python3
"""Serve an authorized Movie provider catalog and verify library-scoped enablement."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-scanning-options-fixture.py")))
AVAILABLE = "/Libraries/AvailableOptions"
TMDB = "TheMovieDb"
OMDB = "The Open Movie Database"
TVDB = "TheTVDB"
RETIRED = "Retired Movie Provider"
SIBLING = {"Type": "Trailer", "MetadataFetchers": ["Separate Trailer Provider"],
           "MetadataFetcherOrder": ["Separate Trailer Provider"], "ImageFetcherOrder": ["Trailer images"],
           "FutureTypeOptions": {"ordered": [None, "trailer"]}}


class MetadataFetchers:
    libraries = deepcopy(BASE["LibraryScanning"].libraries)
    options_writes = []
    options_rejected = []
    events = []
    retired = False

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/library-metadata-fetchers-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                selected = self.libraries[0]["LibraryOptions"]
                if action == "state":
                    return self.reply({"events": self.events, "posts": self.options_writes, "libraries": self.libraries,
                                       "rejected": self.options_rejected + self.rejected_paths, "otherWrites": self.writes + self.writes_to_paths})
                if action == "configure":
                    if self.prefix or any(row["Type"] == "Movie" for row in selected["TypeOptions"]):
                        return self.reply({}, 409)
                    selected["TypeOptions"].append({"Type": "Movie", "MetadataFetchers": [TMDB, OMDB],
                                                    "MetadataFetcherOrder": [TMDB, OMDB], "ImageFetchers": ["Configured image provider"],
                                                    "ImageFetcherOrder": ["Configured image provider"], "ImageOptions": []})
                    return self.reply({})
                if action == "concurrent":
                    selected["FutureOptions"]["revision"] = 2
                    selected["PathInfos"][0]["NetworkPath"] = "/fixtures/fresh"
                    selected["PathInfos"].append({"Path": "/new/metadata", "FutureFolderData": {"order": [2, 1]}})
                    self.libraries[0]["Locations"].append("/new/metadata")
                    movie = next((row for row in selected["TypeOptions"] if row["Type"] == "Movie"), None)
                    if movie:
                        movie["ImageOptions"] = [{"Type": "Primary", "Limit": 4, "Future": {"keep": True}}]
                    return self.reply({})
                if action == "retire":
                    type(self).retired = True
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        if path == AVAILABLE:
            with self.lock:
                query = {"IsNewLibrary": ["false"], "LibraryContentType": ["movies"]} if self.prefix else {
                    "isNewLibrary": ["false"], "libraryContentType": ["movies"]
                }
                if (target.path != self.prefix + path or parse_qs(target.query) != query
                        or not self.is_admin() or self.revoked or self.headers.get("Cache-Control") != "no-store"):
                    self.options_rejected.append("Unexpected scoped Movie catalog read")
                    return self.reply({}, 403)
                self.events.append("catalog")
                providers = [] if self.retired else [{"Name": TMDB, "DefaultEnabled": True}]
                if self.prefix:
                    providers.append({"Name": TVDB, "DefaultEnabled": True})
                providers.append({"Name": OMDB, "DefaultEnabled": not self.prefix})
                return self.reply({"TypeOptions": [
                    {"Type": "Movie", "MetadataFetchers": providers, "ImageFetchers": [{"Name": "Do not expose image provider"}]},
                    {"Type": "Trailer", "MetadataFetchers": [{"Name": "Do not expose trailer provider", "DefaultEnabled": True}]},
                ]})
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != BASE["CHANGE"]:
            return super().do_POST()
        with self.lock:
            if (target.path != self.prefix + path or target.query or not self.is_admin() or self.revoked or self.retired
                    or len(self.options_writes) >= 2 or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected Movie mutation or replay")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            expected = deepcopy(self.libraries[0]["LibraryOptions"])
            movie = next((row for row in expected["TypeOptions"] if row["Type"] == "Movie"), None)
            if movie is None:
                self.options_rejected.append("App attempted to override inherited behavior by creating a Movie row")
                return self.reply({}, 403)
            if self.prefix:
                movie["MetadataFetchers"] = [RETIRED, TMDB] + ([OMDB] if self.options_writes else [])
            else:
                movie["MetadataFetchers"] = [] if self.options_writes else [OMDB]
            if body != {"Id": BASE["SELECTED"], "LibraryOptions": expected}:
                self.options_rejected.append("Modified unrelated options, incorrect exact provider names, or incorrect Movie target")
                return self.reply({}, 422)
            self.options_writes.append(deepcopy(body))
            self.libraries[0]["LibraryOptions"] = expected
            self.events.append("post")
            return self.reply({}, 503 if len(self.options_writes) == 1 else 204)


class Emby(MetadataFetchers, BASE["Emby"]):
    pass


class Jellyfin(MetadataFetchers, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    provider = parser.parse_args().provider
    handler = Emby if provider == "emby" else Jellyfin
    handler.libraries[1].update({"Name": "Fixture Music", "CollectionType": "music"})
    options = handler.libraries[0]["LibraryOptions"]
    options["TypeOptions"] = [deepcopy(SIBLING)]
    if provider == "emby":
        options["TypeOptions"].insert(0, {"Type": "Movie", "MetadataFetchers": [RETIRED],
                                         "MetadataFetcherOrder": [RETIRED, OMDB, TMDB],
                                         "ImageFetcherOrder": ["Existing Movie image provider"], "ImageOptions": []})
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_METADATA_FETCHERS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
