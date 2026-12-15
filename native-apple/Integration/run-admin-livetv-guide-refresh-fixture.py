#!/usr/bin/env python3
"""Serve an isolated Jellyfin Live TV guide refresh task on loopback."""

from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit
import runpy


GUIDE = runpy.run_path(str(Path(__file__).with_name("run-admin-livetv-guide-fixture.py")))
SCHEDULE = "/ScheduledTasks"
GUIDE_ID = "guide-refresh-fixture"


class GuideRefreshFixture(GUIDE["JellyfinGuide"]):
    scope_reads = []
    starts = []
    refresh_rejected = []
    state = "Running"
    progress = 40
    last_result = None

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path.startswith("/guide-refresh-fixture/"):
            with self.lock:
                command = target.path.rsplit("/", 1)[-1]
                if command == "state":
                    return self.reply({"reads": self.scope_reads, "starts": self.starts, "state": self.state,
                                       "rejected": self.refresh_rejected, "otherWrites": self.writes})
                if command == "idle":
                    type(self).state = "Idle"
                    type(self).progress = None
                    return self.reply({})
                if command == "complete":
                    type(self).state = "Idle"
                    type(self).progress = None
                    type(self).last_result = {"Status": "Completed", "StartTimeUtc": "2026-12-14T12:00:00Z",
                                              "EndTimeUtc": "2026-12-14T12:00:03Z"}
                    return self.reply({})
                if command == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        if target.path != SCHEDULE:
            return super().do_GET()
        query = parse_qs(target.query)
        with self.lock:
            if not self.is_admin() or self.revoked or query != {"isHidden": ["false"]}:
                self.refresh_rejected.append("Unexpected guide refresh task-list scope")
                return self.reply({}, 403)
            self.scope_reads.append(query)
            return self.reply([
                {"Id": "different-task", "Name": "Refresh Guide", "Key": "RefreshLibrary", "State": "Idle"},
                {"Id": "hidden-guide", "Name": "Hidden guide", "Key": "RefreshGuide", "State": "Idle", "IsHidden": True},
                {"Id": GUIDE_ID, "Name": "Guide refresh", "Key": "RefreshGuide", "State": self.state,
                 "CurrentProgressPercentage": self.progress, "LastExecutionResult": self.last_result},
            ])

    def do_POST(self):
        target = urlsplit(self.path)
        if not target.path.startswith(SCHEDULE + "/"):
            return super().do_POST()
        with self.lock:
            if (not self.is_admin() or self.revoked or target.query or target.path != SCHEDULE + "/Running/" + GUIDE_ID
                    or self.state != "Idle" or self.starts or self.headers.get("Content-Length") not in {None, "0"}):
                self.refresh_rejected.append("Unexpected or repeated guide refresh start")
                return self.reply({}, 400)
            self.starts.append(GUIDE_ID)
            type(self).state = "Running"
            type(self).progress = 65
            self.send_response(204)
            self.end_headers()


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), GuideRefreshFixture) as server:
        print(f"MOONFIN_ADMIN_GUIDE_REFRESH_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
