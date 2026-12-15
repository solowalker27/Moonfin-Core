#!/usr/bin/env python3
"""Verify exact Movie, Series or Season Backdrop Limit/MinWidth writes and server defaults."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-movie-artwork-providers-fixture.py")))
MOVIE_API = BASE["BASE"]
BACKDROP = {"Type": "Backdrop", "Limit": 3, "MinWidth": 720, "Opaque": {"preserve": [None, 4]}}
PRIMARY = {"Type": "Primary", "Limit": 4, "MinWidth": 200, "Opaque": {"keep": True}}
LOGO = {"Type": "Logo", "Limit": 1, "MinWidth": 0}


class LibraryBackdrops:
    scope = "Movie"
    libraries = deepcopy(BASE["MovieArtworkProviders"].libraries)
    events = []
    options_writes = []
    options_rejected = []

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith(f"/library-{self.scope.lower()}-backdrops-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                options = self.libraries[0]["LibraryOptions"]
                type_row = next(row for row in options["TypeOptions"] if row["Type"] == self.scope)
                backdrop = next((row for row in type_row["ImageOptions"] if row["Type"] == "Backdrop"), None)
                if action == "state":
                    return self.reply({"events": self.events, "posts": self.options_writes, "libraries": self.libraries,
                                       "rejected": self.options_rejected + self.rejected_paths, "otherWrites": self.writes + self.writes_to_paths})
                if action == "configure" and backdrop is None and (not self.prefix or self.scope == "Season"):
                    type_row["ImageOptions"].insert(1, deepcopy(BACKDROP))
                    return self.reply({})
                if action == "concurrent" and backdrop is not None:
                    backdrop["MinWidth"] = 840
                    backdrop["Opaque"]["fresh"] = [True, None]
                    type_row["ImageOptions"][0]["Limit"] = 6
                    type_row["ImageFetchers"].append("Fresh artwork provider")
                    type_row["ImageFetcherOrder"].insert(0, "Fresh artwork priority")
                    type_row["MetadataFetchers"].append("Fresh metadata provider")
                    type_row["MetadataFetcherOrder"].insert(0, "Fresh metadata priority")
                    options["PathInfos"][0]["NetworkPath"] = "/fixtures/fresh"
                    options["PathInfos"].append({"Path": f"/new/{self.scope.lower()}-backdrops", "FutureFolderData": [7, 1]})
                    self.libraries[0]["Locations"].append(f"/new/{self.scope.lower()}-backdrops")
                    return self.reply({})
                if action == "stale" and backdrop is not None:
                    backdrop["MinWidth"] = 640
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        if path == MOVIE_API["AVAILABLE"]:
            with self.lock:
                collection = self.libraries[0]["CollectionType"]
                query = {"IsNewLibrary": ["false"], "LibraryContentType": [collection]} if self.prefix else {
                    "isNewLibrary": ["false"], "libraryContentType": [collection]
                }
                if (target.path != self.prefix + path or parse_qs(target.query) != query
                        or not self.is_admin() or self.revoked or self.headers.get("Cache-Control") != "no-store"):
                    self.options_rejected.append("Unexpected scoped backdrop catalog read")
                    return self.reply({}, 403)
                self.events.append("catalog")
                if self.scope in ("Series", "Season"):
                    def providers(names):
                        return [{"Name": name, "DefaultEnabled": True} for name in names]
                    series = [BASE["TMDB"]]
                    season = [BASE["TMDB"]]
                    if self.prefix:
                        series = [BASE["TVDB"], "FanArt", BASE["TMDB"], BASE["OMDB"]]
                        season = [BASE["TVDB"], "FanArt", BASE["TMDB"]]
                    episode = [BASE["TVDB"], BASE["TMDB"], BASE["OMDB"], "Image Capture"] if self.prefix else [
                        BASE["TMDB"], BASE["OMDB"], "Embedded Image Extractor", "Screen Grabber"
                    ]
                    return self.reply({"TypeOptions": [
                        {"Type": "Season", "ImageFetchers": providers(season),
                         "SupportedImageTypes": ["Primary", "Banner", "Backdrop", "Thumb"] if self.prefix else ["Primary"],
                         "DefaultImageOptions": [{"Type": "Backdrop", "Limit": 0, "MinWidth": 1280}]},
                        {"Type": "Series", "ImageFetchers": providers(series),
                         "SupportedImageTypes": ["Primary", "Banner", "Backdrop", "Logo", "Art", "Thumb"] if self.prefix
                         else ["Primary", "Backdrop", "Logo", "Thumb"],
                         "DefaultImageOptions": [{"Type": "Backdrop", "Limit": 1, "MinWidth": 1280}]},
                        {"Type": "Episode", "ImageFetchers": providers(episode), "SupportedImageTypes": ["Primary"],
                         "DefaultImageOptions": [{"Type": "Backdrop", "Limit": 7, "MinWidth": 960}]},
                    ]})
                return self.reply({"TypeOptions": [
                    {"Type": "Movie", "SupportedImageTypes": ["Primary", "Backdrop", "Logo", "Thumb"],
                     "DefaultImageOptions": [{"Type": "Primary", "Limit": 1, "MinWidth": 0},
                                             {"Type": "Backdrop", "Limit": 1, "MinWidth": 1280}],
                     "MetadataFetchers": [{"Name": BASE["TMDB"], "DefaultEnabled": True}],
                     "ImageFetchers": [{"Name": BASE["TMDB"], "DefaultEnabled": True},
                                       {"Name": BASE["OMDB"], "DefaultEnabled": not self.prefix}]},
                    {"Type": "Trailer", "SupportedImageTypes": ["Primary", "Backdrop"],
                     "DefaultImageOptions": [{"Type": "Backdrop", "Limit": 99, "MinWidth": 99}]},
                ]})
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != MOVIE_API["BASE"]["CHANGE"]:
            return super().do_POST()
        with self.lock:
            if (target.path != self.prefix + path or target.query or not self.is_admin() or self.revoked
                    or len(self.options_writes) >= 2 or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected backdrop mutation or replay")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            options = deepcopy(self.libraries[0]["LibraryOptions"])
            type_row = next(row for row in options["TypeOptions"] if row["Type"] == self.scope)
            backdrop = next((row for row in type_row["ImageOptions"] if row["Type"] == "Backdrop"), None)
            if backdrop is None:
                self.options_rejected.append("Attempted to create an inherited Backdrop row")
                return self.reply({}, 403)
            if not self.options_writes:
                backdrop["Limit"] = -2147483648
            else:
                backdrop["MinWidth"] = 0
            if body != {"Id": self.libraries[0]["ItemId"], "LibraryOptions": options}:
                self.options_rejected.append("Incorrect backdrop values, target or unrelated options")
                return self.reply({}, 422)
            self.options_writes.append(deepcopy(body))
            self.libraries[0]["LibraryOptions"] = options
            self.events.append("post")
            return self.reply({}, 503 if len(self.options_writes) == 1 else 204)


class Emby(LibraryBackdrops, BASE["Emby"]):
    pass


class Jellyfin(LibraryBackdrops, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    parser.add_argument("--scope", choices=["movie", "series", "season"], default="movie")
    args = parser.parse_args()
    is_emby = args.provider == "emby"
    handler = Emby if is_emby else Jellyfin
    handler.libraries[1].update({"Name": "Fixture Music", "CollectionType": "music"})
    images = [PRIMARY, BACKDROP, LOGO] if is_emby else [PRIMARY, LOGO]
    handler.libraries[0]["LibraryOptions"]["TypeOptions"] = [
        {"Type": "Trailer", "ImageFetchers": ["Trailer artwork"], "ImageFetcherOrder": ["Trailer order"],
         "ImageOptions": [{"Type": "Backdrop", "Limit": 2, "MinWidth": 1280}],
         "MetadataFetchers": ["Trailer metadata"], "MetadataFetcherOrder": ["Trailer metadata order"]},
        {**deepcopy(BASE["MOVIE"]), "ImageFetcherOrder": [BASE["TMDB"], None, BASE["RETIRED"]],
         "ImageOptions": deepcopy(images)},
    ]
    if args.scope in ("series", "season"):
        handler.scope = args.scope.capitalize()
        handler.libraries[0].update({"ItemId": "fixture+series", "Name": "Fixture Series", "CollectionType": "tvshows"})
        season, series = handler.libraries[0]["LibraryOptions"]["TypeOptions"]
        season["Type"] = "Season"
        season["ImageFetchers"] = [BASE["TMDB"]]
        series["Type"] = "Series"
        if args.scope == "season":
            season["ImageOptions"] = deepcopy([PRIMARY, LOGO])
            season["FutureSeason"] = {"legacy": [None, "keep"]}
            series["ImageOptions"] = [{"Type": "Backdrop", "Limit": 11, "MinWidth": 2600},
                                      {"Type": "Primary", "Limit": 8, "MinWidth": 800}]
        handler.libraries[0]["LibraryOptions"]["TypeOptions"].append(
            {"Type": "Episode", "ImageFetchers": [BASE["OMDB"]], "ImageFetcherOrder": ["Episode artwork priority"],
             "MetadataFetchers": ["Episode metadata"], "MetadataFetcherOrder": [None, "Episode priority"],
             "ImageOptions": [{"Type": "Backdrop", "Limit": 7, "MinWidth": 960}],
             "OpaqueEpisode": {"marker": [None, True]}},
        )
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_{args.scope.upper()}_BACKDROPS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
