#!/usr/bin/env python3
"""Serve exact Emby subtitle downloader selections on disposable loopback."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-subtitle-rules-fixture.py")))
SCANNING = BASE["SCANNING"]
FIELD = "DisabledSubtitleFetchers"
FETCHER = "Open Subtitles"
LEGACY = ["legacy", "open subtitles", "legacy", "tail"]


class SubtitleFetchers:
    libraries = deepcopy(BASE["SubtitleRules"].libraries)
    options_writes = []
    options_rejected = []

    def do_GET(self):
        path = urlsplit(self.path).path.removeprefix(self.prefix)
        if path == "/library-subtitle-fetchers-fixture/concurrent":
            with self.lock:
                options = self.libraries[0]["LibraryOptions"]
                options["SubtitleDownloadLanguages"].append("fre")
                options["SubtitleFetcherOrder"].append("fresh order")
                options["FutureOptions"]["revision"] = 5
                return self.reply({})
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != SCANNING["CHANGE"]:
            return super().do_POST()
        with self.lock:
            if (not self.prefix or target.path != self.prefix + path or target.query or not self.is_admin()
                    or self.revoked or self.withdraw or len(self.options_writes) >= 2
                    or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected subtitle downloader mutation or replay")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            expected = deepcopy(self.libraries[0]["LibraryOptions"])
            expected[FIELD] = LEGACY if not self.options_writes else [*LEGACY, FETCHER]
            if body != {"Id": SCANNING["SELECTED"], "LibraryOptions": expected}:
                self.options_rejected.append("Incorrect selected library or exact disabled downloader list")
                return self.reply({}, 422)
            self.libraries[0]["LibraryOptions"] = expected
            self.options_writes.append(body)
            return self.reply({}, 503 if len(self.options_writes) == 1 else 204)


class Emby(SubtitleFetchers, BASE["Emby"]):
    pass


class Jellyfin(SubtitleFetchers, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    provider = parser.parse_args().provider
    handler = Emby if provider == "emby" else Jellyfin
    handler.libraries[0].update({"Name": "Fixture Mixed", "CollectionType": "mixed"})
    handler.libraries[1].update({"Name": "Fixture Music Videos", "CollectionType": "musicvideos"})
    for row in handler.libraries:
        row["LibraryOptions"].update({
            FIELD: [*LEGACY[:2], FETCHER, *LEGACY[2:]],
            "SubtitleFetcherOrder": ["legacy order", FETCHER, "tail order"],
            "SubtitleDownloadLanguages": ["eng", "legacy", "ENG"],
            "SaveSubtitlesWithMedia": True,
            "RequirePerfectSubtitleMatch": True,
        })
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_SUBTITLE_FETCHERS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}",
              flush=True)
        server.serve_forever()
