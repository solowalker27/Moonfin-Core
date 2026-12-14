#!/usr/bin/env python3
"""Serve a bounded authorized Continue Listening row and a real resumable WAV."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import parse_qs, urlsplit

shared = run_path(Path(__file__).with_name("run-audiobook-chapters-fixture.py"))
Base = shared["Fixture"]
BOOK_ID = shared["BOOK_ID"]
MEDIA = shared["book"]
POSITION = 160_000_000
SECOND_ID = "fixture-listening-second"


def saved_title(with_chapters=False):
    item = MEDIA(include_chapters=with_chapters, kind="chaptered-music")
    item["UserData"] = {"PlaybackPositionTicks": POSITION, "Played": False,
                        "LastPlayedDate": "2025-04-03T12:34:56Z"}
    return item


class ListeningFixture(Base):
    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/_fixture/listening":
            with self.server.state_lock:
                return self.json(200, {"offsets": self.server.offsets, "starts": self.server.starts,
                                       "playbackInfo": self.server.playback_info, "streams": self.server.counts.get("streams", 0)})
        if target.path == "/UserItems/Resume":
            if not self.authorized():
                return self.json(401, {})
            query = parse_qs(target.query)
            if query.get("MediaTypes") != ["Audio"]:
                return self.json(200, {"Items": [], "TotalRecordCount": 0})
            expected_fields = {"Artists", "UserData"}
            if not expected_fields.issubset(query.get("Fields", [""])[0].split(",")):
                return self.json(422, {})
            offset = int(query.get("StartIndex", ["0"])[0])
            with self.server.state_lock:
                self.server.offsets.append(offset)
            if offset == 0:
                wrong = {"Id": "fixture-listening-video", "Name": "Unexpected Movie", "Type": "Movie",
                         "MediaType": "Video", "UserData": {"PlaybackPositionTicks": POSITION}}
                finished = deepcopy(saved_title())
                finished.update({"Id": "fixture-listening-finished", "Name": "Finished Audio"})
                finished["UserData"]["Played"] = True
                return self.json(200, {"Items": [saved_title(), wrong, finished], "TotalRecordCount": 4})
            if offset == 3:
                second = saved_title()
                second.update({"Id": SECOND_ID, "Name": "Second Listening Title"})
                return self.json(200, {"Items": [second], "TotalRecordCount": 4})
            return self.json(422, {})
        if target.path == f"/Users/viewer/Items/{BOOK_ID}" and self.authorized():
            return self.json(200, saved_title(with_chapters=True))
        if target.path.endswith("/Latest") and self.authorized():
            return self.json(200, [])
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path not in {f"/Items/{BOOK_ID}/PlaybackInfo", "/Sessions/Playing"} or not self.authorized():
            return super().do_POST()
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
        with self.server.state_lock:
            if path.endswith("/PlaybackInfo"):
                self.server.playback_info += 1
            else:
                self.server.starts.append({"id": payload.get("ItemId"), "ticks": payload.get("PositionTicks")})
        if path.endswith("/PlaybackInfo"):
            return self.json(200, {"MediaSources": [shared["MUSIC"]], "PlaySessionId": "audiobook-session"})
        return self.json(200, {})


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), ListeningFixture) as server:
        server.scheme = "MediaBrowser"
        server.state_lock = Lock()
        server.offline = False
        server.counts = {}
        server.has_places = False
        server.kind = "chaptered-music"
        server.audio_data = shared["media"](shared["MUSIC_RUNTIME"])
        server.offsets = []
        server.starts = []
        server.playback_info = 0
        print(f"MOONFIN_HOME_LISTENING_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
