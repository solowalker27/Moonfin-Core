#!/usr/bin/env python3
"""Serve Movie downloader ordering and verify exact configured-library updates."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-metadata-fetchers-fixture.py")))
TMDB = BASE["TMDB"]
OMDB = BASE["OMDB"]
TVDB = BASE["TVDB"]
RETIRED = BASE["RETIRED"]
SIBLING = BASE["SIBLING"]
ORDER = "MetadataFetcherOrder"


class MovieOrder:
    libraries = deepcopy(BASE["MetadataFetchers"].libraries)
    options_writes = []
    options_rejected = []
    events = []
    retired = False

    def do_GET(self):
        path = urlsplit(self.path).path.removeprefix(self.prefix)
        if path.startswith("/library-metadata-order-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                selected = self.libraries[0]["LibraryOptions"]
                movie = next(row for row in selected["TypeOptions"] if row["Type"] == "Movie")
                if action == "state":
                    return self.reply({"events": self.events, "posts": self.options_writes, "libraries": self.libraries,
                                       "rejected": self.options_rejected + self.rejected_paths,
                                       "otherWrites": self.writes + self.writes_to_paths})
                if action == "concurrent":
                    selected["FutureOptions"]["revision"] = 2
                    selected["PathInfos"][0]["NetworkPath"] = "/fixtures/fresh"
                    selected["PathInfos"].append({"Path": "/new/priority", "FutureFolderData": {"order": [2, 1]}})
                    self.libraries[0]["Locations"].append("/new/priority")
                    movie["MetadataFetchers"].append("Remote-only configured downloader")
                    movie["ImageFetcherOrder"] = ["Fresh artwork provider", "Existing artwork provider"]
                    return self.reply({})
                if action == "stale":
                    movie[ORDER] = [OMDB, "Updated legacy priority", TMDB, TVDB] if self.prefix else                                    [TMDB, "Updated legacy priority", OMDB]
                    return self.reply({})
                if action in {"retire", "restore"}:
                    type(self).retired = action == "retire"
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
            if (target.path != self.prefix + path or target.query or not self.is_admin() or self.revoked or self.retired
                    or self.options_writes or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected downloader-order mutation or replay")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            expected = deepcopy(self.libraries[0]["LibraryOptions"])
            movie = next(row for row in expected["TypeOptions"] if row["Type"] == "Movie")
            movie[ORDER] = [TVDB, TMDB, OMDB] if self.prefix else ["", RETIRED, OMDB, None, RETIRED, TMDB]
            if body != {"Id": BASE["BASE"]["SELECTED"], "LibraryOptions": expected}:
                self.options_rejected.append("Incorrect order, opaque slots, unrelated library settings, or Movie target")
                return self.reply({}, 422)
            self.options_writes.append(deepcopy(body))
            self.libraries[0]["LibraryOptions"] = expected
            self.events.append("post")
            return self.reply({}, 503)


class Emby(MovieOrder, BASE["Emby"]):
    pass


class Jellyfin(MovieOrder, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    provider = parser.parse_args().provider
    handler = Emby if provider == "emby" else Jellyfin
    handler.libraries[1].update({"Name": "Fixture Music", "CollectionType": "music"})
    row = {"Type": "Movie", "MetadataFetchers": [RETIRED, TMDB], "ImageFetchers": ["Existing artwork provider"],
           ORDER: [] if provider == "emby" else ["", RETIRED, TMDB, None, RETIRED],
           "ImageFetcherOrder": ["Existing artwork provider"], "ImageOptions": [{"Type": "Primary", "Limit": 2}],
           "FutureTypeOptions": {"raw": [True, None, "keep"]}}
    handler.libraries[0]["LibraryOptions"]["TypeOptions"] = [deepcopy(SIBLING), row]
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_METADATA_ORDER_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
