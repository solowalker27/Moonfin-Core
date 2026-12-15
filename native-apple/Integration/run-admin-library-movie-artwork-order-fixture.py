#!/usr/bin/env python3
"""Verify that moving an advertised Movie artwork provider writes only exact priority."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-movie-artwork-providers-fixture.py")))
TMDB, OMDB, TVDB, RETIRED = (BASE[key] for key in ("TMDB", "OMDB", "TVDB", "RETIRED"))
EMBEDDED = "Embedded Image Extractor"


class MovieArtworkOrder:
    libraries = deepcopy(BASE["MovieArtworkProviders"].libraries)
    events = []
    options_writes = []
    options_rejected = []

    def do_GET(self):
        path = urlsplit(self.path).path.removeprefix(self.prefix)
        if path.startswith("/library-movie-artwork-order-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                options = self.libraries[0]["LibraryOptions"]
                movie = next(row for row in options["TypeOptions"] if row["Type"] == "Movie")
                if action == "state":
                    return self.reply({"events": self.events, "posts": self.options_writes, "libraries": self.libraries,
                                       "rejected": self.options_rejected + self.rejected_paths, "otherWrites": self.writes + self.writes_to_paths})
                if action == "concurrent":
                    options["FutureOptions"]["revision"] = 2
                    options["PathInfos"][0]["NetworkPath"] = "/fixtures/fresh"
                    options["PathInfos"].append({"Path": "/new/artwork-order", "FutureFolderData": {"order": [3, 1]}})
                    self.libraries[0]["Locations"].append("/new/artwork-order")
                    movie.update({"ImageFetchers": [RETIRED, TMDB, "Fresh unknown artwork downloader"],
                                  "MetadataFetchers": [OMDB, "Fresh metadata downloader"],
                                  "MetadataFetcherOrder": ["", OMDB, "Fresh metadata downloader", None, TMDB],
                                  "ImageOptions": [{"Type": "Primary", "Limit": 8, "MinWidth": 300}]})
                    return self.reply({})
                if action == "stale":
                    movie["ImageFetcherOrder"].insert(0, "Fresh opaque priority")
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != BASE["BASE"]["BASE"]["CHANGE"]:
            return super().do_POST()
        with self.lock:
            if (target.path != self.prefix + path or target.query or not self.is_admin() or self.revoked
                    or self.options_writes or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected artwork priority mutation or replay")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            options = deepcopy(self.libraries[0]["LibraryOptions"])
            movie = next(row for row in options["TypeOptions"] if row["Type"] == "Movie")
            movie["ImageFetcherOrder"] = ([TVDB, TMDB, BASE["FANART"], OMDB, "Image Capture"] if self.prefix
                                         else ["", RETIRED, OMDB, None, RETIRED, TMDB, EMBEDDED, BASE["SCREEN_GRAB"]])
            if body != {"Id": BASE["BASE"]["BASE"]["SELECTED"], "LibraryOptions": options}:
                self.options_rejected.append("Incorrect Movie artwork priority or modified unrelated settings")
                return self.reply({}, 422)
            self.options_writes.append(deepcopy(body))
            self.libraries[0]["LibraryOptions"] = options
            self.events.append("post")
            return self.reply({}, 503)


class Emby(MovieArtworkOrder, BASE["Emby"]):
    pass


class Jellyfin(MovieArtworkOrder, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    is_emby = parser.parse_args().provider == "emby"
    handler = Emby if is_emby else Jellyfin
    handler.libraries[1].update({"Name": "Fixture Music", "CollectionType": "music"})
    handler.libraries[0]["LibraryOptions"]["TypeOptions"] = [
        {"Type": "Trailer", "ImageFetchers": ["Trailer artwork"], "ImageFetcherOrder": ["Trailer order"],
         "ImageOptions": [{"Type": "Primary", "Limit": 2, "MinWidth": 0}], "MetadataFetchers": ["Trailer metadata"],
         "MetadataFetcherOrder": ["Trailer metadata order"]},
        {**deepcopy(BASE["MOVIE"]), "ImageFetcherOrder": [] if is_emby else ["", RETIRED, TMDB, None, RETIRED]},
    ]
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_MOVIE_ARTWORK_ORDER_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
