#!/usr/bin/env python3
"""Serve authenticated Jellyfin and Emby series rule contracts to native UI tests."""

import argparse
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
from urllib.parse import parse_qs, urlsplit


TOKEN = "native-dvr-fixture-token"
TIMER_ROUTE = "/LiveTv/SeriesTimers/rule"
SERIES_ROUTE = "/LiveTv/SeriesTimers"
SINGLE_ROUTE = "/LiveTv/Timers"
DEFAULTS = {
    "ChannelId": "channel", "ProgramId": "upcoming", "PrePaddingSeconds": 75,
    "PostPaddingSeconds": 120, "RecordNewOnly": True, "SkipEpisodesInLibrary": True,
    "Days": ["Monday"], "KeepUntil": "UntilDeleted",
}


class Fixture(BaseHTTPRequestHandler):
    def reply(self, status, payload=None):
        body = json.dumps(payload).encode() if payload is not None else b""
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body:
            self.wfile.write(body)

    def authenticated(self):
        header = self.headers.get("Authorization", "")
        scheme = "MediaBrowser" if self.server.provider == "jellyfin" else "Emby"
        return header.startswith(scheme + " ") and f'Token="{TOKEN}"' in header

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/System/Info/Public":
            return self.reply(200, {"ServerName": "Native DVR Fixture"})
        if path == "/fixture/state":
            return self.reply(200, self.server.state)
        if not self.authenticated():
            return self.reply(401)
        if path == TIMER_ROUTE and not self.server.state["deleted"]:
            self.server.state["ruleLoads"] += 1
            if self.server.state["ruleLoads"] == 2:
                self.server.rule["PostPaddingSeconds"] = 180
                self.server.rule["Days"] = ["Tuesday", "Wednesday"]
            return self.reply(200, self.server.rule)
        if path == SERIES_ROUTE:
            rules = [] if self.server.state["deleted"] else [self.server.rule]
            return self.reply(200, {"Items": rules, "TotalRecordCount": len(rules)})
        if path == "/LiveTv/Channels":
            return self.reply(200, {"Items": [{"Id": "channel", "Name": "Fixture Channel"}]})
        if path == "/LiveTv/Programs":
            now = datetime.now(timezone.utc)
            return self.reply(200, {"Items": [{
                "Id": "upcoming", "ChannelId": "channel", "Name": "Upcoming Series",
                "StartDate": (now + timedelta(hours=1)).isoformat(),
                "EndDate": (now + timedelta(hours=2)).isoformat(), "IsSeries": True,
            }]})
        if path == SINGLE_ROUTE + "/Defaults" and parse_qs(urlsplit(self.path).query) == {"ProgramId": ["upcoming"]}:
            return self.reply(200, self.server.defaults)
        if path.endswith("/Latest"):
            return self.reply(200, [])
        if path.startswith(("/Users/", "/Shows/", "/UserItems/")):
            return self.reply(200, {"Items": [], "TotalRecordCount": 0})
        return self.reply(404)

    def do_POST(self):
        path = urlsplit(self.path).path
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or "{}")
        if path == "/Users/AuthenticateByName" and payload == {"Username": "viewer", "Pw": ""}:
            return self.reply(200, {"AccessToken": TOKEN, "User": {"Id": "viewer", "Name": "Viewer"}})
        if not self.authenticated():
            return self.reply(401)
        if path == TIMER_ROUTE:
            expected = dict(self.server.rule, RecordNewOnly=True, SkipEpisodesInLibrary=True, KeepUpTo=10, PrePaddingSeconds=60)
            if self.server.provider == "jellyfin":
                expected["RecordAnyChannel"] = True
            if payload != expected or self.server.state["ruleLoads"] != 2:
                return self.reply(422, {"Error": "Series update failed to preserve the fresh complete rule."})
            self.server.rule = payload
            self.server.state["updates"] += 1
        elif path == SINGLE_ROUTE and payload == self.server.defaults:
            self.server.state["singleCreated"] += 1
        elif path == SERIES_ROUTE and payload == dict(self.server.defaults, RecordNewOnly=False, SkipEpisodesInLibrary=True):
            self.server.state["seriesCreated"] += 1
        else:
            return self.reply(422)
        return self.reply(204)

    def do_DELETE(self):
        if not self.authenticated():
            return self.reply(401)
        if urlsplit(self.path).path != TIMER_ROUTE or self.server.state["updates"] != 1:
            return self.reply(404)
        self.server.state["deleted"] += 1
        return self.reply(204)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("provider", choices=["jellyfin", "emby"])
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with HTTPServer(("127.0.0.1", args.port), Fixture) as server:
        server.provider = args.provider
        channel_fields = {"RecordAnyChannel": False, "ExternalChannelId": "tuner-channel"} if args.provider == "jellyfin" else {"ChannelIds": ["channel", "secondary"]}
        server.defaults = dict(DEFAULTS, **channel_fields)
        server.rule = dict(server.defaults, Id="rule", Name="Existing Series", RecordNewOnly=False, KeepUpTo=5,
                           IsPrePaddingRequired=True, ProviderIds={"Synthetic": "preserve"})
        server.state = dict(updates=0, deleted=0, singleCreated=0, seriesCreated=0, ruleLoads=0)
        print(f"http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
