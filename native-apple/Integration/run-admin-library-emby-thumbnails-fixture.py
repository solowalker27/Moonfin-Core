#!/usr/bin/env python3
"""Serve an isolated Emby preview-thumbnail configuration and capture exact writes."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-chapter-images-fixture.py")))
INTERVAL = "ThumbnailImagesIntervalSeconds"
WITH_MEDIA = "SaveLocalThumbnailSets"


class PreviewThumbnails:
    libraries = deepcopy(BASE["ChapterImages"].libraries)
    events = []
    options_writes = []
    options_rejected = []

    def do_GET(self):
        path = urlsplit(self.path).path.removeprefix(self.prefix)
        if path.startswith("/library-emby-thumbnails-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                selected = self.libraries[0]["LibraryOptions"]
                if action == "state":
                    return self.reply({"events": self.events, "posts": self.options_writes,
                                       "rejected": self.options_rejected + self.rejected_paths,
                                       "otherWrites": self.writes + self.writes_to_paths, "libraries": self.libraries})
                if action == "concurrent":
                    selected[BASE["EXTRACT"]] = True
                    selected["PreferredMetadataLanguage"] = "fr"
                    selected["FutureOptions"]["revision"] = 2
                    selected["PathInfos"][0]["NetworkPath"] = "/fixtures/fresh"
                    selected["PathInfos"].append({"Path": "/new/thumbnails", "FutureFolderData": {"ordered": [2, 1]}})
                    self.libraries[0]["Locations"].append("/new/thumbnails")
                    return self.reply({})
                if action == "stale":
                    selected[INTERVAL] = 23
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
            if (not self.prefix or target.path != self.prefix + path or target.query or not self.is_admin() or self.revoked
                    or len(self.options_writes) >= 3 or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected thumbnail mutation or replay")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            previous = self.libraries[0]["LibraryOptions"]
            expected = deepcopy(previous)
            change = ({WITH_MEDIA: True}, {INTERVAL: 10}, {INTERVAL: -1})[len(self.options_writes)]
            expected.update(change)
            sent = body.get("LibraryOptions", {})
            if (body != {"Id": BASE["BASE"]["SELECTED"], "LibraryOptions": expected}
                    or type(sent.get(INTERVAL)) is not int or type(sent.get(WITH_MEDIA)) is not bool):
                self.options_rejected.append("Incorrect selected library, thumbnail values, or JSON field types")
                return self.reply({}, 422)
            self.libraries[0]["LibraryOptions"] = expected
            self.events.append("post")
            self.options_writes.append(body)
            return self.reply({}, 503 if len(self.options_writes) == 1 else 204)


class Emby(PreviewThumbnails, BASE["Emby"]):
    pass


class Jellyfin(PreviewThumbnails, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    provider = parser.parse_args().provider
    handler = Emby if provider == "emby" else Jellyfin
    handler.libraries[1].update({"Name": "Fixture Music", "CollectionType": "music"})
    for library in handler.libraries:
        library["LibraryOptions"].update({BASE["EXTRACT"]: False, BASE["DURING_SCAN"]: False, INTERVAL: 17, WITH_MEDIA: False})
    if provider == "jellyfin":
        handler.libraries[0]["LibraryOptions"]["EnableTrickplayImageExtraction"] = True
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_EMBY_THUMBNAILS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}", flush=True)
        server.serve_forever()
