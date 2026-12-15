#!/usr/bin/env python3
"""Serve a disposable existing-library scanning settings document on loopback."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-existing-library-folder-fixture.py")))
LIBRARIES = BASE["LIBRARIES"]
CHANGE = LIBRARIES + "/LibraryOptions"
SELECTED = BASE["PRIMARY_ID"]


class LibraryScanning:
    events = []
    options_writes = []
    options_rejected = []
    libraries = [
        {"ItemId": SELECTED, "Name": BASE["PRIMARY_NAME"], "CollectionType": "movies", "Locations": [BASE["ORIGINAL"]],
         "LibraryOptions": {"PathInfos": [{"Path": BASE["ORIGINAL"], "NetworkPath": "/fixtures/legacy"}],
                            "EnableRealtimeMonitor": False, "AutomaticRefreshIntervalDays": 17,
                            "PreferredMetadataLanguage": "en", "FutureOptions": {"revision": 1, "values": [None, False, "retained"]}}},
        {"ItemId": "fixture-peer", "Name": "Fixture Movies Archive", "CollectionType": "movies", "Locations": [BASE["PEER"]],
         "LibraryOptions": {"PathInfos": [{"Path": BASE["PEER"]}], "EnableRealtimeMonitor": True,
                            "AutomaticRefreshIntervalDays": 90, "FutureOptions": {"revision": 40, "values": ["peer"]}}},
    ]

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/library-scanning-options-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                selected = self.libraries[0]["LibraryOptions"]
                if action == "state":
                    return self.reply({"events": self.events, "posts": self.options_writes, "rejected": self.options_rejected + self.rejected_paths,
                                       "otherWrites": self.writes + self.writes_to_paths, "libraries": self.libraries})
                if action == "concurrent":
                    selected["PreferredMetadataLanguage"] = "fr"
                    selected["FutureOptions"]["revision"] = 2
                    selected["PathInfos"][0]["NetworkPath"] = "/fixtures/fresh"
                    selected["PathInfos"].append({"Path": "/new/nested", "FutureFolderData": {"ordered": [1, 2]}})
                    self.libraries[0]["Locations"].append("/new/nested")
                    return self.reply({})
                if action == "stale":
                    selected["AutomaticRefreshIntervalDays"] = 30
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        if path == LIBRARIES + ("/Query" if self.prefix else "") and self.headers.get("Cache-Control") == "no-store":
            with self.lock:
                if not self.is_admin() or self.revoked or target.query or target.path != self.prefix + path:
                    self.options_rejected.append("Unexpected scoped library settings inventory read")
                    return self.reply({}, 403)
                self.events.append("read")
                return self.reply({"Items": self.libraries, "TotalRecordCount": 2} if self.prefix else self.libraries)
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != CHANGE:
            return super().do_POST()
        with self.lock:
            if (target.path != self.prefix + CHANGE or target.query or not self.is_admin() or self.revoked or len(self.options_writes) >= 2
                    or self.headers.get("Cache-Control") != "no-store" or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected library options mutation or replay")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            previous = self.libraries[0]["LibraryOptions"]
            expected = deepcopy(previous)
            if not self.options_writes:
                expected["EnableRealtimeMonitor"] = not previous["EnableRealtimeMonitor"]
            else:
                expected["AutomaticRefreshIntervalDays"] = 60
            if body != {"Id": SELECTED, "LibraryOptions": expected}:
                self.options_rejected.append("Incorrect dirty-field merge, target or preservation of the latest options")
                return self.reply({}, 422)
            self.libraries[0]["LibraryOptions"] = expected
            self.events.append("post")
            self.options_writes.append(body)
            # The first save was accepted before its acknowledgement became unavailable.
            return self.reply({}, 503 if len(self.options_writes) == 1 else 204)


class Emby(LibraryScanning, BASE["Emby"]):
    pass


class Jellyfin(LibraryScanning, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    provider = parser.parse_args().provider
    handler = Emby if provider == "emby" else Jellyfin
    handler.libraries[0]["LibraryOptions"]["EnableRealtimeMonitor"] = provider == "emby"
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_SCANNING_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
