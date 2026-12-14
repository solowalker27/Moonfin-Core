#!/usr/bin/env python3
"""Exercise verified split and merged Home placement with actual Jellyfin shelf content."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import urlsplit

shared = run_path(Path(__file__).with_name("run-home-activity-order-fixture.py"))
Base = shared["Base"]
FIELD = "mergeContinueWatchingNextUp"
ORIGINAL = deepcopy(shared["ORIGINAL"])
RESUME = deepcopy(ORIGINAL[2])
NEXT_UP = deepcopy(ORIGINAL[3])
ALPHA = deepcopy(ORIGINAL[1])
RANKS = [8, 9, 19]
RESUME_FILM = {"Id": "fixture-resume", "Name": "Resume Fixture Film", "Type": "Movie",
               "RunTimeTicks": 9000000000, "UserData": {"PlaybackPositionTicks": 2700000000, "Played": False}}
NEXT_EPISODE = {"Id": "fixture-next", "Name": "A New Episode", "Type": "Episode",
                "SeriesId": "fixture-series", "SeriesName": "Next Up Fixture Series",
                "RunTimeTicks": 12000000000, "UserData": {"PlaybackPositionTicks": 0, "Played": False}}


def section_order(order, merged):
    rows = deepcopy(ORIGINAL)
    sources = {"resume": RESUME, "nextup": NEXT_UP, "alpha": ALPHA}
    for index, kind in enumerate(order):
        rows[index + 1] = deepcopy(sources[kind])
        rows[index + 1]["order"] = RANKS[index]
        if kind == "nextup":
            rows[index + 1]["enabled"] = not merged
    return rows


class PeerActivityOrderFixture(Base):
    def do_GET(self):
        path = urlsplit(self.path).path
        if path.startswith("/fixture/"):
            with self.server.lock:
                if path == "/fixture/state":
                    return self.respond({"reads": self.server.reads, "writes": self.server.writes,
                                         "races": self.server.races, "merged": self.server.merged})
                self.server.advance = False
                if path == "/fixture/split":
                    self.server.sections = section_order(["resume", "alpha", "nextup"], merged=False)
                    self.server.merged = False
                elif path in {"/fixture/inherited", "/fixture/raced", "/fixture/merged"}:
                    self.server.sections = section_order(["alpha", "resume", "nextup"], merged=True)
                    self.server.merged = None if path.endswith("inherited") else True
                elif path == "/fixture/original":
                    self.server.sections = section_order(["resume", "nextup", "alpha"], merged=True)
                    self.server.merged = True
                else:
                    return self.respond({}, 404)
                self.server.phase = path.removeprefix("/fixture/")
                self.server.revision += 1
                return self.respond({"armed": True})

        if path in {"/UserItems/Resume", "/Shows/NextUp"}:
            if not self.authorized():
                return self.respond({}, 401)
            item = RESUME_FILM if path == "/UserItems/Resume" else NEXT_EPISODE
            return self.respond({"Items": [item], "TotalRecordCount": 1, "StartIndex": 0})

        if path not in {"/Moonfin/Settings", "/Moonfin/Settings/Resolved/mobile"}:
            return super().do_GET()
        if not self.authorized():
            return self.respond({}, 401)
        with self.server.lock:
            if self.server.advance and not path.endswith("/Resolved/mobile"):
                self.server.merged = False
                self.server.advance = False
                self.server.races += 1
            mobile = {"homeSections": self.server.sections, "appearance": "preserve"}
            if self.server.merged is not None:
                mobile[FIELD] = self.server.merged
            if path.endswith("/Resolved/mobile"):
                self.server.reads += 1
                if self.server.phase == "raced":
                    self.server.advance = True
                return self.respond({FIELD: True, **mobile})
            return self.respond({"lastUpdated": self.server.revision, "global": {FIELD: True, "extra": ["keep"]},
                                 "mobile": mobile})

    def do_POST(self):
        if urlsplit(self.path).path != "/Moonfin/Settings/Profile/mobile":
            return super().do_POST()
        if not self.authorized():
            return self.respond({}, 401)
        with self.server.lock:
            self.server.writes += 1
        return self.respond({}, 422)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), PeerActivityOrderFixture) as server:
        server.lock = Lock()
        server.sections = section_order(["resume", "nextup", "alpha"], merged=False)
        server.revision = 800
        server.reads = server.writes = server.races = 0
        server.phase = "initial"
        server.merged = False
        server.advance = False
        print(f"MOONFIN_HOME_ROW_PEER_ACTIVITY_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
