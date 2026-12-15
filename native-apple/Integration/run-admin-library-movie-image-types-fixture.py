#!/usr/bin/env python3
"""Serve scoped Movie, Series or Season image offers and verify only the selected Limit toggles."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-movie-artwork-providers-fixture.py")))
MOVIE_API = BASE["BASE"]


def configured_row(emby, scope):
    images = [{"Type": "Primary", "Limit": 4, "MinWidth": 200, "Opaque": [None, 5]},
              {"Type": "Backdrop", "Limit": 3, "MinWidth": 720},
              {"Type": "Logo", "Limit": -2, "MinWidth": 230},
              {"Type": "BoxRear", "Limit": 2, "MinWidth": 375, "Opaque": "legacy"}]
    if emby:
        images.extend([{"Type": "Art", "Limit": 0, "MinWidth": 310},
                       {"Type": "Banner", "Limit": None, "MinWidth": 300}])
    if emby and scope == "Series":
        images.append({"Type": "Disc", "Limit": 2, "MinWidth": 330})
    if scope == "Season":
        images[2] = {"Type": "Banner", "Limit": -2, "MinWidth": 230}
        images = images[:4] + [
            {"Type": "Disc", "Limit": 2, "MinWidth": 330},
            {"Type": "Art", "Limit": 3, "MinWidth": 310},
            {"Type": "Logo", "Limit": 4, "MinWidth": 640},
        ]
    return {**deepcopy(BASE["MOVIE"]), "Type": scope, "ImageFetcherOrder": [BASE["TMDB"], None, BASE["RETIRED"]], "ImageOptions": images}


class LibraryImageTypes:
    scope = "Movie"
    libraries = deepcopy(BASE["MovieArtworkProviders"].libraries)
    events = []
    options_writes = []
    options_rejected = []

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith(f"/library-{self.scope.lower()}-image-types-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                options = self.libraries[0]["LibraryOptions"]
                type_row = next((row for row in options["TypeOptions"] if row["Type"] == self.scope), None)
                if action == "state":
                    return self.reply({"events": self.events, "posts": self.options_writes, "libraries": self.libraries,
                                       "rejected": self.options_rejected + self.rejected_paths, "otherWrites": self.writes + self.writes_to_paths})
                if action == "configure" and not self.prefix and type_row is None:
                    options["TypeOptions"].append(configured_row(False, self.scope))
                    return self.reply({})
                if action == "concurrent" and type_row is not None:
                    type_row["ImageOptions"][0]["MinWidth"] = 360
                    type_row["ImageOptions"][0]["Opaque"] = [None, "fresh"]
                    type_row["ImageOptions"][1]["MinWidth"] = 960
                    type_row["ImageFetchers"].append("Fresh artwork provider")
                    type_row["ImageFetcherOrder"].insert(0, "Fresh artwork priority")
                    type_row["MetadataFetchers"].append("Fresh metadata provider")
                    type_row["MetadataFetcherOrder"].insert(0, "Fresh metadata priority")
                    options["PathInfos"][0]["NetworkPath"] = "/fixtures/fresh"
                    options["PathInfos"].append({"Path": "/new/image-types", "FutureFolderData": [7, 1]})
                    self.libraries[0]["Locations"].append("/new/image-types")
                    return self.reply({})
                if action == "stale" and type_row is not None:
                    type_row["ImageOptions"][0]["Limit"] = 6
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
                    self.options_rejected.append("Unexpected scoped image-type catalog request")
                    return self.reply({}, 403)
                self.events.append("catalog")
                movie_types = ["Primary", "Backdrop", "Logo", "Thumb"] + (["Banner", "Art", "Disc"] if self.prefix else [])
                defaults = [("Backdrop", 1, 1280), ("Art", 0, 0), ("Disc", 0, 0), ("Primary", 1, 0),
                            ("Banner", 0, 0), ("Thumb", 1, 0), ("Logo", 1, 0)]
                if self.scope == "Movie":
                    movie = {"Type": "Movie", "SupportedImageTypes": movie_types,
                             "DefaultImageOptions": [
                                 {"Type": name, "Limit": limit, "MinWidth": width} for name, limit, width in defaults
                             ],
                             "ImageFetchers": [{"Name": BASE["TMDB"], "DefaultEnabled": True}]}
                    trailer = {"Type": "Trailer", "SupportedImageTypes": ["Primary", "BoxRear"], "ImageFetchers": [{"Name": "Trailer Art"}]}
                    return self.reply({"TypeOptions": [trailer, movie]})
                series_types = ["Primary", "Backdrop", "Logo", "Thumb"] + (["Banner", "Art"] if self.prefix else [])
                series_names = [BASE["TVDB"], "FanArt", BASE["TMDB"], BASE["OMDB"]] if self.prefix else [BASE["TMDB"]]
                series = {"Type": "Series", "SupportedImageTypes": series_types,
                          "DefaultImageOptions": [{"Type": name, "Limit": limit, "MinWidth": width} for name, limit, width in defaults],
                          "ImageFetchers": [{"Name": name, "DefaultEnabled": True} for name in series_names]}
                season_names = [BASE["TVDB"], "FanArt", BASE["TMDB"]] if self.prefix else [BASE["TMDB"]]
                season = {"Type": "Season", "SupportedImageTypes": ["Primary", "Banner", "Backdrop", "Thumb"] if self.prefix else ["Primary"],
                          "ImageFetchers": [{"Name": name, "DefaultEnabled": True} for name in season_names],
                          "DefaultImageOptions": [{"Type": name, "Limit": limit, "MinWidth": width}
                                                  for name, limit, width in [("Backdrop", 0, 1280), ("Primary", 1, 0), ("Banner", 0, 0), ("Thumb", 0, 0)]]}
                episode_names = [BASE["TVDB"], BASE["TMDB"], BASE["OMDB"], "Image Capture"] if self.prefix else [
                    BASE["TMDB"], BASE["OMDB"], "Embedded Image Extractor", "Screen Grabber"
                ]
                episode = {"Type": "Episode", "SupportedImageTypes": ["Primary"],
                           "ImageFetchers": [{"Name": name, "DefaultEnabled": True} for name in episode_names]}
                return self.reply({"TypeOptions": [season, episode, series]})
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != MOVIE_API["BASE"]["CHANGE"]:
            return super().do_POST()
        with self.lock:
            if (target.path != self.prefix + path or target.query or not self.is_admin() or self.revoked
                    or (self.scope == "Season" and not self.prefix)
                    or len(self.options_writes) >= 2 or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected Movie image-type mutation or replay")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            options = deepcopy(self.libraries[0]["LibraryOptions"])
            type_row = next((row for row in options["TypeOptions"] if row["Type"] == self.scope), None)
            if type_row is None:
                self.options_rejected.append("Attempted to configure an inherited item type")
                return self.reply({}, 403)
            enabled = bool(self.options_writes)
            edited = {"Primary": 1 if enabled else 0}
            if enabled:
                edited["Banner" if self.scope == "Season" else "Logo"] = 1
                if self.prefix and self.scope != "Season":
                    edited["Art"] = 1
            for image in type_row["ImageOptions"]:
                if image["Type"] in edited:
                    image["Limit"] = edited[image["Type"]]
            if body != {"Id": self.libraries[0]["ItemId"], "LibraryOptions": options}:
                self.options_rejected.append("Incorrect scoped image limits or changed unrelated settings")
                return self.reply({}, 422)
            self.options_writes.append(deepcopy(body))
            self.libraries[0]["LibraryOptions"] = options
            self.events.append("post")
            return self.reply({}, 204 if enabled else 503)


class Emby(LibraryImageTypes, BASE["Emby"]):
    pass


class Jellyfin(LibraryImageTypes, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    parser.add_argument("--scope", choices=["movie", "series", "season"], default="movie")
    args = parser.parse_args()
    is_emby = args.provider == "emby"
    handler = Emby if is_emby else Jellyfin
    handler.libraries[1].update({"Name": "Fixture Music", "CollectionType": "music"})
    rows = [{"Type": "Trailer", "ImageFetchers": ["Trailer artwork"], "ImageFetcherOrder": ["Trailer priority"],
             "ImageOptions": [{"Type": "Primary", "Limit": 3, "MinWidth": 222}],
             "MetadataFetchers": ["Trailer metadata"], "MetadataFetcherOrder": ["Trailer metadata priority"]}]
    if args.scope in ("series", "season"):
        handler.scope = args.scope.capitalize()
        handler.libraries[0].update({"ItemId": "fixture+series", "Name": "Fixture Series", "CollectionType": "tvshows"})
        if args.scope == "series":
            rows[0].update({"Type": "Season", "ImageFetchers": [BASE["TMDB"]]})
        else:
            rows[0].update({"Type": "Series", "ImageFetchers": [BASE["TMDB"]],
                            "ImageOptions": [{"Type": "Banner", "Limit": 8, "MinWidth": 600},
                                             {"Type": "Backdrop", "Limit": 11, "MinWidth": 1280}]})
        rows.append({"Type": "Episode", "ImageFetchers": [BASE["OMDB"]], "ImageFetcherOrder": ["Episode priority"],
                     "MetadataFetchers": ["Episode metadata"], "MetadataFetcherOrder": [None, "Episode priority"],
                     "ImageOptions": [{"Type": "Primary", "Limit": 7, "MinWidth": 960, "FutureImage": [None, 2]}],
                     "FutureEpisode": [None, "keep"]})
    if is_emby or args.scope == "season":
        rows.append(configured_row(is_emby, handler.scope))
    handler.libraries[0]["LibraryOptions"]["TypeOptions"] = rows
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_{args.scope.upper()}_IMAGE_TYPES_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
