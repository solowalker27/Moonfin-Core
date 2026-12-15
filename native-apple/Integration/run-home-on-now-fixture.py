#!/usr/bin/env python3
"""Serve authorized Home On Now listings, rejection phases and signed HLS tuning."""

from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory
from threading import Lock
import time
from urllib.parse import parse_qs, urlsplit

shared = run_path(Path(__file__).with_name("run-live-channel-picker-fixture.py"))
Base = shared["Fixture"]
CHANNELS = shared["CHANNELS"]


class OnNowFixture(Base):
    def media_response(self, channel, contents, mime):
        if mime == "video/mp2t":
            with self.server.lock:
                self.server.state["segments"][channel] += 1
        return super().media_response(channel, contents, mime)

    def do_GET(self):
        target = urlsplit(self.path)
        query = parse_qs(target.query)
        if target.path == "/LiveTv/Programs/Recommended":
            if not self.authenticated():
                return self.reply(401)
            is_probe = query == {"Limit": ["1"], "IsAiring": ["true"]}
            if not is_probe and query != {"Limit": ["15"], "IsAiring": ["true"]}:
                return self.reject()
            with self.server.lock:
                self.server.state["programProbes" if is_probe else "recommendations"] += 1
                alpha = self.programs("alpha")
                beta = self.program("beta")
                unknown = {**beta, "Id": "unknown-program", "Name": "Unlisted Program", "ChannelId": "unlisted"}
                items = [alpha[1]] if is_probe else [alpha[0], alpha[1], beta, alpha[2], unknown]
            return self.reply(200, {"Items": items})
        if target.path == "/LiveTv/Channels":
            if not self.authenticated() or query.get("UserId") != ["viewer"]:
                return self.reply(401)
            is_probe = query == {"Limit": ["1"], "UserId": ["viewer"]}
            if not is_probe and (query.get("EnableUserData") != ["true"] or query.get("AddCurrentProgram") != ["true"]):
                return self.reject()
            with self.server.lock:
                self.server.state["channelProbes" if is_probe else "lineups"] += 1
                channels = [dict(channel, CurrentProgram=self.program(channel["Id"]),
                                 UserData={"IsFavorite": channel["Id"] in self.server.favorites})
                            for channel in CHANNELS if not (self.server.beta_revoked and channel["Id"] == "beta")]
                return self.reply(200, {"Items": channels[:1] if is_probe else channels})
        if target.path == "/LiveTv/Programs":
            key = "scheduleChecks" if query.get("EnableTotalRecordCount") == ["false"] else "playbackScheduleChecks"
            with self.server.lock:
                self.server.state[key].append(query.get("ChannelIds", [""])[0])
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/fixture/revoke-beta":
            with self.server.lock:
                self.server.beta_revoked = True
                return self.reply(204)
        return super().do_POST()


if __name__ == "__main__":
    with TemporaryDirectory(prefix="moonfin-home-on-now-hls-") as temp:
        folder = Path(temp)
        segments = shared["generate_segments"](folder)
        content = {segment: (folder / segment).read_bytes() for _, segment in segments}
    with ThreadingHTTPServer(("127.0.0.1", 0), OnNowFixture) as server:
        server.provider = "jellyfin"
        server.reject_close = False
        server.segments = segments
        server.media = content
        server.lock = Lock()
        server.favorites = {"alpha"}
        server.active = None
        server.clock = time.monotonic()
        now = datetime.now(timezone.utc)
        server.airing_changed = server.beta_revoked = False
        server.start = now - timedelta(minutes=5)
        server.end = now + timedelta(hours=1)
        server.state = dict(lifecycle=[], favoriteChanges=[], invalidRequests=0, recordingWrites=0,
                            recommendations=0, lineups=0, channelProbes=0, programProbes=0,
                            scheduleChecks=[], playbackScheduleChecks=[],
                            media={"alpha": 0, "beta": 0}, segments={"alpha": 0, "beta": 0},
                            artwork={"alpha": 0, "beta": 0})
        print(f"MOONFIN_HOME_ON_NOW_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
