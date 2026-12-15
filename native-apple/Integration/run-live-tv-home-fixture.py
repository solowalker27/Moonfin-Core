#!/usr/bin/env python3
"""Serve scoped availability, favorite channels and rolling HLS for the Live TV Home test."""

from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory
from threading import Lock
import time
from urllib.parse import parse_qs, urlsplit

source = run_path(Path(__file__).with_name("run-home-on-now-fixture.py"))
Base = source["OnNowFixture"]
channels = {channel["Id"]: channel for channel in source["CHANNELS"]}
lineup = (
    dict(channels["beta"], Name="Earlier Beta Channel", ChannelNumber="10.10"),
    dict(channels["alpha"], Name="Later Alpha Channel", ChannelNumber="10.2"),
)


class HomeLiveTVFixture(Base):
    def do_GET(self):
        target = urlsplit(self.path)
        query = parse_qs(target.query)
        if target.path == "/LiveTv/Channels":
            if not self.authenticated() or query.get("UserId") != ["viewer"]:
                return self.reply(401)
            has_probe_limit = query.get("Limit") == ["1"]
            probe_query = {"UserId": ["viewer"], "Limit": ["1"]}
            full_query = {"UserId": ["viewer"], "EnableUserData": ["true"], "AddCurrentProgram": ["true"]}
            if query != (probe_query if has_probe_limit else full_query):
                return self.reject()
            with self.server.lock:
                self.server.state["channelProbes" if has_probe_limit else "lineups"] += 1
                phase = self.server.state["phase"]
                items = []
                if phase != "unavailable":
                    for channel in lineup:
                        channel_id = channel["Id"]
                        if self.server.beta_revoked and channel_id == "beta":
                            continue
                        items.append(dict(channel,
                                          CurrentProgram=self.program(channel_id) if phase == "airing" else None,
                                          UserData={"IsFavorite": True}))
                if has_probe_limit:
                    items = items[:1]
            return self.reply(200, {"Items": items})
        if target.path == "/LiveTv/Programs/Recommended":
            if not self.authenticated():
                return self.reply(401)
            limit = query.get("Limit", [None])[0]
            if limit not in ("1", "15") or query != {"Limit": [limit], "IsAiring": ["true"]}:
                return self.reject()
            with self.server.lock:
                self.server.state["programProbes" if limit == "1" else "recommendations"] += 1
                items = []
                if self.server.state["phase"] == "airing":
                    items = [self.program("alpha")]
                    if not self.server.beta_revoked:
                        items.append(self.program("beta"))
                if limit == "1":
                    items = items[:1]
            return self.reply(200, {"Items": items})
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path).path
        if target.startswith("/fixture/phase/"):
            phase = target.rsplit("/", 1)[-1]
            if phase not in ("unavailable", "lineup", "airing"):
                return self.reject()
            with self.server.lock:
                self.server.state["phase"] = phase
            return self.reply(204)
        return super().do_POST()


if __name__ == "__main__":
    with TemporaryDirectory(prefix="moonfin-live-tv-home-hls-") as temporary:
        folder = Path(temporary)
        segments = source["shared"]["generate_segments"](folder)
        content = {segment: (folder / segment).read_bytes() for _, segment in segments}
    with ThreadingHTTPServer(("127.0.0.1", 0), HomeLiveTVFixture) as server:
        server.provider = "jellyfin"
        server.reject_close = False
        server.segments = segments
        server.media = content
        server.lock = Lock()
        server.favorites = {"alpha", "beta"}
        server.active = None
        server.clock = time.monotonic()
        now = datetime.now(timezone.utc)
        server.start = now - timedelta(minutes=5)
        server.end = now + timedelta(hours=1)
        server.airing_changed = server.beta_revoked = False
        server.state = dict(phase="airing", lifecycle=[], favoriteChanges=[], invalidRequests=0, recordingWrites=0,
                            recommendations=0, lineups=0, channelProbes=0, programProbes=0,
                            scheduleChecks=[], playbackScheduleChecks=[],
                            media={"alpha": 0, "beta": 0}, segments={"alpha": 0, "beta": 0},
                            artwork={"alpha": 0, "beta": 0})
        print(f"MOONFIN_LIVE_TV_HOME_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
