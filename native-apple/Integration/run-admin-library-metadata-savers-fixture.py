#!/usr/bin/env python3
"""Verify advertised metadata savers and scoped writes on disposable libraries."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-scanning-options-fixture.py")))
MOVIE = "fixture+movies"
TV = "fixture+series"
MUSIC = "fixture+music"
PERMITTED_COLLECTIONS = {"movies", "tvshows", "music"}
LEGACY_TV_SAVERS = ["Retired Saver", "Other old saver", "Retired Saver"]


class MetadataSavers:
    libraries = deepcopy(BASE["LibraryScanning"].libraries)
    retired = False

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/library-metadata-savers-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                movie = self.libraries[0]["LibraryOptions"]
                if action == "state":
                    return self.reply({"events": self.events, "posts": self.options_writes, "libraries": self.libraries,
                                       "rejected": self.options_rejected + self.rejected_paths, "otherWrites": self.writes + self.writes_to_paths})
                if action == "concurrent":
                    movie["FutureOptions"]["revision"] = 2
                    movie["PathInfos"][0]["NetworkPath"] = "/fixtures/fresh"
                    if self.prefix:
                        movie["MetadataSavers"].append("Fresh legacy saver")
                    return self.reply({})
                if action in {"retire", "restore"}:
                    type(self).retired = action == "retire"
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        inventory = BASE["LIBRARIES"] + ("/Query" if self.prefix else "")
        if path == inventory and self.headers.get("Cache-Control") == "no-store":
            with self.lock:
                if not self.is_admin() or self.revoked or target.path != self.prefix + path or target.query:
                    self.options_rejected.append("Unexpected scoped metadata saver inventory read")
                    return self.reply({}, 403)
                self.events.append("read")
                return self.reply({"Items": self.libraries, "TotalRecordCount": len(self.libraries)} if self.prefix else self.libraries)
        if path == "/Libraries/AvailableOptions":
            with self.lock:
                query_keys = ("IsNewLibrary", "LibraryContentType") if self.prefix else ("isNewLibrary", "libraryContentType")
                query = parse_qs(target.query)
                collection = query.get(query_keys[1], [None])[0]
                if (not self.is_admin() or self.revoked or target.path != self.prefix + path
                        or query != {query_keys[0]: ["false"], query_keys[1]: [collection]}
                        or collection not in PERMITTED_COLLECTIONS or self.headers.get("Cache-Control") != "no-store"):
                    self.options_rejected.append("Unexpected scoped metadata saver catalog read")
                    return self.reply({}, 403)
                self.events.append("catalog")
                return self.reply({
                    "MetadataSavers": [] if self.retired else [{"Name": "Nfo", "DefaultEnabled": not self.prefix}],
                    "MetadataReaders": [{"Name": "Nfo", "DefaultEnabled": True}],
                })
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != BASE["CHANGE"]:
            return super().do_POST()
        with self.lock:
            movie_enabled = ["Fresh legacy saver", "Nfo"] if self.prefix else []
            movie_restored = ["Fresh legacy saver"] if self.prefix else ["Nfo"]
            expected_writes = [(MOVIE, movie_enabled), (MOVIE, movie_restored), (TV, LEGACY_TV_SAVERS),
                               (TV, [*LEGACY_TV_SAVERS, "Nfo"]), (MUSIC, [])]
            index = len(self.options_writes)
            if (target.path != self.prefix + path or target.query or not self.is_admin() or self.revoked or self.retired
                    or index >= len(expected_writes) or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected metadata saver mutation or repeat")
                return self.reply({}, 403)
            identity, savers = expected_writes[index]
            library = next(row for row in self.libraries if row["ItemId"] == identity)
            expected = {**deepcopy(library["LibraryOptions"]), "MetadataSavers": savers}
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            if body != {"Id": identity, "LibraryOptions": expected}:
                self.options_rejected.append("Wrong saver list, library, or unrelated library options")
                return self.reply({}, 422)
            library["LibraryOptions"] = expected
            self.events.append("post")
            self.options_writes.append(body)
            return self.reply({}, 503 if index == 0 else 204)


class Emby(MetadataSavers, BASE["Emby"]):
    pass


class Jellyfin(MetadataSavers, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    emby = parser.parse_args().provider == "emby"
    handler = Emby if emby else Jellyfin
    movie, peer = handler.libraries
    movie.update({"ItemId": MOVIE, "Name": "Fixture Movies"})
    movie["LibraryOptions"]["TypeOptions"] = [{"Type": "Movie", "MetadataFetcherOrder": [None, "Remote metadata"]}]
    if emby:
        movie["LibraryOptions"]["MetadataSavers"] = []
    television = deepcopy(movie)
    television.update({"ItemId": TV, "Name": "Fixture Series", "CollectionType": "tvshows", "Locations": ["/fixture/series"]})
    television["LibraryOptions"].update({"PathInfos": [{"Path": "/fixture/series"}],
                                         "MetadataSavers": [LEGACY_TV_SAVERS[0], "Nfo", *LEGACY_TV_SAVERS[1:]],
                                         "LocalMetadataReaderOrder": ["Nfo", "Old reader"],
                                         "TypeOptions": [{"Type": "Series", "Future": [None, True]}]})
    music = deepcopy(movie)
    music.update({"ItemId": MUSIC, "Name": "Fixture Music", "CollectionType": "music", "Locations": ["/fixture/music"]})
    music["LibraryOptions"].update({"PathInfos": [{"Path": "/fixture/music"}], "MetadataSavers": ["Nfo"]})
    books = deepcopy(movie)
    books.update({"ItemId": "fixture+books", "Name": "Fixture Books", "CollectionType": "books", "Locations": ["/fixture/books"]})
    books["LibraryOptions"].update({"PathInfos": [{"Path": "/fixture/books"}], "MetadataSavers": ["Nfo"]})
    handler.libraries = [movie, television, music, books, peer]
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_METADATA_SAVERS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
