#!/usr/bin/env python3
"""Serve sparse movie programmes on a large authorized Jellyfin lineup."""

import argparse
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import parse_qs, urlsplit


DVR = run_path(Path(__file__).with_name("run-dvr-series-fixture.py"))
CHANNELS = tuple({
    "Id": f"movie-channel-{number:03d}",
    "Name": f"Guide Channel {number:03d}",
    "ChannelNumber": str(number),
} for number in range(1, 426))
CHANNEL_IDS = {entry["Id"] for entry in CHANNELS}
MOVIE_IDS = {
    f"movie-channel-{number:03d}"
    for number in (*range(75, 99), *range(275, 299))
}
EXCLUDED_ID = "movie-channel-099"
FOREIGN_ID = "movie-channel-401"


def programme(channel, start, end, *, movie=False):
    number = channel.removeprefix("movie-channel-")
    return {
        "Id": channel + ("-movie" if movie else "-broadcast"),
        "ChannelId": channel,
        "Name": ("Feature " if movie else "Movie Marathon on ") + number,
        "StartDate": start.isoformat(),
        "EndDate": end.isoformat(),
        "IsMovie": movie,
    }


class Fixture(DVR["Fixture"]):
    def reject(self):
        with self.server.lock:
            self.server.state["invalidRequests"] += 1
        return self.reply(422)

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if route.path == "/fixture/state":
            with self.server.lock:
                return self.reply(200, self.server.state)
        if route.path == "/LiveTv/Channels":
            if not self.authenticated() or query.get("UserId") != ["viewer"]:
                return self.reply(401)
            if query.get("EnableUserData") != ["true"] or query.get("AddCurrentProgram") != ["true"]:
                return self.reject()
            limit = int(query.get("Limit", [len(CHANNELS)])[0])
            return self.reply(200, {"Items": CHANNELS[:limit], "TotalRecordCount": len(CHANNELS)})
        if route.path == "/LiveTv/Programs":
            options = {name: value[0] for name, value in query.items()}
            options["ChannelIds"] = options.get("ChannelIds", "").split(",")
            return self.guide(options)
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/LiveTv/Programs":
            try:
                options = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
                if not isinstance(options, dict):
                    return self.reject()
            except (ValueError, TypeError):
                return self.reject()
            return self.guide(options)
        if path.endswith("/PlaybackInfo") or path.startswith("/Sessions/Playing"):
            with self.server.lock:
                self.server.state["tuneAttempts"].append(path)
            return self.reject()
        return super().do_POST()

    def guide(self, options):
        if not self.authenticated() or options.get("UserId") != "viewer":
            return self.reply(401)
        ids = options.get("ChannelIds")
        if not isinstance(ids, list) or not ids or any(not isinstance(item, str) or item not in CHANNEL_IDS for item in ids):
            return self.reject()
        use_post = len(",".join(ids)) > 1800
        if len(set(ids)) != len(ids) or (self.command == "POST") != use_post:
            return self.reject()
        if options.get("EnableImages") != (False if use_post else "false"):
            return self.reject()
        if options.get("EnableUserData") != (False if use_post else "false"):
            return self.reject()
        if options.get("Fields") != (["Overview"] if use_post else "Overview"):
            return self.reject()
        movies_only = "IsMovie" in options
        if movies_only and (options.get("IsMovie") != (True if use_post else "true")
                            or options.get("EnableTotalRecordCount") != (False if use_post else "false")
                            or any(name in options for name in ("IsSeries", "IsSports", "IsKids", "IsNews", "IsPremiere"))):
            return self.reject()
        try:
            start = datetime.fromisoformat(options["MinEndDate"].replace("Z", "+00:00"))
            end = datetime.fromisoformat(options["MaxStartDate"].replace("Z", "+00:00"))
            if start.utcoffset() != timedelta(0) or end.utcoffset() != timedelta(0) or end - start != timedelta(hours=3):
                return self.reject()
        except (KeyError, TypeError, AttributeError, ValueError):
            return self.reject()
        with self.server.lock:
            self.server.state["guideReads"].append({
                "method": self.command, "channels": ids, "moviesOnly": movies_only,
                "start": options["MinEndDate"], "end": options["MaxStartDate"],
            })
        if movies_only and self.server.movie_filter_status:
            return self.reply(self.server.movie_filter_status)
        rows = []
        for channel in ids:
            if not movies_only or channel == EXCLUDED_ID:
                rows.append(programme(channel, start, start + timedelta(minutes=15)))
            if channel in MOVIE_IDS:
                rows.append(programme(channel, start + timedelta(minutes=35), start + timedelta(minutes=65), movie=True))
        if movies_only:
            # A returned channel or title term never grants membership in this filtered batch.
            rows.append(programme(FOREIGN_ID, start + timedelta(minutes=30), start + timedelta(minutes=60), movie=True))
        return self.reply(200, {"Items": rows})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--movie-filter-status", type=int, choices=[400, 403], default=None)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), Fixture) as server:
        server.provider = "jellyfin"
        server.movie_filter_status = args.movie_filter_status
        server.state = {"guideReads": [], "invalidRequests": 0, "tuneAttempts": [], "deleted": False}
        server.lock = Lock()
        print(f"http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
