#!/usr/bin/env python3
"""Serve exact Emby subtitle language preferences on disposable loopback."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-subtitle-rules-fixture.py")))
SCANNING = BASE["SCANNING"]
FIELD = "SubtitleDownloadLanguages"
INITIAL = ["eng", "opaque", "ENG"]
CULTURES = [
    {"TwoLetterISOLanguageName": "en", "ThreeLetterISOLanguageName": "eng", "DisplayName": "English"},
    {"TwoLetterISOLanguageName": "fr", "ThreeLetterISOLanguageName": "fre", "DisplayName": "French", "Name": "fr"},
    {"ThreeLetterISOLanguageName": "FRE", "DisplayName": "French duplicate"},
    {"TwoLetterISOLanguageName": "fr", "DisplayName": "Two-letter fallback"},
]


class SubtitleLanguages:
    libraries = deepcopy(BASE["SubtitleRules"].libraries)
    options_writes = []
    options_rejected = []
    cultures = []
    retired = False

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path == "/Localization/Cultures":
            with self.lock:
                if (not self.prefix or target.path != self.prefix + path or target.query
                        or not self.is_admin() or self.revoked or self.headers.get("Cache-Control") != "no-store"):
                    self.options_rejected.append("Unexpected culture catalog request")
                    return self.reply({}, 403)
                self.cultures.append("retired" if self.retired else "offered")
                return self.reply(CULTURES[:1] if self.retired else CULTURES)
        if path.startswith("/library-subtitle-languages-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                if action == "state":
                    return self.reply({"catalogTypes": self.catalog_types, "cultures": self.cultures,
                                       "posts": self.options_writes, "rejected": self.options_rejected + self.rejected_paths,
                                       "otherWrites": self.writes + self.writes_to_paths, "libraries": self.libraries})
                if action == "retire-culture":
                    type(self).retired = True
                    return self.reply({})
                if action == "concurrent":
                    options = self.libraries[0]["LibraryOptions"]
                    options["SubtitleFetcherOrder"].append("fresh order")
                    options["DisabledSubtitleFetchers"].append("other")
                    options["FutureOptions"]["revision"] = 6
                    return self.reply({})
                return self.reply({}, 404)
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != SCANNING["CHANGE"]:
            return super().do_POST()
        with self.lock:
            if (not self.prefix or target.path != self.prefix + path or target.query or not self.is_admin()
                    or self.revoked or self.retired or self.options_writes
                    or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected subtitle language mutation or replay")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            expected = deepcopy(self.libraries[0]["LibraryOptions"])
            expected[FIELD] = ["opaque", "ENG", "fre"]
            if body != {"Id": SCANNING["SELECTED"], "LibraryOptions": expected}:
                self.options_rejected.append("Incorrect selected library or subtitle language codes")
                return self.reply({}, 422)
            self.libraries[0]["LibraryOptions"] = expected
            self.options_writes.append(body)
            return self.reply({}, 503)


class Emby(SubtitleLanguages, BASE["Emby"]):
    pass


class Jellyfin(SubtitleLanguages, BASE["Jellyfin"]):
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
            FIELD: list(INITIAL), "SaveSubtitlesWithMedia": True, "RequirePerfectSubtitleMatch": True,
            "SubtitleFetcherOrder": ["Open Subtitles", "legacy order"], "DisabledSubtitleFetchers": ["legacy"],
        })
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_SUBTITLE_LANGUAGES_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}",
              flush=True)
        server.serve_forever()
