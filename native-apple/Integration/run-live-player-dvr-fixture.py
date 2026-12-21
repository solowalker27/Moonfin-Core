#!/usr/bin/env python3
"""Serve strict authenticated in-player DVR routes and a real rolling HLS stream."""

import argparse
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory
from threading import Lock
import time
from urllib.parse import parse_qs, urlsplit


DVR = run_path(Path(__file__).with_name("run-dvr-series-fixture.py"))
generate_segments = run_path(Path(__file__).with_name("run-live-hls-fixture.py"))["generate_segments"]
TOKEN = DVR["TOKEN"]
CHANNEL = "channel"
SESSION = "dvr-live-session"
SOURCE = "dvr-live-source"
TUNER = "dvr-live-tuner"
TIMER_ROUTE = "/LiveTv/Timers"
SERIES_ROUTE = "/LiveTv/SeriesTimers"


class Fixture(DVR["Fixture"]):
    def send_media(self, payload, mime):
        with self.server.lock:
            self.server.state["mediaReads"] += 1
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        try:
            self.wfile.write(payload)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if route.path == "/fixture/state":
            with self.server.lock:
                return self.reply(200, self.server.state)
        if route.path == "/live/index.m3u8":
            if any(query.get(key) != [value] for key, value in (
                ("api_key", TOKEN), ("MediaSourceId", SOURCE), ("PlaySessionId", SESSION), ("LiveStreamId", TUNER)
            )):
                return self.reply(401)
            count = 40
            with self.server.lock:
                if self.server.begin is None:
                    self.server.begin = time.monotonic()
                start = min(int((time.monotonic() - self.server.begin) / 2), len(self.server.segments) - count)
            lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:2",
                     f"#EXT-X-MEDIA-SEQUENCE:{start}", "#EXT-X-INDEPENDENT-SEGMENTS"]
            for duration, segment in self.server.segments[start:start + count]:
                lines.extend([f"#EXTINF:{duration},", f"/live/{segment}?api_key={TOKEN}"])
            return self.send_media(("\n".join(lines) + "\n").encode(), "application/vnd.apple.mpegurl")
        if route.path.startswith("/live/"):
            segment = self.server.media.get(Path(route.path).name)
            if segment is None or query.get("api_key") != [TOKEN]:
                return self.reply(404)
            return self.send_media(segment, "video/mp2t")
        if route.path in ("/LiveTv/Programs", TIMER_ROUTE, TIMER_ROUTE + "/Defaults") and not self.authenticated():
            return self.reply(401)
        with self.server.lock:
            if route.path == "/LiveTv/Programs":
                if query.get("ChannelIds") != [CHANNEL] or query.get("UserId") != ["viewer"]:
                    return self.reply(422)
                program = dict(self.server.program)
                if self.server.new_airing:
                    program.update(Id="new", Name="New Airing")
                    program.pop("SeriesTimerId", None)
                    if "series:new:NewOnly" in self.server.state["actions"] and "cancelSeries:new-series" not in self.server.state["actions"]:
                        program["SeriesTimerId"] = "new-series"
                return self.reply(200, {"Items": [program]})
            if route.path == TIMER_ROUTE:
                if query.get("UserId") != ["viewer"]:
                    return self.reply(422)
                active = [] if self.server.state["actions"] else [
                    {"Id": "pending", "ProgramId": "original", "Status": "New"},
                    {"Id": "active", "ProgramId": "original", "SeriesTimerId": "original-series", "Status": "InProgress"},
                ]
                active.append({"Id": "inactive", "ProgramId": "original", "Status": "Cancelled"})
                return self.reply(200, {"Items": active})
            if route.path == TIMER_ROUTE + "/Defaults":
                program = query.get("ProgramId")
                if not self.server.new_airing and program == ["original"] and self.server.state["actions"] == ["cancel:active"]:
                    self.server.new_airing = True
                elif not self.server.new_airing or program != ["new"]:
                    return self.reply(422)
                return self.reply(200, {"ProgramId": program[0], "ChannelId": CHANNEL, "PrePaddingSeconds": 90})
        return super().do_GET()

    def do_POST(self):
        route = urlsplit(self.path)
        if route.path == "/Users/AuthenticateByName":
            return super().do_POST()
        if not self.authenticated():
            return self.reply(401)
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or "{}")
        with self.server.lock:
            state = self.server.state
            if route.path == f"/Items/{CHANNEL}/PlaybackInfo":
                if payload.get("AutoOpenLiveStream") is not True or payload.get("UserId") != "viewer":
                    return self.reply(422)
                state["negotiations"] += 1
                return self.reply(200, {"PlaySessionId": SESSION, "MediaSources": [{
                    "Id": SOURCE, "LiveStreamId": TUNER, "DirectStreamUrl": "/live/index.m3u8",
                    "SupportsDirectStream": True, "Container": "ts",
                }]})
            if route.path.startswith("/Sessions/Playing"):
                reported_tuner = None if route.path.endswith("/Stopped") else TUNER
                if any(payload.get(key) != value for key, value in (
                    ("ItemId", CHANNEL), ("PlaySessionId", SESSION), ("LiveStreamId", reported_tuner), ("MediaSourceId", SOURCE)
                )):
                    return self.reply(422)
                state["reports"].append({"position": payload["PositionTicks"], "paused": payload["IsPaused"]})
                if route.path == "/Sessions/Playing":
                    state["started"] += 1
                if route.path == "/Sessions/Playing/Stopped":
                    state["stopped"] += 1
                return self.reply(204)
            if route.path == "/LiveStreams/Close" and parse_qs(route.query).get("LiveStreamId") == [TUNER]:
                state["tunersClosed"] += 1
                return self.reply(204)
            if route.path == SERIES_ROUTE and self.server.new_airing and state["actions"] == ["cancel:active"] and payload == {
                "ProgramId": "new", "ChannelId": CHANNEL, "PrePaddingSeconds": 90, "RecordNewOnly": True,
                "SkipEpisodesInLibrary": True,
            }:
                state["actions"].append("series:new:NewOnly")
                return self.reply(204)
            if route.path == TIMER_ROUTE and self.server.new_airing and state["actions"] == [
                "cancel:active", "series:new:NewOnly", "cancelSeries:new-series"
            ] and payload == {"ProgramId": "new", "ChannelId": CHANNEL, "PrePaddingSeconds": 90}:
                state["actions"].append("record:new")
                return self.reply(204)
            if route.path in (TIMER_ROUTE, SERIES_ROUTE):
                state["rejectedWrites"] += 1
                return self.reply(422)
        return self.reply(404)

    def do_DELETE(self):
        if not self.authenticated():
            return self.reply(401)
        with self.server.lock:
            actions = self.server.state["actions"]
            path = urlsplit(self.path).path
            if path == TIMER_ROUTE + "/active" and not actions:
                actions.append("cancel:active")
            elif path == SERIES_ROUTE + "/new-series" and actions == ["cancel:active", "series:new:NewOnly"]:
                actions.append("cancelSeries:new-series")
            else:
                self.server.state["rejectedWrites"] += 1
                return self.reply(422)
        return self.reply(204)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("provider", choices=["jellyfin", "emby"])
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-player-dvr-") as temp:
        folder = Path(temp)
        segments = generate_segments(folder)
        with ThreadingHTTPServer(("127.0.0.1", args.port), Fixture) as server:
            server.provider = args.provider
            server.segments = segments
            server.media = {segment: (folder / segment).read_bytes() for _, segment in segments}
            server.begin = None
            server.lock = Lock()
            server.new_airing = False
            server.state = dict(actions=[], rejectedWrites=0, started=0, stopped=0, mediaReads=0, tunersClosed=0,
                                negotiations=0, reports=[])
            now = datetime.now(timezone.utc)
            server.program = {
                "Id": "original", "ChannelId": CHANNEL, "Name": "Original Airing", "IsSeries": True,
                "SeriesTimerId": "original-series",
                "StartDate": (now - timedelta(minutes=5)).isoformat(),
                "EndDate": (now + timedelta(hours=1)).isoformat(),
            }
            print(f"http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
