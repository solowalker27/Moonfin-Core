#!/usr/bin/env python3
"""Serve existing-library subtitle settings on a disposable loopback server."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-scanning-options-fixture.py")))
STORAGE = "SaveSubtitlesWithMedia"


class SubtitleStorage:
    libraries = deepcopy(BASE["LibraryScanning"].libraries)
    options_writes = []
    options_rejected = []

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        inventory = BASE["LIBRARIES"] + ("/Query" if self.prefix else "")
        if path == inventory:
            with self.lock:
                if target.path != self.prefix + inventory or target.query or not self.is_admin() or self.revoked:
                    return self.reply({}, 403)
                self.events.append("read")
                return self.reply({"Items": self.libraries, "TotalRecordCount": len(self.libraries)}
                                  if self.prefix else self.libraries)
        if not path.startswith("/library-subtitle-storage-fixture/"):
            return super().do_GET()
        with self.lock:
            selected = self.libraries[0]["LibraryOptions"]
            action = path.rsplit("/", 1)[-1]
            if action == "state":
                return self.reply({"events": self.events, "posts": self.options_writes,
                                   "rejected": self.options_rejected + self.rejected_paths,
                                   "otherWrites": self.writes + self.writes_to_paths,
                                   "libraries": self.libraries})
            if action == "concurrent":
                selected["SubtitleDownloadLanguages"].append("deu")
                selected["FutureOptions"]["revision"] = 3
                selected["PathInfos"][0]["NetworkPath"] = "/fixtures/subtitles"
                return self.reply({})
            if action == "stale":
                selected[STORAGE] = "legacy"
                return self.reply({})
            if action == "restore":
                selected[STORAGE] = True
                return self.reply({})
            if action == "revoke":
                type(self).revoked = True
                return self.reply({})
            return self.reply({}, 404)

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != BASE["CHANGE"]:
            return super().do_POST()
        with self.lock:
            if (target.path != self.prefix + path or target.query or not self.is_admin() or self.revoked
                    or self.options_writes or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected subtitle storage mutation or replay")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            expected = deepcopy(self.libraries[0]["LibraryOptions"])
            expected[STORAGE] = True
            if body != {"Id": BASE["SELECTED"], "LibraryOptions": expected}:
                self.options_rejected.append("Incorrect selected library or subtitle storage options")
                return self.reply({}, 422)
            self.libraries[0]["LibraryOptions"] = expected
            self.events.append("post")
            self.options_writes.append(body)
            return self.reply({}, 503)


class Emby(SubtitleStorage, BASE["Emby"]):
    pass


class Jellyfin(SubtitleStorage, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    provider = parser.parse_args().provider
    handler = Emby if provider == "emby" else Jellyfin
    handler.libraries[1].update({"Name": "Fixture Music", "CollectionType": "music"})
    handler.libraries[1]["LibraryOptions"][STORAGE] = False
    handler.libraries.append({
        "ItemId": "tv-no-storage", "Name": "Fixture TV Shows", "CollectionType": "tvshows",
        "Locations": ["/fixture-media/TV"],
        "LibraryOptions": {"PathInfos": [{"Path": "/fixture-media/TV"}], "EnableRealtimeMonitor": False},
    })
    options = handler.libraries[0]["LibraryOptions"]
    options.update({STORAGE: False, "SubtitleDownloadLanguages": ["eng", "opaque"],
                    "RequirePerfectSubtitleMatch": True, "SkipSubtitlesIfAudioTrackMatches": False,
                    "SkipSubtitlesIfEmbeddedSubtitlesPresent": True, "DisabledSubtitleFetchers": ["Legacy"],
                    "SubtitleFetcherOrder": ["Open Subtitles", "Legacy"]})
    if provider == "emby":
        options.update({"ForcedSubtitlesOnly": True, "ThumbnailImagesIntervalSeconds": 17})
    else:
        options.update({"AllowEmbeddedSubtitles": "AllowImage", "EnableTrickplayImageExtraction": True})
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_SUBTITLE_STORAGE_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}",
              flush=True)
        server.serve_forever()
