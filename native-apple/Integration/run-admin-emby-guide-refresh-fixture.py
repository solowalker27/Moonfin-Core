#!/usr/bin/env python3
"""Verify authorized Emby guide refresh and an uncertain start on loopback."""

from http.server import ThreadingHTTPServer
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


INVENTORY = runpy.run_path(str(Path(__file__).with_name("run-admin-emby-guide-inventory-fixture.py")))
TASKS = "/ScheduledTasks"
GUIDE_ID = "emby+guide refresh"
GUIDE_ROUTE = TASKS + "/Running/emby%2Bguide%20refresh"


class EmbyGuideRefresh(INVENTORY["Emby"]):
    events = []
    starts = []
    task_rejections = []
    guide_state = "Running"
    progress = 37
    last_result = None
    providers = [{"Id": "xmltv-guide", "Type": "xmltv", "Path": "/fixtures/schedule.xml"}]

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/emby-guide-refresh-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                if action == "state":
                    return self.reply({"events": self.events, "starts": self.starts, "taskState": self.guide_state,
                                       "rejected": self.task_rejections, "otherWrites": self.writes,
                                       "guideWrites": self.guide_writes})
                if action == "idle":
                    type(self).guide_state = "Idle"
                    type(self).progress = None
                    return self.reply({})
                if action == "complete" and self.starts:
                    type(self).last_result = {"Status": "Completed", "StartTimeUtc": "2026-12-14T12:05:00Z",
                                              "EndTimeUtc": "2026-12-14T12:05:06Z"}
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        if path != TASKS or self.headers.get("Cache-Control") != "no-store":
            return super().do_GET()
        with self.lock:
            if (target.path != self.prefix + TASKS or not self.is_admin() or self.revoked
                    or parse_qs(target.query) != {"IsHidden": ["false"]}):
                self.task_rejections.append("Unexpected Emby guide refresh task-list scope")
                return self.reply({}, 403)
            self.events.append("read")
            return self.reply([
                {"Id": "lookalike-task", "Name": "Refresh Guide", "Key": "RefreshLibrary", "State": "Idle"},
                {"Id": "hidden-guide", "Name": "Hidden guide", "Key": "RefreshGuide", "IsHidden": True, "State": "Idle"},
                {"Id": GUIDE_ID, "Name": "Refresh Guide", "Key": "RefreshGuide", "IsHidden": False,
                 "State": self.guide_state, "CurrentProgressPercentage": self.progress, "LastExecutionResult": self.last_result},
            ])

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if not path.startswith(TASKS + "/"):
            return super().do_POST()
        with self.lock:
            if (target.path != self.prefix + GUIDE_ROUTE or target.query or not self.is_admin() or self.revoked
                    or self.guide_state != "Idle" or self.starts or self.headers.get("Cache-Control") != "no-store"
                    or self.headers.get("Content-Length") not in {None, "0"}):
                self.task_rejections.append("Wrong Emby guide task, unscoped, or repeated start")
                return self.reply({}, 403)
            self.events.append("start")
            self.starts.append(GUIDE_ID)
            # The task was accepted, but the acknowledgement and first progress update are unavailable.
            return self.reply({}, 503)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), EmbyGuideRefresh) as server:
        print(f"MOONFIN_ADMIN_EMBY_GUIDE_REFRESH_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{EmbyGuideRefresh.prefix}", flush=True)
        server.serve_forever()
