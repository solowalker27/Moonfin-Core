#!/usr/bin/env python3
"""Verify Series artwork mutations against exact authenticated stock-shaped offers."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-series-providers-fixture.py")))
TMDB, TVDB, OMDB = (BASE[key] for key in ("TMDB", "TVDB", "OMDB"))
FANART = "FanArt"
RETIRED = "Retired Series Artwork Downloader"


def series_row(is_emby):
    first = TVDB if is_emby else TMDB
    return {**deepcopy(BASE["SERIES"]), "ImageFetchers": [RETIRED, first], "ImageFetcherOrder": ["", first, None, RETIRED],
            "ImageOptions": [{"Type": "Primary", "Limit": 4, "MinWidth": 100}]}


class SeriesArtwork:
    libraries = deepcopy(BASE["SeriesProviders"].libraries)
    events = []
    options_writes = []
    options_rejected = []

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/library-series-artwork-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                options = self.libraries[0]["LibraryOptions"]
                rows = options["TypeOptions"]
                selected = next((row for row in rows if row["Type"] == "Series"), None)
                if action == "state":
                    return self.reply({"events": self.events, "posts": self.options_writes, "libraries": self.libraries,
                                       "rejected": self.options_rejected + self.rejected_paths, "otherWrites": self.writes + self.writes_to_paths})
                if action == "configure" and selected is None and not self.prefix:
                    rows.insert(1, series_row(False))
                    return self.reply({})
                if action == "concurrent" and selected is not None:
                    options["FutureOptions"]["revision"] = 2
                    options["PathInfos"][0]["NetworkPath"] = "/fixtures/fresh"
                    options["PathInfos"].append({"Path": "/new/series-artwork", "FutureFolderData": [3, 1]})
                    self.libraries[0]["Locations"].append("/new/series-artwork")
                    selected.update({"MetadataFetchers": [TMDB, "Fresh Series metadata downloader"],
                                     "MetadataFetcherOrder": ["", OMDB, None, "Fresh Series metadata downloader"],
                                     "ImageOptions": [{"Type": "Primary", "Limit": 8, "MinWidth": 220}]})
                    rows[0]["ImageOptions"] = [{"Type": "Backdrop", "Limit": 3, "MinWidth": 400}]
                    return self.reply({})
                if action == "stale" and selected is not None:
                    if self.prefix:
                        selected["ImageFetcherOrder"].insert(0, "Fresh opaque priority")
                    else:
                        selected["ImageFetchers"].append("Fresh configured artwork provider")
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        if path == BASE["BASE"]["AVAILABLE"]:
            with self.lock:
                query = {"IsNewLibrary": ["false"], "LibraryContentType": ["tvshows"]} if self.prefix else {
                    "isNewLibrary": ["false"], "libraryContentType": ["tvshows"]
                }
                if (target.path != self.prefix + path or parse_qs(target.query) != query
                        or not self.is_admin() or self.revoked or self.headers.get("Cache-Control") != "no-store"):
                    self.options_rejected.append("Unexpected Series artwork catalog context")
                    return self.reply({}, 403)
                self.events.append("catalog")
                image_offers = (
                    [("Season", [(TVDB, True), (FANART, False), (TMDB, False)]),
                     ("Series", [(TVDB, True), (FANART, True), (TMDB, False), (OMDB, False)]),
                     ("Episode", [(TVDB, True), (TMDB, False), (OMDB, False), ("Image Capture", True)])]
                    if self.prefix else
                    [("Season", [(TMDB, True)]),
                     ("Series", [(TMDB, True)]),
                     ("Episode", [(TMDB, True), (OMDB, True), ("Embedded Image Extractor", True), ("Screen Grabber", True)])]
                )
                return self.reply({"TypeOptions": [
                    {"Type": scope, "ImageFetchers": [{"Name": name, "DefaultEnabled": enabled} for name, enabled in providers],
                     "MetadataFetchers": [{"Name": TMDB, "DefaultEnabled": True}, {"Name": OMDB, "DefaultEnabled": True}]}
                    for scope, providers in image_offers
                ]})
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != BASE["BASE"]["BASE"]["CHANGE"]:
            return super().do_POST()
        with self.lock:
            if (target.path != self.prefix + path or target.query or not self.is_admin() or self.revoked
                    or len(self.options_writes) >= 2 or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected Series artwork mutation or replay")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            options = deepcopy(self.libraries[0]["LibraryOptions"])
            selected = next((row for row in options["TypeOptions"] if row["Type"] == "Series"), None)
            if selected is None:
                self.options_rejected.append("Attempted to create an inherited Series row")
                return self.reply({}, 403)
            if not self.options_writes:
                selected["ImageFetchers"] = [RETIRED]
            elif self.prefix:
                selected["ImageFetcherOrder"] = ["", FANART, None, RETIRED, TVDB, TMDB, OMDB]
            else:
                selected["ImageFetchers"] = [RETIRED, TMDB]
            if body != {"Id": BASE["SERIES_ID"], "LibraryOptions": options}:
                self.options_rejected.append("Incorrect Series artwork target or unrelated option change")
                return self.reply({}, 422)
            self.options_writes.append(deepcopy(body))
            self.libraries[0]["LibraryOptions"] = options
            self.events.append("post")
            return self.reply({}, 503 if len(self.options_writes) == 1 else 204)


class Emby(SeriesArtwork, BASE["Emby"]):
    pass


class Jellyfin(SeriesArtwork, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    is_emby = parser.parse_args().provider == "emby"
    handler = Emby if is_emby else Jellyfin
    handler.libraries[0].update({"ItemId": BASE["SERIES_ID"], "Name": "Fixture Series", "CollectionType": "tvshows"})
    handler.libraries[1].update({"Name": "Fixture Music", "CollectionType": "music"})
    rows = []
    for key in ("SEASON", "EPISODE"):
        row = deepcopy(BASE[key])
        row["ImageFetchers"] = [f"{key.title()} retained artwork"]
        rows.append(row)
    if is_emby:
        rows.insert(1, series_row(True))
    handler.libraries[0]["LibraryOptions"]["TypeOptions"] = rows
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_SERIES_ARTWORK_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
