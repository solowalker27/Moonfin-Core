#!/usr/bin/env python3
"""Serve a disposable existing-library chapter-image settings document on loopback."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-scanning-options-fixture.py")))
EXTRACT = "EnableChapterImageExtraction"
DURING_SCAN = "ExtractChapterImagesDuringLibraryScan"


class ChapterImages:
    libraries = deepcopy(BASE["LibraryScanning"].libraries)
    events = []
    options_writes = []
    options_rejected = []

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/library-chapter-images-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                selected = self.libraries[0]["LibraryOptions"]
                if action == "state":
                    return self.reply({"events": self.events, "posts": self.options_writes,
                                       "rejected": self.options_rejected + self.rejected_paths,
                                       "otherWrites": self.writes + self.writes_to_paths, "libraries": self.libraries})
                if action == "concurrent":
                    selected["PreferredMetadataLanguage"] = "fr"
                    selected["FutureOptions"]["revision"] = 2
                    selected["PathInfos"][0]["NetworkPath"] = "/fixtures/fresh"
                    selected["PathInfos"].append({"Path": "/new/chapter", "FutureFolderData": {"ordered": [2, 1]}})
                    self.libraries[0]["Locations"].append("/new/chapter")
                    return self.reply({})
                if action == "stale":
                    selected.pop(EXTRACT)
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != BASE["CHANGE"]:
            return super().do_POST()
        with self.lock:
            if (target.path != self.prefix + path or target.query or not self.is_admin() or self.revoked
                    or len(self.options_writes) >= 2 or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected chapter-image mutation or replay")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            expected = deepcopy(self.libraries[0]["LibraryOptions"])
            if not self.options_writes:
                expected[EXTRACT] = True
            else:
                expected[EXTRACT] = False
                expected[DURING_SCAN] = True
            if body != {"Id": BASE["SELECTED"], "LibraryOptions": expected}:
                self.options_rejected.append("Incorrect selected library or chapter-image options")
                return self.reply({}, 422)
            self.libraries[0]["LibraryOptions"] = expected
            self.events.append("post")
            self.options_writes.append(body)
            return self.reply({}, 503 if len(self.options_writes) == 1 else 204)


class Emby(ChapterImages, BASE["Emby"]):
    pass


class Jellyfin(ChapterImages, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    provider = parser.parse_args().provider
    handler = Emby if provider == "emby" else Jellyfin
    handler.libraries[1].update({"Name": "Fixture Music", "CollectionType": "music"})
    for library in handler.libraries:
        library["LibraryOptions"].update({EXTRACT: False, DURING_SCAN: False})
    options = handler.libraries[0]["LibraryOptions"]
    if provider == "emby":
        options.update({"SaveLocalThumbnailSets": True, "ThumbnailImagesIntervalSeconds": 17})
    else:
        options.update({"EnableTrickplayImageExtraction": True, "ExtractTrickplayImagesDuringLibraryScan": False,
                        "SaveTrickplayWithMedia": True})
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_CHAPTER_IMAGES_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
