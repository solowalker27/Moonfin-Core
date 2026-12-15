#!/usr/bin/env python3
"""Serve an advertised subtitle matching rules contract on disposable loopback."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-library-subtitle-storage-fixture.py")))
SCANNING = BASE["BASE"]
CATALOG = "/Libraries/AvailableOptions"
PERFECT = "RequirePerfectSubtitleMatch"
FORCED = "ForcedSubtitlesOnly"


class SubtitleRules:
    libraries = deepcopy(BASE["SubtitleStorage"].libraries)
    catalog_types = []
    options_writes = []
    options_rejected = []
    withdraw = False

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path == CATALOG:
            with self.lock:
                query = parse_qs(target.query)
                types = query.get("LibraryContentType", [])
                if (not self.prefix or target.path != self.prefix + CATALOG or not self.is_admin() or self.revoked
                        or self.headers.get("Cache-Control") != "no-store" or set(query) != {"IsNewLibrary", "LibraryContentType"}
                        or query.get("IsNewLibrary") != ["false"] or types not in (["mixed"], ["musicvideos"])):
                    self.options_rejected.append("Unexpected subtitle fetcher catalog request")
                    return self.reply({}, 403)
                kind = types[0]
                self.catalog_types.append(kind)
                fetchers = [] if self.withdraw or kind != "mixed" else [
                    {"Name": "Open Subtitles", "DefaultEnabled": True, "Features": ["RequiredSetup"]},
                ]
                return self.reply({"SubtitleFetchers": fetchers})
        if path.startswith("/library-subtitle-rules-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                required = self.libraries[0]["LibraryOptions"]
                if action == "state":
                    return self.reply({"catalogTypes": self.catalog_types, "posts": self.options_writes,
                                       "rejected": self.options_rejected + self.rejected_paths,
                                       "otherWrites": self.writes + self.writes_to_paths,
                                       "libraries": self.libraries})
                if action == "withdraw":
                    type(self).withdraw = True
                    return self.reply({})
                if action == "concurrent":
                    required["SubtitleDownloadLanguages"].append("deu")
                    required["FutureOptions"]["revision"] = 4
                    return self.reply({})
                return self.reply({}, 404)
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != SCANNING["CHANGE"]:
            return super().do_POST()
        with self.lock:
            if (not self.prefix or self.withdraw or target.path != self.prefix + path or target.query
                    or not self.is_admin() or self.revoked or self.options_writes
                    or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get_content_type() != "application/json"):
                self.options_rejected.append("Unexpected subtitle rule mutation or replay")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            expected = deepcopy(self.libraries[0]["LibraryOptions"])
            expected.update({PERFECT: False, FORCED: True})
            if body != {"Id": SCANNING["SELECTED"], "LibraryOptions": expected}:
                self.options_rejected.append("Incorrect selected library or matching rules")
                return self.reply({}, 422)
            self.libraries[0]["LibraryOptions"] = expected
            self.options_writes.append(body)
            return self.reply({}, 503)


class Emby(SubtitleRules, BASE["Emby"]):
    pass


class Jellyfin(SubtitleRules, BASE["Jellyfin"]):
    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=["emby", "jellyfin"], required=True)
    provider = parser.parse_args().provider
    handler = Emby if provider == "emby" else Jellyfin
    handler.libraries[0].update({"Name": "Fixture Mixed", "CollectionType": "mixed"})
    handler.libraries[1].update({"Name": "Fixture Music Videos", "CollectionType": "musicvideos"})
    for library in handler.libraries:
        library["LibraryOptions"].update({
            PERFECT: True, FORCED: False,
            "SkipSubtitlesIfAudioTrackMatches": False, "SkipSubtitlesIfEmbeddedSubtitlesPresent": False,
            "SaveSubtitlesWithMedia": True, "SubtitleDownloadLanguages": ["eng", "legacy"],
            "SubtitleFetcherOrder": ["Open Subtitles", "Legacy"], "DisabledSubtitleFetchers": ["Legacy"],
        })
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_SUBTITLE_RULES_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{handler.prefix}",
              flush=True)
        server.serve_forever()
