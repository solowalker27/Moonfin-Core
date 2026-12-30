#!/usr/bin/env python3
"""Verify the signed iPhone or Apple TV Requests sort in an authenticated companion contract."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import subprocess
from threading import Event, Lock, Thread
from urllib.parse import urlsplit

NATIVE = Path(__file__).resolve().parents[1]
COMMON = runpy.run_path(str(NATIVE / "Integration/run-seerr-request-management-fixture.py"))
ROOT = COMMON["ROOT"]
OWNER = COMMON["ACCOUNTS"]["viewer"]
PEER = COMMON["OTHER"]
UI_TEST = ("MoonfinNativeUITests/SeerrRequestManagementUITests/"
           "testOwnedRequestsSortAndIgnoreLatePaginationFromThePreviousOrder")
UNIT_TEST = ("MoonfinNativeTests/SeerrRequestManagementTests/"
             "testOwnedLastModifiedRequestsKeepTheSelectedStatusAndRawOffset")
TV_TEST = ("MoonfinNativeTVUITests/SeerrRecentDiscoveryUITests/"
           "testSiriRequestsSortKeepsPendingPagingAndReturnsToTheExactRow")
TV_SEED = ("MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/"
           "testSeedAppleTVJellyfinSeerrRequestSortViewer")


def title(entry_id, name, created, changed, status=1, requester=OWNER):
    return {
        "id": entry_id, "type": "movie", "status": status, "requestedBy": requester,
        "createdAt": f"2026-10-{created:02}T12:00:00Z", "updatedAt": f"2026-11-{changed:02}T12:00:00Z",
        "media": {"tmdbId": entry_id + 1000, "title": name, "status": 2 if status == 1 else 3},
    }


ENTRIES = [
    title(601, "Crossed Request One", 6, 1),
    title(602, "Crossed Request Two", 4, 2),
    title(603, "Crossed Request Three", 3, 3),
    title(604, "Crossed Request Four", 2, 4),
    title(605, "Crossed Request Five", 1, 5),
    title(606, "Approved Interleaved Request", 5, 7, status=2),
    title(699, "Peer Private Request", 7, 9, requester=PEER),
]


class SortFixture(COMMON["Fixture"]):
    def log_message(self, *args):
        pass

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/fixture/request-sort/state" and self.account() == "viewer":
            return self.send(self.server.state())
        if path.endswith("/PlaybackInfo") or path.startswith("/Sessions/Playing"):
            with self.server.lock:
                self.server.events["playback"] += 1
            return self.send({}, 403)
        if path.startswith(ROOT + "/request/"):
            identifier = path.rsplit("/", 1)[-1]
            entry = next((entry for entry in ENTRIES if str(entry["id"]) == identifier), None)
            if entry and entry["requestedBy"] == OWNER and self.account() == "viewer":
                return self.send(entry)
            return self.send({}, 404)
        if path.startswith(ROOT + "/movie/"):
            identifier = path.rsplit("/", 1)[-1]
            entry = next((entry for entry in ENTRIES if str(entry["media"]["tmdbId"]) == identifier), None)
            if entry and self.account() == "viewer":
                if entry["requestedBy"] != OWNER:
                    with self.server.lock:
                        self.server.events["peerTitleReads"] += 1
                    return self.send({}, 403)
                return self.send({"id": entry["media"]["tmdbId"], "mediaType": "movie", "title": entry["media"]["title"]})
        return super().do_GET()

    def do_POST(self):
        if self.path == "/fixture/request-sort/release" and self.account() == "viewer":
            self.server.release.set()
            return self.send(self.server.state())
        return super().do_POST()

    def mutate(self, path):
        with self.server.lock:
            if path.endswith("/PlaybackInfo") or path.startswith("/Sessions/Playing"):
                self.server.events["playback"] += 1
            else:
                self.server.events["writes"] += 1
        return self.send({}, 403)

    def requests(self, account, query):
        if "sort" not in query:
            # Discover's separate Recently Requested summary has no explicit sort.
            return self.send({"pageInfo": {"results": 0}, "results": []})
        scope = query.get("requestedBy")
        if account != "viewer" or scope != [str(OWNER["id"])]:
            with self.server.lock:
                self.server.events["unauthorized"] += 1
            return self.send({}, 403)
        order = query["sort"][0]
        status = query.get("filter", ["all"])[0]
        if query.get("take") != ["25"] or order not in {"added", "modified"} or status not in {"all", "pending"}:
            return self.send({}, 422)
        skip = int(query.get("skip", ["0"])[0])
        candidates = [entry for entry in ENTRIES if entry["requestedBy"] == OWNER and (status == "all" or entry["status"] == 1)]
        candidates.sort(key=lambda entry: entry["createdAt" if order == "added" else "updatedAt"], reverse=True)
        with self.server.lock:
            self.server.events["queries"].append(dict(sort=order, filter=status, skip=skip, requester=OWNER["id"]))
        waiting = order == "added" and status == "pending" and skip == 2
        if waiting:
            self.server.held.set()
            if not self.server.release.wait(timeout=35):
                self.server.settled.set()
                return self.send({}, 504)
        try:
            # Preserve Seerr's total while forcing a short page and its raw offset.
            return self.send({"pageInfo": {"results": len(candidates)}, "results": candidates[skip:skip + 2]})
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            if waiting:
                self.server.settled.set()


def run(args):
    with ThreadingHTTPServer(("127.0.0.1", 0), SortFixture) as relay:
        relay.lock = Lock()
        relay.held, relay.release, relay.settled = Event(), Event(), Event()
        relay.events = dict(queries=[], unauthorized=0, peerTitleReads=0, writes=0, playback=0)

        def state():
            with relay.lock:
                return dict(relay.events, held=relay.held.is_set(), settled=relay.settled.is_set())

        relay.state = state
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        env = dict(os.environ,
                   TEST_RUNNER_MOONFIN_TV_SEERR_REQUEST_SORT_FIXTURE="1" if args.tv else "0",
                   TEST_RUNNER_MOONFIN_SEERR_REQUEST_SORT_FIXTURE="0" if args.tv else "1",
                   TEST_RUNNER_MOONFIN_SEERR_REQUEST_MANAGEMENT_FIXTURE_URL=f"http://127.0.0.1:{relay.server_port}")
        scheme, selectors = ("MoonfinNativeTV", (TV_SEED, TV_TEST)) if args.tv else ("MoonfinNative", (UNIT_TEST, UI_TEST))
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data), "-jobs", "3",
                "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *("-only-testing:" + selector for selector in selectors), "-resultBundlePath", str(args.result_bundle),
            ], env=env, check=True)
        finally:
            relay.shutdown()
            relay.release.set()
            thread.join()
            final = state()
            args.receipt.write_text(json.dumps(final, indent=2) + "\n")

    results = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                  "--path", str(args.result_bundle)]))
    assert (results["passedTests"], results["failedTests"], results["skippedTests"]) == (2, 0, 0)
    assert final["held"] and final["settled"] and final["unauthorized"] == 1
    assert final["peerTitleReads"] == final["writes"] == final["playback"] == 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--tv", action="store_true", help="Run only the Apple TV Siri selector and required viewer seed.")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a new signed result bundle.")
    run(args)


if __name__ == "__main__":
    main()
