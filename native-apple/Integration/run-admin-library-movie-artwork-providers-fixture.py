#!/usr/bin/env python3
"""Serve exact Movie artwork offers and verify authorized enablement saves."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-metadata-fetchers-fixture.py")))
TMDB, OMDB, TVDB = (BASE[name] for name in ("TMDB", "OMDB", "TVDB"))
FANART = "FanArt"
SCREEN_GRAB = "Screen Grabber"
RETIRED = "Retired Movie Artwork Downloader"
MOVIE = {"Type": "Movie", "ImageFetchers": [RETIRED, TMDB], "ImageOptions": [{"Type": "Primary", "Limit": 4, "MinWidth": 0}],
         "MetadataFetchers": [OMDB], "MetadataFetcherOrder": ["", OMDB, None, TMDB],
         "FutureTypeOptions": {"preserve": [False, None, "legacy"]}}


class MovieArtworkProviders:
    libraries = deepcopy(BASE["MetadataFetchers"].libraries)
    events = []
    options_writes = []
    options_rejected = []

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        chosen = FANART if self.prefix else SCREEN_GRAB
        if path.startswith("/library-movie-artwork-providers-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                options = self.libraries[0]["LibraryOptions"]
                rows = options["TypeOptions"]
                movie = next((row for row in rows if row["Type"] == "Movie"), None)
                if action == "state":
                    return self.reply({"events": self.events, "posts": self.options_writes, "libraries": self.libraries,
                                       "rejected": self.options_rejected + self.rejected_paths, "otherWrites": self.writes + self.writes_to_paths})
                if action == "configure" and movie is None:
                    rows.append({**deepcopy(MOVIE), "ImageFetcherOrder": [TMDB, chosen, None, RETIRED]})
                    return self.reply({})
                if action == "concurrent" and movie is not None:
                    options["FutureOptions"]["revision"] = 2
                    options["PathInfos"][0]["NetworkPath"] = "/fixtures/fresh"
                    options["PathInfos"].append({"Path": "/new/artwork", "FutureFolderData": {"order": [2, 1]}})
                    self.libraries[0]["Locations"].append("/new/artwork")
                    movie.update({"MetadataFetchers": [OMDB, "New metadata downloader"],
                                  "MetadataFetcherOrder": ["", OMDB, "New metadata downloader", None, TMDB],
                                  "ImageFetcherOrder": [TMDB, chosen, "New artwork priority", None, RETIRED],
                                  "ImageOptions": [{"Type": "Primary", "Limit": 7, "MinWidth": 200}]})
                    return self.reply({})
                if action == "stale" and movie is not None:
                    movie["ImageFetchers"].append("New artwork downloader")
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        if path == BASE["AVAILABLE"]:
            with self.lock:
                query = {"IsNewLibrary": ["false"], "LibraryContentType": ["movies"]} if self.prefix else {
                    "isNewLibrary": ["false"], "libraryContentType": ["movies"]
                }
                if (target.path != self.prefix + path or parse_qs(target.query) != query
                        or not self.is_admin() or self.revoked or self.headers.get("Cache-Control") != "no-store"):
                    self.options_rejected.append("Unexpected scoped Movie artwork catalog read")
                    return self.reply({}, 403)
                self.events.append("catalog")
                names = [TMDB, TVDB, FANART, OMDB, "Image Capture"] if self.prefix else [
                    TMDB, OMDB, "Embedded Image Extractor", SCREEN_GRAB]
                return self.reply({"TypeOptions": [
                    {"Type": "Movie", "MetadataFetchers": [{"Name": TMDB}, {"Name": OMDB}, {"Name": "Metadata-only downloader"}],
                     "ImageFetchers": [{"Name": name, "DefaultEnabled": not self.prefix or name != OMDB} for name in names]},
                    {"Type": "Trailer", "ImageFetchers": [{"Name": "Trailer-only artwork downloader"}]},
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
                self.options_rejected.append("Unexpected Movie artwork mutation or replay")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            options = deepcopy(self.libraries[0]["LibraryOptions"])
            movie = next((row for row in options["TypeOptions"] if row["Type"] == "Movie"), None)
            if movie is None:
                self.options_rejected.append("Attempted to configure an inherited Movie artwork row")
                return self.reply({}, 403)
            chosen = FANART if self.prefix else SCREEN_GRAB
            movie["ImageFetchers"] = [RETIRED, chosen] if self.options_writes else [RETIRED]
            if body != {"Id": BASE["BASE"]["SELECTED"], "LibraryOptions": options}:
                self.options_rejected.append("Incorrect Movie artwork or changed unrelated library options")
                return self.reply({}, 422)
            self.options_writes.append(deepcopy(body))
            self.libraries[0]["LibraryOptions"] = options
            self.events.append("post")
            return self.reply({}, 204 if len(self.options_writes) == 2 else 503)


class Emby(MovieArtworkProviders, BASE["Emby"]):
    pass


class Jellyfin(MovieArtworkProviders, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    is_emby = parser.parse_args().provider == "emby"
    handler = Emby if is_emby else Jellyfin
    handler.libraries[1].update({"Name": "Fixture Music", "CollectionType": "music"})
    rows = [{"Type": "Trailer", "ImageFetchers": ["Trailer-only artwork downloader"],
             "ImageFetcherOrder": ["Trailer priority"], "ImageOptions": [{"Type": "Primary", "Limit": 2, "MinWidth": 0}],
             "MetadataFetchers": ["Trailer-only metadata downloader"], "MetadataFetcherOrder": ["Trailer metadata priority"]}]
    if is_emby:
        rows.append({**deepcopy(MOVIE), "ImageFetcherOrder": [TMDB, FANART, None, RETIRED]})
    handler.libraries[0]["LibraryOptions"]["TypeOptions"] = rows
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_MOVIE_ARTWORK_PROVIDERS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
