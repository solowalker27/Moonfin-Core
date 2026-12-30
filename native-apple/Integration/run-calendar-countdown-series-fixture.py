#!/usr/bin/env python3
"""Verify signed iPhone Countdown Series navigation on the authorized companion contract."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import subprocess
from threading import Lock, Thread
from urllib.parse import parse_qs, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
CALENDAR = runpy.run_path(str(NATIVE / "Integration/run-calendar-countdown-fixture.py"))
TEST = ("MoonfinNativeUITests/ReleaseCalendarCountdownUITests/"
        "testCountdownFeaturedEpisodeOpensOnlyTheExactAuthorizedSeries")
CONTROL = "/fixture/countdown-series/"
PARENT_PATH = "/Users/viewer/Items/"
PARENTS = {
    "countdown-series": (200, {"Id": "countdown-series", "Type": "Series",
                               "Name": "Authorized Countdown Series", "Overview": "Exact authorized Countdown Series synopsis"}),
    "countdown-denied": (403, {}),
    "countdown-wrong-kind": (200, {"Id": "countdown-wrong-kind", "Type": "Movie", "Name": "Wrong Countdown parent decoy"}),
}


def episode(entry_id, name, overview, parent, days=1):
    return {"id": entry_id, "series": {"title": name, "tvdbId": 7000 + entry_id},
            "title": name + " subtitle", "overview": overview, "seasonNumber": 2, "episodeNumber": 3,
            "airDateUtc": CALENDAR["airing"](days), "moonfinItemId": parent}


PHASES = {
    "authorized": [
        episode(81, "Upcoming Countdown Episode", "Calendar release synopsis for the exact upcoming episode", "countdown-series"),
        episode(84, "Another This Week Episode", "A separate calendar row", "countdown-other", days=3),
    ],
    "denied": [episode(82, "Restricted Countdown Episode", "A restricted parent", "countdown-denied")],
    "wrong-kind": [episode(83, "Wrong Kind Countdown Episode", "A mismatched parent", "countdown-wrong-kind")],
    "movie": [],
}


class CountdownSeriesFixture(CALENDAR["Fixture"]):
    def log_message(self, *args):
        pass

    def viewer(self):
        return self.reminder_owner() == "viewer"

    def do_GET(self):
        request = urlsplit(self.path)
        path = request.path
        if path == CONTROL + "state":
            if self.headers.get("X-Moonfin-Fixture-Key") != "countdown-series-contract":
                return self.send({}, 403)
            return self.send(self.server.state())
        if path.endswith("/PlaybackInfo") or path.startswith("/Sessions/Playing"):
            with self.server.lock:
                self.server.events["playback"] += 1
            return self.send({}, 403)
        if path in {"/Moonfin/Seerr/Sonarr/Calendar", "/Moonfin/Seerr/Radarr/Calendar"}:
            query = parse_qs(request.query)
            if (not self.viewer() or set(query) - {"unmonitored"} != {"start", "end"}
                    or query.get("unmonitored", ["true"]) != ["true"]):
                with self.server.lock:
                    self.server.events["unscopedReads"] += 1
                return self.send({}, 403)
            source = path.split("/")[-2].lower()
            bounds = f"{query['start'][0]}..{query['end'][0]}"
            with self.server.lock:
                self.server.events["windows"][source] += 1
                if "unmonitored" in query:
                    self.server.events["unmonitored"][source] += 1
                seen = self.server.events["bounds"][source]
                if bounds not in seen:
                    seen.append(bounds)
                phase = self.server.phase
            if source == "sonarr":
                return self.send(PHASES[phase])
            if phase == "movie":
                return self.send([{"id": 85, "tmdbId": 85, "title": "Featured Countdown Movie",
                                   "digitalRelease": CALENDAR["airing"](1)}])
            return self.send([])
        candidate = path.rsplit("/", 1)[-1]
        if candidate in PARENTS or candidate == "countdown-other":
            if (not self.viewer() or path != PARENT_PATH + candidate or candidate not in PARENTS
                    or set(parse_qs(request.query)) != {"Fields"}):
                with self.server.lock:
                    self.server.events["unscopedReads"] += 1
                return self.send({}, 403)
            status, item = PARENTS[candidate]
            with self.server.lock:
                self.server.events["parents"].append(dict(id=candidate, status=status, authorized=True))
            return self.send(item, status)
        if path == "/Shows/countdown-series/Seasons" and self.viewer():
            return self.send({"Items": [], "TotalRecordCount": 0})
        return super().do_GET()

    def do_POST(self):
        if self.path.startswith(CONTROL):
            phase = self.path.removeprefix(CONTROL)
            if self.headers.get("X-Moonfin-Fixture-Key") != "countdown-series-contract" or phase not in PHASES:
                return self.send({}, 403)
            with self.server.lock:
                self.server.phase = phase
            return self.send(self.server.state())
        if self.path == "/Users/AuthenticateByName":
            return super().do_POST()
        if self.path.endswith("/PlaybackInfo") or self.path.startswith("/Sessions/Playing"):
            with self.server.lock:
                self.server.events["playback"] += 1
            return self.send({}, 403)
        with self.server.lock:
            self.server.events["writes"] += 1
        return self.send({}, 403)

    def do_DELETE(self):
        with self.server.lock:
            self.server.events["writes"] += 1
        return self.send({}, 403)


def run(args):
    with ThreadingHTTPServer(("127.0.0.1", 0), CountdownSeriesFixture) as relay:
        relay.lock = Lock()
        relay.phase = "authorized"
        relay.events = dict(parents=[], windows=dict(sonarr=0, radarr=0), bounds=dict(sonarr=[], radarr=[]),
                            unmonitored=dict(sonarr=0, radarr=0), unscopedReads=0, writes=0, playback=0)

        def state():
            with relay.lock:
                return json.loads(json.dumps(relay.events))

        relay.state = state
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        env = dict(os.environ, TEST_RUNNER_MOONFIN_CALENDAR_COUNTDOWN_SERIES_FIXTURE_URL=f"http://127.0.0.1:{relay.server_port}")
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
    assert final["windows"]["sonarr"] == final["windows"]["radarr"] >= 4
    assert final["unmonitored"] == dict(sonarr=2, radarr=2)
    assert final["bounds"]["sonarr"] == final["bounds"]["radarr"] and len(final["bounds"]["sonarr"]) == 1
    assert [entry["id"] for entry in final["parents"][-2:]] == ["countdown-denied", "countdown-wrong-kind"]
    assert final["unscopedReads"] == final["writes"] == final["playback"] == 0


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
