#!/usr/bin/env python3
"""Serve Moonbase complete-showing choices alongside a real rolling live stream."""

import argparse
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory
from threading import Lock
from urllib.parse import parse_qs, urlsplit


PLAYER = run_path(Path(__file__).with_name("run-live-player-dvr-fixture.py"))
TOKEN = PLAYER["TOKEN"]
CHANNEL = PLAYER["CHANNEL"]
TIMER_ROUTE = PLAYER["TIMER_ROUTE"]
COMPLETE_ROUTE = "/Moonfin/LiveTv/CompleteShowing"


class Fixture(PLAYER["Fixture"]):
    def moonbase_auth(self):
        header = self.headers.get("Authorization", "")
        return header.startswith("MediaBrowser ") and f'Token="{TOKEN}"' in header

    def offer(self, stage):
        return {
            "programId": stage + "-later", "name": "Complete Episode", "description": "The same fictional episode.",
            "startDate": self.server.future.isoformat(), "channelName": "Future Channel", "channelNumber": "2",
            "alreadyScheduled": stage == "first", "cancellationVersion": stage + "-version",
        }

    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/Moonfin/Ping":
            if not self.moonbase_auth():
                return self.reply(401)
            return self.reply(200, {"incompleteRecordingsSupported": True, "extendedCompleteShowingsSupported": True})
        if route.path in ("/Users/Me", "/Users/viewer"):
            expected_path = "/Users/Me" if self.server.provider == "jellyfin" else "/Users/viewer"
            if route.path != expected_path or not self.authenticated():
                return self.reply(401)
            return self.reply(200, {"Id": "viewer", "Policy": {"EnableLiveTvManagement": True}})
        if route.path == COMPLETE_ROUTE + "/Options":
            if not self.moonbase_auth():
                return self.reply(401)
            with self.server.lock:
                stage = self.server.stage
                if parse_qs(route.query).get("programId") != [stage]:
                    return self.reply(409)
                return self.reply(200, {"canSearch": True, "showing": self.offer(stage)})
        if route.path in ("/LiveTv/Programs", TIMER_ROUTE, TIMER_ROUTE + "/Defaults"):
            if not self.authenticated():
                return self.reply(401)
            with self.server.lock:
                stage = self.server.stage
                if route.path == "/LiveTv/Programs":
                    if parse_qs(route.query).get("ChannelIds") != [CHANNEL]:
                        return self.reply(422)
                    return self.reply(200, {"Items": [{
                        "Id": stage, "ChannelId": CHANNEL, "Name": "Current Episode", "IsSeries": True,
                        "StartDate": self.server.start.isoformat(), "EndDate": self.server.end.isoformat(),
                        "ParentIndexNumber": 1, "IndexNumber": 3,
                    }]})
                if route.path == TIMER_ROUTE:
                    return self.reply(200, {"Items": [
                        {"Id": "timer-" + value, "ProgramId": value, "Status": "New"}
                        for value in self.server.state["current"]
                    ]})
                if parse_qs(route.query).get("ProgramId") != [stage]:
                    return self.reply(422)
                return self.reply(200, {"ProgramId": stage, "ChannelId": CHANNEL, "PrePaddingSeconds": 90})
        return super().do_GET()

    def do_POST(self):
        route = urlsplit(self.path).path
        if route in ("/fixture/stage/combined", "/fixture/stage/stale", "/fixture/stage/new"):
            with self.server.lock:
                self.server.stage = route.rsplit("/", 1)[-1]
            return self.reply(204)
        if route in (COMPLETE_ROUTE, COMPLETE_ROUTE + "/Suggestion", TIMER_ROUTE):
            authorized = self.authenticated() if route == TIMER_ROUTE else self.moonbase_auth()
            if not authorized:
                return self.reply(401)
            data = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or "{}")
            with self.server.lock:
                stage = self.server.stage
                state = self.server.state
                if route == TIMER_ROUTE and stage in ("combined", "new") and stage not in state["current"] and data == {
                    "ProgramId": stage, "ChannelId": CHANNEL, "PrePaddingSeconds": 90,
                }:
                    state["current"].append(stage)
                    return self.reply(204)
                if route == COMPLETE_ROUTE + "/Suggestion" and stage in ("first", "combined") and stage not in state["later"] and data == {
                    "programId": stage, "showing": self.offer(stage),
                }:
                    state["later"].append(stage)
                    return self.reply(409 if stage == "combined" else 204)
                state["rejected"] += 1
                return self.reply(422)
        return super().do_POST()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("provider", choices=["jellyfin", "emby"])
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-complete-showing-") as temp:
        folder = Path(temp)
        segments = PLAYER["generate_segments"](folder)
        with ThreadingHTTPServer(("127.0.0.1", args.port), Fixture) as server:
            server.provider = args.provider
            server.segments = segments
            server.media = {segment: (folder / segment).read_bytes() for _, segment in segments}
            server.begin = None
            server.lock = Lock()
            server.stage = "first"
            now = datetime.now(timezone.utc)
            server.start, server.end, server.future = now - timedelta(minutes=5), now + timedelta(hours=1), now + timedelta(hours=2)
            server.state = dict(current=[], later=[], rejected=0, started=0, stopped=0, mediaReads=0, tunersClosed=0)
            print(f"http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
