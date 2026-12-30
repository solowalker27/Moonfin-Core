#!/usr/bin/env python3
"""Verify the signed issue notification destination against an authenticated companion contract."""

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
NOTIFICATIONS = runpy.run_path(str(NATIVE / "Integration/run-seerr-notifications-fixture.py"))
API = NOTIFICATIONS["API"]
CONTROL = "/fixture/issue-notification/"
UNIT = "MoonfinNativeTests/SeerrSystemNotificationTests/testIssueNotificationKeepsTheExactTabAndCannotBecomeARequestAction"
UI = ("MoonfinNativeUITests/SeerrNotificationsUITests/"
      "testIssueNotificationOpensOnlyTheCurrentReportersAuthorizedIssues")

ISSUE_PERMISSION = 4_194_304
REPORTER = {"id": 31, "displayName": "Issue Reporter", "permissions": ISSUE_PERMISSION}
FOREIGN = {"id": 88, "displayName": "Different Seerr Viewer", "permissions": ISSUE_PERMISSION}
IDENTITIES = {"viewer": REPORTER, "foreign": FOREIGN, "revoked": dict(REPORTER, permissions=32)}
OWN_ISSUE = {"id": 73, "type": "movie", "issueType": 2, "status": 1, "createdBy": REPORTER,
             "media": {"id": 107, "tmdbId": 771, "mediaType": "movie", "title": "Owned Sound Issue"},
             "comments": [{"id": 74, "user": REPORTER, "message": "Exact owned issue conversation."}]}


class IssueNotificationFixture(NOTIFICATIONS["Fixture"]):
    def log_message(self, *args):
        pass

    def do_POST(self):
        if self.path.startswith(CONTROL):
            phase = self.path.removeprefix(CONTROL)
            if self.headers.get("X-Moonfin-Fixture-Key") != "seerr-issues-activity-contract" or phase not in IDENTITIES:
                return self.reply(403)
            with self.server.lock:
                self.server.phase = phase
            return self.reply(200, self.server.state())
        if self.path in {"/Users/AuthenticateByName", "/fixture/publish/manager"}:
            return super().do_POST()
        with self.server.lock:
            if self.path.endswith("/PlaybackInfo") or self.path.startswith("/Sessions/Playing"):
                self.server.events["playback"] += 1
            else:
                self.server.events["mutations"] += 1
        return self.reply(403)

    def do_DELETE(self):
        with self.server.lock:
            self.server.events["mutations"] += 1
        return self.reply(403)

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        if path == CONTROL + "state":
            if self.headers.get("X-Moonfin-Fixture-Key") != "seerr-issues-activity-contract":
                return self.reply(403)
            return self.reply(200, self.server.state())
        if path.endswith("/PlaybackInfo") or path.startswith("/Sessions/Playing"):
            with self.server.lock:
                self.server.events["playback"] += 1
            return self.reply(403)
        if path == API + "/auth/me" and self.profile() == "manager":
            with self.server.lock:
                phase = self.server.phase
                viewer = IDENTITIES[phase]
                self.server.events["identities"].append(dict(phase=phase, userID=viewer["id"],
                                                              permitted=bool(viewer["permissions"] & ISSUE_PERMISSION)))
            return self.reply(200, viewer)
        if path.startswith(API + "/issue"):
            account, relative = self.profile(), path.removeprefix(API)
            with self.server.lock:
                phase = self.server.phase
                viewer = IDENTITIES[phase]
                self.server.events["issueReads"].append(dict(account=account, userID=viewer["id"], path=relative))
            expected_query = {"filter": ["open"], "skip": ["0"], "take": ["20"]}
            if account == "manager" and phase == "viewer":
                if relative == "/issue" and parse_qs(url.query) == expected_query:
                    return self.reply(200, {"results": [OWN_ISSUE], "pageInfo": {"results": 1}})
                if relative == "/issue/73" and not url.query:
                    return self.reply(200, OWN_ISSUE)
            with self.server.lock:
                self.server.events["unexpectedReads"].append(relative)
            return self.reply(403)
        if path == API + "/movie/771" and self.profile() == "manager":
            return self.reply(200, {"id": 771, "mediaType": "movie", "title": "Owned Sound Issue"})
        if path == API + "/request" or path == API + "/movie/888":
            with self.server.lock:
                self.server.events["unexpectedReads"].append(path.removeprefix(API))
            return self.reply(403)
        return super().do_GET()


def run(args):
    with ThreadingHTTPServer(("127.0.0.1", 0), IssueNotificationFixture) as relay:
        relay.preferences = dict(NOTIFICATIONS["INITIAL"], notifyOnIssues=True)
        relay.lock = Lock()
        relay.streams = set()
        relay.posts = []
        relay.calls = []
        relay.rejected_notifications = 0
        relay.phase = "viewer"
        relay.events = dict(identities=[], issueReads=[], unexpectedReads=[], mutations=0, playback=0)

        def state():
            with relay.lock:
                return json.loads(json.dumps(relay.events | dict(openStreams=len(relay.streams))))

        relay.state = state
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        env = dict(os.environ, TEST_RUNNER_MOONFIN_SEERR_ISSUE_NOTIFICATION_URL=f"http://127.0.0.1:{relay.server_port}")
        selectors = [UI] if args.ui_only else [UNIT, UI]
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNative",
                "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data), "-jobs", "3",
                "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *["-only-testing:" + selector for selector in selectors], "-resultBundlePath", str(args.result_bundle),
            ], env=env, check=True)
        finally:
            relay.shutdown()
            thread.join()
            final = state()
            args.receipt.write_text(json.dumps(final, indent=2) + "\n")

    results = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                  "--path", str(args.result_bundle)]))
    assert (results["passedTests"], results["failedTests"], results["skippedTests"]) == (len(selectors), 0, 0)
    assert final["mutations"] == final["playback"] == 0 and not final["unexpectedReads"]
    assert [entry["phase"] for entry in final["identities"]][-2:] == ["foreign", "revoked"]
    assert [entry["path"] for entry in final["issueReads"]] == ["/issue", "/issue/73"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--ui-only", action="store_true", help="Keep an existing result for the hosted case.")
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a new signed result bundle.")
    run(args)


if __name__ == "__main__":
    main()
