#!/usr/bin/env python3
"""Serve sparse categorized programmes on a large authorized Jellyfin lineup."""

import argparse
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from threading import Event, Lock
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
MATRIX_RANGES = {
    "IsSeries": (*range(55, 85), *range(255, 285)),
    "IsSports": range(89, 119),
    "IsNews": range(124, 154),
    "IsKids": range(165, 195),
}
MATRIX_IDS = {flag: {f"movie-channel-{number:03d}" for number in numbers}
              for flag, numbers in MATRIX_RANGES.items()}
EXCLUDED_ID = "movie-channel-099"
FOREIGN_ID = "movie-channel-401"
PREMIERE_ID = "movie-channel-207"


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


def category_programme(channel, start, end, flag):
    result = programme(channel, start, end)
    label = flag.removeprefix("Is")
    number = channel.removeprefix("movie-channel-")
    result.update({"Id": f"{channel}-{label.lower()}", "Name": f"{label} {number}", flag: True})
    return result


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
        if path == "/fixture/release-movies" and self.server.hold_first_movie_fragment:
            with self.server.lock:
                waiting = self.server.state.get("heldMovieFragment") == "waiting"
            if not waiting:
                return self.reply(409)
            self.server.release_movie_fragment.set()
            return self.reply(204)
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
        use_post = self.command == "POST"
        is_long = len(",".join(ids)) > 1800
        if len(set(ids)) != len(ids) or use_post != is_long:
            return self.reject()
        if self.server.provider == "emby" and use_post and not self.server.observe_legacy_post:
            return self.reject()
        if options.get("EnableImages") != (False if use_post else "false"):
            return self.reject()
        if options.get("EnableUserData") != (False if use_post else "false"):
            return self.reject()
        if options.get("Fields") != (["Overview"] if use_post else "Overview"):
            return self.reject()
        flags = [name for name in ("IsMovie", *MATRIX_IDS, "IsPremiere") if name in options]
        if len(flags) > 1:
            return self.reject()
        flag = flags[0] if flags else None
        if flag:
            supported = {"IsMovie", *MATRIX_IDS} if self.server.category_matrix else {"IsMovie"}
            enabled = options[flag] is True if use_post else options[flag] == "true"
            no_count = options.get("EnableTotalRecordCount") is False if use_post else options.get("EnableTotalRecordCount") == "false"
            if flag not in supported or len(ids) > 200 or not enabled or not no_count:
                return self.reject()
        movies_only = flag == "IsMovie"
        try:
            start = datetime.fromisoformat(options["MinEndDate"].replace("Z", "+00:00"))
            end = datetime.fromisoformat(options["MaxStartDate"].replace("Z", "+00:00"))
            if start.utcoffset() != timedelta(0) or end.utcoffset() != timedelta(0) or end - start != timedelta(hours=3):
                return self.reject()
        except (KeyError, TypeError, AttributeError, ValueError):
            return self.reject()
        held = False
        with self.server.lock:
            self.server.state["guideReads"].append({
                "method": self.command, "channels": ids, "moviesOnly": movies_only,
                "filter": flag, "start": options["MinEndDate"], "end": options["MaxStartDate"],
            })
            if (movies_only and self.server.hold_first_movie_fragment and "movie-channel-001" in ids
                    and "heldMovieFragment" not in self.server.state):
                held = True
                self.server.state["heldMovieFragment"] = "waiting"
        if held and not self.server.release_movie_fragment.wait(timeout=45):
            with self.server.lock:
                self.server.state["heldMovieFragment"] = "timedOut"
            return self.reply(504)
        if movies_only and self.server.movie_filter_status and (
                self.server.provider == "jellyfin" or "movie-channel-101" in ids):
            return self.reply(self.server.movie_filter_status)
        if flag and (self.server.provider == "jellyfin" or "movie-channel-101" in ids):
            if flag == self.server.denied_filter:
                return self.reply(403)
            if flag == self.server.unsupported_filter:
                return self.reply(400)
        rows = []
        for channel in ids:
            if flag is None or (movies_only and channel == EXCLUDED_ID):
                rows.append(programme(channel, start, start + timedelta(minutes=15)))
            if not self.server.category_matrix and flag in (None, "IsMovie") and channel in MOVIE_IDS:
                rows.append(programme(channel, start + timedelta(minutes=35), start + timedelta(minutes=65), movie=True))
            if self.server.category_matrix:
                for category, members in MATRIX_IDS.items():
                    if flag in (None, category) and channel in members:
                        rows.append(category_programme(channel, start + timedelta(minutes=35),
                                                       start + timedelta(minutes=65), category))
                if flag is None and channel == PREMIERE_ID:
                    rows.append(category_programme(channel, start + timedelta(minutes=35),
                                                   start + timedelta(minutes=65), "IsPremiere"))
        if movies_only:
            # A returned channel or title term never grants membership in this filtered batch.
            rows.append(programme(FOREIGN_ID, start + timedelta(minutes=30), start + timedelta(minutes=60), movie=True))
            if self.server.provider == "emby" and "movie-channel-001" in ids and "movie-channel-150" not in ids:
                rows.append(programme("movie-channel-150", start + timedelta(minutes=35),
                                      start + timedelta(minutes=65), movie=True))
        elif flag:
            rows.append(category_programme(FOREIGN_ID, start + timedelta(minutes=35), start + timedelta(minutes=65), flag))
            if self.server.provider == "emby" and "movie-channel-001" in ids and "movie-channel-199" not in ids:
                rows.append(category_programme("movie-channel-199", start + timedelta(minutes=35),
                                               start + timedelta(minutes=65), flag))
            if "movie-channel-054" in ids:
                wrong_genre = programme("movie-channel-054", start, start + timedelta(minutes=15))
                wrong_genre["Name"] = flag.removeprefix("Is") + " Marathon on 054"
                rows.append(wrong_genre)
        try:
            return self.reply(200, {"Items": rows})
        except (BrokenPipeError, ConnectionResetError):
            if not held:
                raise
        finally:
            if held:
                with self.server.lock:
                    self.server.state["heldMovieFragment"] = "returned"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--provider", choices=["jellyfin", "emby"], default="jellyfin")
    parser.add_argument("--movie-filter-status", type=int, choices=[400, 403], default=None)
    parser.add_argument("--observe-legacy-post", action="store_true")
    parser.add_argument("--hold-first-movie-fragment", action="store_true")
    parser.add_argument("--category-matrix", action="store_true")
    filter_failures = parser.add_mutually_exclusive_group()
    filter_failures.add_argument("--denied-filter", choices=MATRIX_IDS)
    filter_failures.add_argument("--unsupported-filter", choices=MATRIX_IDS)
    args = parser.parse_args()
    if (args.denied_filter or args.unsupported_filter) and not args.category_matrix:
        parser.error("--denied-filter and --unsupported-filter require --category-matrix")
    if args.hold_first_movie_fragment and (args.provider != "emby" or args.movie_filter_status):
        parser.error("holding the first fragment requires a successful Emby fixture")
    with ThreadingHTTPServer(("127.0.0.1", args.port), Fixture) as server:
        server.provider = args.provider
        server.observe_legacy_post = args.observe_legacy_post
        server.hold_first_movie_fragment = args.hold_first_movie_fragment
        server.release_movie_fragment = Event()
        server.movie_filter_status = args.movie_filter_status
        server.category_matrix = args.category_matrix
        server.denied_filter = args.denied_filter
        server.unsupported_filter = args.unsupported_filter
        server.state = {"guideReads": [], "invalidRequests": 0, "tuneAttempts": [], "deleted": False}
        server.lock = Lock()
        print(f"http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
