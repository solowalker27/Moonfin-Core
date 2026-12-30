#!/usr/bin/env python3
"""Verify signed iPad Agenda reminders with a disposable companion store and read-only catalog."""

import argparse
from datetime import timedelta
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import subprocess
from threading import Lock, Thread
from urllib.parse import parse_qs, unquote, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
AGENDA = runpy.run_path(str(NATIVE / "Integration/run-calendar-preferences-fixture.py"))
TEST = ("MoonfinNativeUITests/ReleaseCalendarPreferencesUITests/"
        "testIPadAgendaBellsScheduleAndCancelTheExactEpisodeAcrossLayouts")
VIEWERS = {"viewer": "fixture-calendar-token", "peer": "fixture-calendar-peer-token"}
REMINDERS = "/Moonfin/Calendar/Reminders"
REMINDER_KEY = "episode:860:2:1"
EXPECTED_BODY = {
    "kind": "episode", "title": "Tablet Upcoming Series", "subtitle": "Next Tablet Episode",
    "tvdbId": 860, "seasonNumber": 2, "episodeNumber": 1,
}


class IPadReminderFixture(AGENDA["Fixture"]):
    def log_message(self, *args):
        pass

    def owner(self):
        auth = self.headers.get("Authorization", "")
        return next((owner for owner, token in VIEWERS.items() if f'Token="{token}"' in auth), None)

    def reminders(self, path):
        owner = self.owner()
        method = self.command
        with self.server.lock:
            if owner is None or (method != "GET" and owner != "viewer"):
                self.server.events["unauthorized"] += 1
                return self.respond({}, 403)
            keys = self.server.events["viewers"][owner]
            if method == "GET" and path == REMINDERS:
                self.server.events["events"].append(dict(method=method, owner=owner, key=None, keys=list(keys), status=200))
                return self.respond({"Reminders": [{"Key": key} for key in keys]})
            key = None
            if method == "POST" and path == REMINDERS:
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
                if body == EXPECTED_BODY and REMINDER_KEY not in keys:
                    key = REMINDER_KEY
                    keys.append(key)
                    keys.sort()
            elif method == "DELETE" and unquote(path) == REMINDERS + "/" + REMINDER_KEY and REMINDER_KEY in keys:
                key = REMINDER_KEY
                keys.remove(key)
            if key is None:
                self.server.events["unexpectedWrites"] += 1
                return self.respond({}, 403)
            status = 204 if method == "DELETE" else 200
            self.server.events["events"].append(dict(method=method, owner=owner, key=key, keys=list(keys), status=status))
            return self.respond({}, status)

    def do_GET(self):
        request = urlsplit(self.path)
        path = request.path
        if path == "/fixture/ipad-agenda-reminders":
            if self.headers.get("X-Moonfin-Fixture-Key") != "ipad-agenda-exact-reminders":
                return self.respond({}, 403)
            return self.respond(self.server.state())
        if path == REMINDERS:
            return self.reminders(path)
        if path.endswith("/PlaybackInfo") or path.startswith("/Sessions/Playing"):
            with self.server.lock:
                self.server.events["playback"] += 1
            return self.respond({}, 403)
        if path == "/Moonfin/Ping" and self.owner() == "viewer":
            return self.respond({"installed": True, "settingsSyncEnabled": True, "calendarAvailable": True,
                                 "seerrEnabled": False, "calendarReminders": True})
        if path in {"/Moonfin/Seerr/Sonarr/Calendar", "/Moonfin/Seerr/Radarr/Calendar"}:
            query = parse_qs(request.query)
            if self.owner() != "viewer" or set(query) != {"start", "end"}:
                with self.server.lock:
                    self.server.events["unauthorized"] += 1
                return self.respond({}, 403)
            source = path.split("/")[-2].lower()
            with self.server.lock:
                self.server.events["reads"][source] += 1
                self.server.bounds.add((query["start"][0], query["end"][0]))
            day = AGENDA["MONTH"]
            if source == "radarr":
                return self.respond([{"id": 451, "tmdbId": 451, "title": "Today Tablet Film",
                                      "inCinemas": day.isoformat(), "moonfinLibraryIds": ["films"]}])
            episodes = self.agenda_episodes()
            ready = dict(episodes[0], id=505, title="Playable Tablet Episode", moonfinEpisodeId="ready-calendar-505",
                         series={"title": "Already Playable Tablet Series", "tvdbId": 871}, airDate=day.isoformat())
            unkeyed = dict(episodes[0], id=506, title="Unkeyed Tablet Episode", series={"title": "Unkeyed Tablet Series"},
                           airDate=(day + timedelta(days=1)).isoformat())
            return self.respond(episodes + [ready, unkeyed])
        if path == "/Users/viewer/Views" and self.owner() == "viewer":
            choices = AGENDA["CALENDAR_LIBRARIES"][:-1]
            return self.respond({"Items": choices, "TotalRecordCount": len(choices)})
        return super().do_GET()

    def do_POST(self):
        if self.path == "/Users/AuthenticateByName":
            return super().do_POST()
        if self.path == REMINDERS:
            return self.reminders(self.path)
        with self.server.lock:
            if self.path.endswith("/PlaybackInfo") or self.path.startswith("/Sessions/Playing"):
                self.server.events["playback"] += 1
            else:
                self.server.events["unexpectedWrites"] += 1
        return self.respond({}, 403)

    def do_DELETE(self):
        if self.path.startswith(REMINDERS + "/"):
            return self.reminders(self.path)
        with self.server.lock:
            self.server.events["unexpectedWrites"] += 1
        return self.respond({}, 403)


def run(args):
    with ThreadingHTTPServer(("127.0.0.1", 0), IPadReminderFixture) as relay:
        relay.lock = Lock()
        relay.bounds = set()
        relay.events = dict(events=[], viewers={"viewer": ["movie:451"], "peer": [REMINDER_KEY, "movie:912"]},
                            reads=dict(sonarr=0, radarr=0), unauthorized=0, unexpectedWrites=0, playback=0)

        def state():
            with relay.lock:
                return json.loads(json.dumps(relay.events | dict(bounds=sorted(relay.bounds))))

        relay.state = state
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        env = dict(os.environ, TEST_RUNNER_MOONFIN_CALENDAR_IPAD_AGENDA_REMINDERS_URL=f"http://127.0.0.1:{relay.server_port}")
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNative",
                "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data), "-jobs", "3",
                "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + TEST, "-resultBundlePath", str(args.result_bundle),
            ], env=env, check=True)
        finally:
            relay.shutdown()
            thread.join()
            final = state()
            args.receipt.write_text(json.dumps(final, indent=2) + "\n")

    results = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                  "--path", str(args.result_bundle)]))
    assert (results["passedTests"], results["failedTests"], results["skippedTests"]) == (1, 0, 0)
    assert final["reads"] == dict(sonarr=1, radarr=1) and len(final["bounds"]) == 1
    assert final["unauthorized"] == final["unexpectedWrites"] == final["playback"] == 0
    owner_events = [event for event in final["events"] if event["owner"] == "viewer"]
    for method, expected in [("POST", ["episode:860:2:1", "movie:451"]), ("DELETE", ["movie:451"])]:
        indexes = [index for index, event in enumerate(owner_events) if event["method"] == method]
        assert len(indexes) == 1
        index = indexes[0]
        assert owner_events[index]["key"] == REMINDER_KEY
        assert owner_events[index - 1]["method"] == owner_events[index + 1]["method"] == "GET"
        assert owner_events[index + 1]["keys"] == expected


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a new signed result bundle.")
    run(args)


if __name__ == "__main__":
    main()
