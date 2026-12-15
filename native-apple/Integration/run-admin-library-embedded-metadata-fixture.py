#!/usr/bin/env python3
"""Verify exact Embedded Info writes for disposable Jellyfin and Emby libraries."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-metadata-fixture.py")))
TITLES = "EnableEmbeddedTitles"
EXTRAS = "EnableEmbeddedExtrasTitles"
EPISODES = "EnableEmbeddedEpisodeInfos"
MOVIE = "fixture+movies"
TV = "fixture+series"
MUSIC = "fixture+music"


class EmbeddedMetadata:
    libraries = deepcopy(BASE["LibraryMetadata"].libraries)

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        inventory = BASE["BASE"]["LIBRARIES"] + "/Query"
        if self.prefix and path == inventory and self.headers.get("Cache-Control") == "no-store":
            with self.lock:
                if not self.is_admin() or self.revoked or target.path != self.prefix + path or target.query:
                    self.options_rejected.append("Unexpected scoped Emby Embedded Info inventory read")
                    return self.reply({}, 403)
                self.events.append("read")
                return self.reply({"Items": self.libraries, "TotalRecordCount": len(self.libraries)})
        if path.startswith("/library-embedded-metadata-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                movie = self.libraries[0]["LibraryOptions"]
                if action == "state":
                    return self.reply({"events": self.events, "posts": self.options_writes, "libraries": self.libraries,
                                       "rejected": self.options_rejected + self.rejected_paths, "otherWrites": self.writes + self.writes_to_paths})
                if action == "concurrent":
                    movie["FutureOptions"]["revision"] = 2
                    movie["PathInfos"][0]["NetworkPath"] = "/fixtures/fresh"
                    movie["MetadataSavers"].append("Fresh saver")
                    movie["TypeOptions"][0]["MetadataFetcherOrder"].insert(0, "Fresh metadata priority")
                    return self.reply({})
                if action == "stale-titles" and not self.prefix and movie[TITLES] and movie[EXTRAS]:
                    movie[TITLES] = False
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != BASE["BASE"]["CHANGE"]:
            return super().do_POST()
        with self.lock:
            expected_writes = (
                [(MOVIE, {TITLES: True}), (MOVIE, {TITLES: False}), (TV, {TITLES: True})] if self.prefix else
                [(MOVIE, {TITLES: True, EXTRAS: True}), (MOVIE, {TITLES: False}), (MOVIE, {TITLES: True}), (TV, {EPISODES: True})]
            )
            index = len(self.options_writes)
            if (target.path != self.prefix + path or target.query or not self.is_admin() or self.revoked
                    or index >= len(expected_writes) or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected Embedded Info mutation or repeat")
                return self.reply({}, 403)
            identity, fields = expected_writes[index]
            library = next(row for row in self.libraries if row["ItemId"] == identity)
            expected = {**deepcopy(library["LibraryOptions"]), **fields}
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            if body != {"Id": identity, "LibraryOptions": expected}:
                self.options_rejected.append("Incorrect Embedded Info changes or modified unrelated library options")
                return self.reply({}, 422)
            library["LibraryOptions"] = expected
            self.events.append("post")
            self.options_writes.append(body)
            return self.reply({}, 503 if index == 0 else 204)


class Emby(EmbeddedMetadata, BASE["Emby"]):
    pass


class Jellyfin(EmbeddedMetadata, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    emby = parser.parse_args().provider == "emby"
    handler = Emby if emby else Jellyfin
    movie, peer = handler.libraries
    movie.update({"ItemId": MOVIE, "Name": "Fixture Movies"})
    movie["LibraryOptions"].update(
        {TITLES: False, "MetadataCountryCode": "ZZ-MOONFIN", "MetadataSavers": ["Nfo", "Unknown saver"],
         "TypeOptions": [{"Type": "Movie", "MetadataFetcherOrder": [None, "Movie metadata"], "ImageFetcherOrder": ["Preserve Artwork"]}]}
    )
    if not emby:
        movie["LibraryOptions"].update({EXTRAS: False, EPISODES: True})
    television = deepcopy(movie)
    television.update({"ItemId": TV, "Name": "Fixture Series", "CollectionType": "tvshows", "Locations": ["/fixture/series"]})
    television["LibraryOptions"]["PathInfos"] = [{"Path": "/fixture/series"}]
    television["LibraryOptions"]["TypeOptions"] = [{"Type": "Series", "Future": [None, True]}]
    if not emby:
        television["LibraryOptions"][EPISODES] = False
    music = deepcopy(movie)
    music.update({"ItemId": MUSIC, "Name": "Fixture Music", "CollectionType": "music", "Locations": ["/fixture/music"]})
    music["LibraryOptions"].update({"PathInfos": [{"Path": "/fixture/music"}], TITLES: True})
    handler.libraries = [movie, television, music, peer]
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_EMBEDDED_METADATA_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
