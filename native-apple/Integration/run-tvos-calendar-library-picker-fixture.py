#!/usr/bin/env python3
"""Check saved Siri Calendar library filtering against an authorized companion contract."""

import argparse
from datetime import date
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import subprocess
from threading import Lock, Thread
from urllib.parse import parse_qs, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
PREFERENCES = runpy.run_path(str(NATIVE / "Integration/run-calendar-preferences-fixture.py"))
SEED = "MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVJellyfinCalendarAgendaViewer"
UI = ("MoonfinNativeTVUITests/ReleaseCalendarCountdownUITests/"
      "testSiriRemoteCalendarLibrariesPersistAcrossLayoutsAndReopening")
CATALOG_PATH = "/Users/viewer/Views"
CALENDARS = {"/Moonfin/Seerr/Sonarr/Calendar", "/Moonfin/Seerr/Radarr/Calendar"}
AUTH = 'Token="fixture-calendar-token"'
TODAY = date.today().isoformat()
LIBRARIES = PREFERENCES["CALENDAR_LIBRARIES"]
SERIES = {"id": 603, "title": "Exact Series Episode", "overview": "This episode belongs to the authorized Shows library.",
          "seasonNumber": 2, "episodeNumber": 1, "airDate": TODAY,
          "series": {"title": "Authorized Calendar Series", "tvdbId": 809}, "moonfinLibraryIds": ["shows"]}
FILMS = [
    {"id": 601, "title": "Other Authorized Calendar Film", "digitalRelease": TODAY, "moonfinLibraryIds": ["films"]},
    {"id": 602, "title": "Unassigned Calendar Film", "digitalRelease": TODAY},
]


class Fixture(PREFERENCES["Fixture"]):
    def log_message(self, *args):
        pass

    def record(self, method, url, **fields):
        with self.server.lock:
            self.server.events.append(dict(method=method, path=url.path,
                                           authorized=AUTH in self.headers.get("Authorization", ""), **fields))

    def do_POST(self):
        url = urlsplit(self.path)
        self.record("POST", url)
        super().do_POST()

    def do_DELETE(self):
        self.record("DELETE", urlsplit(self.path))
        self.respond({}, 403)

    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == CATALOG_PATH:
            include_hidden = parse_qs(url.query).get("IncludeHidden") == ["true"]
            libraries = LIBRARIES if include_hidden else LIBRARIES[:-1]
            self.record("GET", url, includeHidden=include_hidden, supplied=[item["Id"] for item in libraries])
            if AUTH not in self.headers.get("Authorization", ""):
                return self.respond({}, 401)
            return self.respond({"Items": libraries, "TotalRecordCount": len(libraries)})
        if url.path in CALENDARS:
            query = parse_qs(url.query)
            self.record("GET", url, query=query)
            if AUTH not in self.headers.get("Authorization", ""):
                return self.respond({}, 401)
            if set(query) != {"start", "end"} or not query["start"][0] <= TODAY <= query["end"][0]:
                return self.respond({}, 400)
            return self.respond([SERIES] if "Sonarr" in url.path else FILMS)
        if url.path.endswith("/PlaybackInfo") or url.path.startswith("/Sessions/Playing"):
            self.record("GET", url)
            return self.respond({}, 403)
        return super().do_GET()


def run(args):
    selectors = [UI] if args.resume_port else [SEED, UI]
    with ThreadingHTTPServer(("127.0.0.1", args.resume_port or 0), Fixture) as relay:
        relay.lock = Lock()
        relay.events = []
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        env = dict(os.environ, TEST_RUNNER_MOONFIN_CALENDAR_AGENDA_FIXTURE_URL=f"http://127.0.0.1:{relay.server_port}",
                   TEST_RUNNER_MOONFIN_TV_CALENDAR_LIBRARIES="1")
        if args.resume_port:
            env["TEST_RUNNER_MOONFIN_TV_CALENDAR_LIBRARIES_RESUME"] = "1"
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNativeTV",
                "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data), "-jobs", "3",
                "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *["-only-testing:" + selector for selector in selectors], "-resultBundlePath", str(args.result_bundle),
            ], env=env, check=True)
        finally:
            relay.shutdown()
            thread.join()
            args.receipt.write_text(json.dumps(relay.events, indent=2) + "\n")

    result = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                 "--path", str(args.result_bundle)]))
    assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (len(selectors), 0, 0)
    views = [entry for entry in relay.events if entry["path"] == CATALOG_PATH]
    assert views and all(entry["authorized"] for entry in views)
    assert any(entry.get("includeHidden") and entry["supplied"] == ["films", "shows", "mixed", "music", "archive"]
               for entry in views)
    calendar = [entry for entry in relay.events if entry["path"] in CALENDARS]
    assert {entry["path"] for entry in calendar} == CALENDARS
    assert all(entry["authorized"] and set(entry["query"]) == {"start", "end"} for entry in calendar)
    assert all(entry["method"] == "GET" or entry["path"] == "/Users/AuthenticateByName" for entry in relay.events)
    assert not any(entry["path"].endswith("/PlaybackInfo") or entry["path"].startswith("/Sessions/Playing")
                   for entry in relay.events)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", required=True, type=Path)
    parser.add_argument("--result-bundle", required=True, type=Path)
    parser.add_argument("--receipt", required=True, type=Path)
    parser.add_argument("--resume-port", type=int, help="Continue with the existing simulator selection on its exact fixture port.")
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a new signed result bundle.")
    run(args)


if __name__ == "__main__":
    main()
