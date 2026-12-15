#!/usr/bin/env python3
"""Verify exact Movie Backdrop Limit/MinWidth writes and server defaults."""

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


class MovieBackdrops:
    libraries = deepcopy(BASE["MovieArtworkProviders"].libraries)
    events = []
    options_writes = []
    options_rejected = []

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/library-movie-backdrops-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                options = self.libraries[0]["LibraryOptions"]
                movie = next(row for row in options["TypeOptions"] if row["Type"] == "Movie")
                backdrop = next((row for row in movie["ImageOptions"] if row["Type"] == "Backdrop"), None)
                if action == "state":
                    return self.reply({"events": self.events, "posts": self.options_writes, "libraries": self.libraries,
                                       "rejected": self.options_rejected + self.rejected_paths, "otherWrites": self.writes + self.writes_to_paths})
                if action == "configure" and not self.prefix and backdrop is None:
                    movie["ImageOptions"].insert(1, deepcopy(BACKDROP))
                    return self.reply({})
                if action == "concurrent" and backdrop is not None:
                    backdrop["MinWidth"] = 840
                    backdrop["Opaque"]["fresh"] = [True, None]
                    movie["ImageOptions"][0]["Limit"] = 6
                    movie["ImageFetchers"].append("Fresh artwork provider")
                    movie["ImageFetcherOrder"].insert(0, "Fresh artwork priority")
                    movie["MetadataFetchers"].append("Fresh metadata provider")
                    movie["MetadataFetcherOrder"].insert(0, "Fresh metadata priority")
                    options["PathInfos"][0]["NetworkPath"] = "/fixtures/fresh"
                    options["PathInfos"].append({"Path": "/new/movie-backdrops", "FutureFolderData": [7, 1]})
                    self.libraries[0]["Locations"].append("/new/movie-backdrops")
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
                query = {"IsNewLibrary": ["false"], "LibraryContentType": ["movies"]} if self.prefix else {
                    "isNewLibrary": ["false"], "libraryContentType": ["movies"]
                }
                if (target.path != self.prefix + path or parse_qs(target.query) != query
                        or not self.is_admin() or self.revoked or self.headers.get("Cache-Control") != "no-store"):
                    self.options_rejected.append("Unexpected scoped Movie backdrop catalog read")
                    return self.reply({}, 403)
                self.events.append("catalog")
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
            movie = next(row for row in options["TypeOptions"] if row["Type"] == "Movie")
            backdrop = next((row for row in movie["ImageOptions"] if row["Type"] == "Backdrop"), None)
            if backdrop is None:
                self.options_rejected.append("Attempted to create an inherited Backdrop row")
                return self.reply({}, 403)
            if not self.options_writes:
                backdrop["Limit"] = -2147483648
            else:
                backdrop["MinWidth"] = 0
            if body != {"Id": MOVIE_API["BASE"]["SELECTED"], "LibraryOptions": options}:
                self.options_rejected.append("Incorrect backdrop values, target or unrelated options")
                return self.reply({}, 422)
            self.options_writes.append(deepcopy(body))
            self.libraries[0]["LibraryOptions"] = options
            self.events.append("post")
            return self.reply({}, 503 if len(self.options_writes) == 1 else 204)


class Emby(MovieBackdrops, BASE["Emby"]):
    pass


class Jellyfin(MovieBackdrops, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    is_emby = parser.parse_args().provider == "emby"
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
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_MOVIE_BACKDROPS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
