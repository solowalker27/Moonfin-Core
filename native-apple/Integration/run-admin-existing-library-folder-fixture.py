#!/usr/bin/env python3
"""Serve fixture-only library folder additions for both supported servers."""

import argparse
import json
from http.server import ThreadingHTTPServer
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-branding-fixture.py")))
LIBRARIES = "/Library/VirtualFolders"
ADD = LIBRARIES + "/Paths"
FOLDER = "/fixture-media/Archive, Second"
ORIGINAL = "/fixture-media/Original"
PEER = "/fixture-media/Peer"
NEXT = "/fixture-media/Third"
PRIMARY_ID = "fixture+movies"
PRIMARY_NAME = "Fixture Movies"


class LibraryFolders:
    events = []
    writes_to_paths = []
    rejected_paths = []
    libraries = [
        {"ItemId": PRIMARY_ID, "Name": PRIMARY_NAME, "CollectionType": "movies", "Locations": [ORIGINAL],
         "LibraryOptions": {"PathInfos": [{"Path": ORIGINAL}], "UnknownSettings": {"generation": 1}}},
        {"ItemId": "fixture-peer", "Name": "Fixture Movies Archive", "CollectionType": "movies", "Locations": [PEER],
         "LibraryOptions": {"PathInfos": [{"Path": PEER}], "UnknownSettings": {"generation": 2}}},
    ]

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        query = parse_qs(target.query)
        if path.startswith("/library-folder-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                if action == "state":
                    return self.reply({"events": self.events, "posts": self.writes_to_paths, "rejected": self.rejected_paths,
                                       "writes": self.writes, "libraries": self.libraries})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        inventory = LIBRARIES + ("/Query" if self.prefix else "")
        if path not in {inventory, "/Environment/Drives", "/Environment/DirectoryContents"}:
            return super().do_GET()
        with self.lock:
            if target.path != self.prefix + path or not self.is_admin() or self.revoked:
                self.rejected_paths.append("Unexpected scoped read " + path)
                return self.reply({}, 403)
            if path == inventory:
                if self.headers.get("Cache-Control") == "no-store":
                    self.events.append("inventory")
                return self.reply({"Items": self.libraries, "TotalRecordCount": len(self.libraries)} if self.prefix else self.libraries)
            if path == "/Environment/Drives":
                if query:
                    return self.reply({}, 400)
                return self.reply([{"Name": "Fixture Media", "Path": "/fixture-media", "Type": "Directory"}])
            expected = {"Path": "Path", "IncludeFiles": "IncludeFiles", "IncludeDirectories": "IncludeDirectories"} if self.prefix else {
                "Path": "path", "IncludeFiles": "includeFiles", "IncludeDirectories": "includeDirectories"
            }
            directory = query.get(expected["Path"], [""])[0]
            if query != {expected["Path"]: [directory], expected["IncludeFiles"]: ["false"], expected["IncludeDirectories"]: ["true"]}:
                self.rejected_paths.append("Unexpected folder listing parameters")
                return self.reply({}, 400)
            if directory == "/fixture-media":
                return self.reply([{"Name": display, "Path": selected, "Type": "Directory"} for display, selected in (
                    ("Archive, Second", FOLDER), ("Original", ORIGINAL), ("Third", NEXT))])
            return self.reply([])

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path not in {ADD, "/Environment/ValidatePath"}:
            return super().do_POST()
        with self.lock:
            if (target.path != self.prefix + path or not self.is_admin() or self.revoked
                    or self.headers.get_content_type() != "application/json"):
                self.rejected_paths.append("Unexpected scoped write " + path)
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            if path == "/Environment/ValidatePath":
                writable = "ValidateWriteable" if self.prefix else "ValidateWritable"
                candidate = body.get("Path")
                if target.query or body != {"Path": candidate, "IsFile": False, writable: False}:
                    self.rejected_paths.append("Wrong validation mode")
                    return self.reply({}, 400)
                self.events.append("validate:" + candidate)
                return self.reply({}, 204 if candidate in {FOLDER, ORIGINAL, NEXT} else 404)
            expected = {"Name": PRIMARY_NAME, "Id": PRIMARY_ID, "PathInfo": {"Path": FOLDER}} if self.prefix else {"Name": PRIMARY_NAME, "Path": FOLDER}
            if (parse_qs(target.query) != {"refreshLibrary": ["true"]} or body != expected
                    or self.headers.get("Cache-Control") != "no-store" or self.writes_to_paths):
                self.rejected_paths.append("Wrong scoped folder addition or replay")
                return self.reply({}, 403)
            self.events.append("post")
            self.writes_to_paths.append(body)
            original = self.libraries[0]
            original["Locations"] = sorted(original["Locations"] + [FOLDER])
            original["LibraryOptions"]["PathInfos"] = [{"Path": folder} for folder in original["Locations"]]
            return self.reply({}, 503)


class Emby(LibraryFolders, BASE["EmbyBrandingFixture"]):
    pass


class Jellyfin(LibraryFolders, BASE["JellyfinBrandingFixture"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    provider = parser.parse_args().provider
    handler = Emby if provider == "emby" else Jellyfin
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_FOLDER_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
