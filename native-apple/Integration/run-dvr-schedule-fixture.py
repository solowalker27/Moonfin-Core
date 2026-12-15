#!/usr/bin/env python3
"""Serve scoped Jellyfin and Emby scheduled recording contracts to signed UI tests."""

import argparse
from datetime import datetime, timedelta
from http.server import HTTPServer
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

spec = spec_from_file_location("dvr_fixture", Path(__file__).with_name("run-dvr-series-fixture.py"))
base = module_from_spec(spec)
spec.loader.exec_module(base)

UNSET_DATE = "0001-01-01T00:00:00.0000000Z"


def scheduled_timers():
    now = datetime.now().astimezone().replace(microsecond=0)
    tomorrow = (now + timedelta(days=1)).replace(hour=12, minute=0, second=0)

    def timer(identifier, title, start, end, status="New", series=None):
        return {
            "Id": identifier, "Name": title, "ProgramId": identifier + "-airing",
            "ChannelId": "channel", "ChannelName": "Fixture Channel",
            "SeriesTimerId": series, "StartDate": start.isoformat() if start is not None else UNSET_DATE,
            "EndDate": end.isoformat() if end is not None else UNSET_DATE, "Status": status,
        }

    before_now = now - timedelta(minutes=5)
    latest_today = tomorrow.replace(hour=0) - timedelta(seconds=1)
    upcoming = min(now + timedelta(minutes=10), latest_today)
    future = now + timedelta(minutes=45)
    return {
        entry["Id"]: entry for entry in [
            timer("tomorrow", "Tomorrow Timer", tomorrow, tomorrow + timedelta(hours=1)),
            timer("scheduled", "Later Today", upcoming, None, series="preserve-rule"),
            timer("active", "Active Now", before_now, future, status="InProgress"),
            timer("cancelled", "Cancelled Timer", now, future, status="Cancelled"),
            timer("completed", "Completed Timer", now, future, status="Completed"),
            timer("error", "Failed Timer", now, future, status="Error"),
            timer("ended", "Ended Timer", before_now, now - timedelta(seconds=1)),
            timer("undated", "Unset Start Timer", None, future),
        ]
    }


class Fixture(base.Fixture):
    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == "/fixture/state":
            return self.reply(200, dict(self.server.state, timers=self.server.timers))
        if url.path.startswith(("/LiveStreams/", "/Videos/")) or url.path.endswith(".m3u8"):
            self.server.state["tunerReads"].append(self.path)
            return self.reply(403)
        if url.path == "/Users/Me" or url.path == "/Users/viewer":
            expected = "/Users/Me" if self.server.provider == "jellyfin" else "/Users/viewer"
            if not self.authenticated() or url.path != expected:
                return self.reply(403)
            self.server.state["policyReads"] += 1
            authorized = self.server.phase != "revoked"
            return self.reply(200, {
                "Id": "viewer", "Name": "Viewer", "Policy": {
                    "IsAdministrator": self.server.provider == "jellyfin" and authorized,
                    "EnableLiveTvAccess": True,
                    "EnableLiveTvManagement": self.server.provider == "emby" and authorized,
                },
            })
        if url.path == base.SINGLE_ROUTE:
            if not self.authenticated() or parse_qs(url.query) != {"UserId": ["viewer"]}:
                self.server.state["invalidReads"].append(self.path)
                return self.reply(403)
            self.server.state["listReads"] += 1
            return self.reply(200, {"Items": list(self.server.timers.values()),
                                    "TotalRecordCount": len(self.server.timers)})
        if url.path.startswith(base.SINGLE_ROUTE + "/"):
            identifier = url.path.removeprefix(base.SINGLE_ROUTE + "/")
            if not self.authenticated() or url.query or identifier not in {"scheduled", "active", "tomorrow"}:
                self.server.state["invalidReads"].append(self.path)
                return self.reply(403)
            self.server.state["exactReads"].append(identifier)
            timer = self.server.timers.get(identifier)
            if timer is not None:
                if identifier == "scheduled":
                    timer = dict(timer, EndDate=None)
                return self.reply(200, timer)
            if self.server.provider == "emby":
                return self.reply(204)
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", "4")
            self.end_headers()
            self.wfile.write(b"null")
            return
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path.startswith("/fixture/phase/"):
            phase = path.removeprefix("/fixture/phase/")
            if phase not in {"changed", "external", "revoked", "valid", "ambiguous"}:
                return self.reply(404)
            self.server.phase = phase
            if phase == "changed":
                self.server.timers["tomorrow"]["ProgramId"] = "replacement-airing"
            if phase == "external":
                self.server.timers.pop("tomorrow", None)
            return self.reply(204)
        if path == "/Users/AuthenticateByName":
            return super().do_POST()
        self.server.state["unexpectedWrites"].append(self.path)
        return self.reply(403)

    def do_DELETE(self):
        path = urlsplit(self.path)
        identifier = path.path.removeprefix(base.SINGLE_ROUTE + "/")
        self.server.state["deleteAttempts"].append(identifier)
        if not self.authenticated() or path.query or identifier not in {"scheduled", "active"}:
            return self.reply(403)
        if self.server.phase not in {"valid", "ambiguous"}:
            return self.reply(403)
        timer = self.server.timers.get(identifier)
        if timer is None or timer["Status"] == "Cancelled":
            return self.reply(404)
        if self.server.provider == "jellyfin" and timer["SeriesTimerId"]:
            timer["Status"] = "Cancelled"
        else:
            del self.server.timers[identifier]
        self.server.state["deletions"].append(identifier)
        if self.server.phase == "ambiguous":
            return self.reply(500)
        return self.reply(204 if self.server.provider == "jellyfin" else 200)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("provider", choices=["jellyfin", "emby"])
    args = parser.parse_args()
    with HTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.provider = args.provider
        server.phase = "valid"
        server.timers = scheduled_timers()
        server.state = {
            "policyReads": 0, "listReads": 0, "exactReads": [], "invalidReads": [],
            "deleteAttempts": [], "deletions": [], "unexpectedWrites": [], "tunerReads": [],
        }
        print(f"http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
