#!/usr/bin/env python3
"""Serve scoped incomplete DVR recordings and a confirmed Moonbase dismissal."""

import argparse
from http.server import HTTPServer
from pathlib import Path
from runpy import run_path
from urllib.parse import parse_qs, urlsplit


DVR = run_path(Path(__file__).with_name("run-dvr-series-fixture.py"))
TOKEN = DVR["TOKEN"]
ROUTE = "/Moonfin/LiveTv/Recordings"


class Fixture(DVR["Fixture"]):
    def moonbase_auth(self):
        header = self.headers.get("Authorization", "")
        return header.startswith("MediaBrowser ") and f'Token="{TOKEN}"' in header

    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/Moonfin/Ping":
            if not self.moonbase_auth():
                return self.reply(401)
            return self.reply(200, {"incompleteRecordingsSupported": True})
        if route.path in ("/Users/Me", "/Users/viewer"):
            expected = "/Users/Me" if self.server.provider == "jellyfin" else "/Users/viewer"
            if route.path != expected or not self.authenticated():
                return self.reply(401)
            self.server.policy_reads += 1
            return self.reply(200, {"Id": "viewer", "Policy": {"EnableLiveTvManagement": True}})
        if route.path == "/LiveTv/Recordings":
            query = parse_qs(route.query)
            if not self.authenticated() or query.get("UserId") != ["viewer"]:
                return self.reply(401)
            typed = ("IsSeries", "IsMovie", "IsSports", "IsKids")
            recordings = [] if any(query.get(flag) == ["true"] for flag in typed) else self.server.recordings
            return self.reply(200, {"Items": recordings})
        if route.path == ROUTE + "/Incomplete":
            if not self.moonbase_auth():
                return self.reply(401)
            query = parse_qs(route.query).get("itemIds", [])
            ids = set(query[0].split(",")) if query else set()
            if not ids or not ids.issubset({item["Id"] for item in self.server.recordings}):
                return self.reply(422, {"error": "The status lookup must be scoped to visible recording IDs."})
            self.server.state["reads"] += 1
            self.server.last_query = ids
            return self.reply(200, [
                {
                    "itemId": identifier, "recordedMinutes": 23, "expectedMinutes": 37, "scheduledStart": "2027-01-18T22:00:00Z",
                    "state": "scheduled", "channelName": "Future Fixture Channel",
                }
                for identifier in self.server.incomplete
                if identifier in ids and identifier not in self.server.state["dismissed"]
            ])
        if route.path == "/fixture/state":
            return self.reply(200, self.server.state)
        return super().do_GET()

    def do_POST(self):
        route = urlsplit(self.path).path
        if route.endswith("/Dismiss"):
            if not self.moonbase_auth():
                return self.reply(401)
            selected = self.server.incomplete[0]
            state = self.server.state
            if route != f"{ROUTE}/{selected}/Dismiss" or state["dismissed"] or self.server.policy_reads < 2 or self.server.last_query != {selected}:
                return self.reply(422, {"error": "Dismissal must revalidate the exact selected recording and permission."})
            state["dismissed"].append(selected)
            return self.reply(204)
        return super().do_POST()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("provider", choices=["jellyfin", "emby"])
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with HTTPServer(("127.0.0.1", args.port), Fixture) as server:
        server.provider = args.provider
        server.state = {"reads": 0, "dismissed": []}
        server.policy_reads = 0
        server.last_query = set()
        ids = ["41", "42", "43"] if args.provider == "emby" else [
            "2aa52be63a4348379ae542c659ca0555", "d8257e14644b4c649c3f7cba40e2ef72", "976b510fff94487f8c1c33c23ee8312a",
        ]
        server.recordings = [{"Id": identifier, "Name": name} for identifier, name in zip(ids, [
            "Partial Fixture Recording", "Other Partial Recording", "Complete Fixture Recording",
        ])]
        server.incomplete = ids[:2]
        print(f"http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
