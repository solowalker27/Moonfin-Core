#!/usr/bin/env python3
"""Verify exact selected library-folder removal on isolated loopback."""

import argparse
from http.server import ThreadingHTTPServer
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-existing-library-folder-fixture.py")))
LIBRARIES = BASE["LIBRARIES"]
DELETE = LIBRARIES + "/Paths"
PRIMARY_ID = BASE["PRIMARY_ID"]
PRIMARY_NAME = BASE["PRIMARY_NAME"]
TARGET = BASE["FOLDER"]
FIRST = BASE["ORIGINAL"]
PEER = BASE["PEER"]


class RemoveFolder:
    events = []
    deletions = []
    rejected_removals = []
    libraries = [
        {"ItemId": PRIMARY_ID, "Name": PRIMARY_NAME, "CollectionType": "movies", "Locations": [TARGET, FIRST],
         "LibraryOptions": {"PathInfos": [{"Path": TARGET}, {"Path": FIRST}], "UnknownSettings": {"generation": 1}}},
        {"ItemId": "fixture-peer", "Name": "Fixture Movies Archive", "CollectionType": "movies", "Locations": [PEER],
         "LibraryOptions": {"PathInfos": [{"Path": PEER}], "UnknownSettings": {"generation": 2}}},
    ]

    def do_GET(self):
        path = urlsplit(self.path).path.removeprefix(self.prefix)
        if not path.startswith("/remove-library-folder-fixture/"):
            return super().do_GET()
        with self.lock:
            action = path.rsplit("/", 1)[-1]
            if action == "state":
                return self.reply({"events": self.events, "deletions": self.deletions, "rejected": self.rejected_removals + self.rejected_paths,
                                   "writes": self.writes, "libraries": self.libraries})
            if action == "revoke":
                type(self).revoked = True
                return self.reply({})
            return self.reply({}, 404)

    def do_DELETE(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != DELETE:
            self.rejected_removals.append("Unexpected delete " + path)
            return self.reply({}, 405)
        with self.lock:
            expected = {"name": [PRIMARY_NAME], "path": [TARGET], "refreshLibrary": ["true"]}
            if self.prefix:
                expected["Id"] = [PRIMARY_ID]
            query = parse_qs(target.query)
            if (target.path != self.prefix + DELETE or query != expected or not self.is_admin() or self.revoked or self.deletions
                    or self.headers.get("Cache-Control") != "no-store" or self.headers.get("Content-Length") not in {None, "0"}):
                self.rejected_removals.append("Incorrect selected folder, unauthorized request or replay")
                return self.reply({}, 403)
            self.events.append("delete")
            self.deletions.append(query)
            library = self.libraries[0]
            library["Locations"] = [folder for folder in library["Locations"] if folder != TARGET]
            library["LibraryOptions"]["PathInfos"] = [{"Path": folder} for folder in library["Locations"]]
            # The path was removed before the server lost the acknowledgement.
            return self.reply({}, 503)


class Emby(RemoveFolder, BASE["Emby"]):
    pass


class Jellyfin(RemoveFolder, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    parser.add_argument("--last", action="store_true")
    options = parser.parse_args()
    handler = Emby if options.provider == "emby" else Jellyfin
    if options.last:
        handler.libraries[0]["Locations"] = [TARGET]
        handler.libraries[0]["LibraryOptions"]["PathInfos"] = [{"Path": TARGET}]
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_REMOVE_LIBRARY_FOLDER_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
