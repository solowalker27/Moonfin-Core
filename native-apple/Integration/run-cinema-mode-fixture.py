#!/usr/bin/env python3
"""Serve authenticated Jellyfin or Emby Cinema Mode intros, versions and playback reports."""

import argparse
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory
from threading import Lock
from urllib.parse import parse_qs, urlsplit


SHARED = run_path(Path(__file__).with_name("run-native-track-fixture.py"))
TOKEN = SHARED["TOKEN"]
FEATURE = "11111111111111111111111111111111"
RESUMED = "22222222222222222222222222222222"
PREROLL = "33333333333333333333333333333333"


def source(identifier, name):
    return {"Id": identifier, "Name": name, "Container": "mp4",
            "SupportsDirectPlay": True, "RunTimeTicks": 450_000_000}


def media(identifier, title, *versions, kind="Movie", position=0):
    return {
        "Id": identifier, "Name": title, "MediaType": "Video", "Type": kind, "RunTimeTicks": 450_000_000,
        "MediaSources": versions, "UserData": {"PlaybackPositionTicks": position, "PlayedPercentage": position / 4_500_000},
    }


TITLES = {
    FEATURE: media(FEATURE, "Cinema Feature", source("default-version", "Default Version"),
                   source("selected-version", "Selected Version")),
    RESUMED: media(RESUMED, "Resumed Feature", source("resumed-version", "Stored Version"), position=200_000_000),
    PREROLL: media(PREROLL, "Cinema Preview", source("preroll-version", "Preview Version"), kind="Trailer"),
}


class Fixture(SHARED["Fixture"]):
    def authorized(self):
        scheme = "Emby" if self.server.provider == "emby" else "MediaBrowser"
        return self.headers.get("Authorization", "").startswith(scheme + " ") and super().authorized()

    def do_GET(self):
        url = urlsplit(self.path)
        parts = url.path.strip("/").split("/")
        if url.path == "/fixture/cinema-state":
            with self.server.lock:
                return self.data({"introRequests": self.server.intro_requests, "events": self.server.events})
        if url.path == "/System/Info/Public":
            return self.data({"ServerName": "Cinema Mode Fixture"})
        if len(parts) == 3 and parts[0] == "Videos" and parts[2] == "stream":
            query = parse_qs(url.query)
            with self.server.lock:
                session = self.server.sessions.get(query.get("PlaySessionId", [""])[0])
            if session == (parts[1], query.get("MediaSourceId", [""])[0]) and query.get("api_key") == [TOKEN]:
                return self.serve_movie()
            return self.reply(401)
        if not self.authorized():
            return self.reply(401)
        if url.path == "/Users/Me":
            return self.data({"Id": "viewer", "Name": "Viewer"})
        if url.path == "/UserItems/Resume":
            return self.data({"Items": [TITLES[RESUMED]], "TotalRecordCount": 1})
        if parts[:3] == ["Users", "viewer", "Items"]:
            if len(parts) == 5 and parts[4] == "Intros":
                with self.server.lock:
                    self.server.intro_requests.append(parts[3])
                clips = [TITLES[PREROLL]] if parts[3] in (FEATURE, RESUMED) else []
                return self.data({"Items": clips, "TotalRecordCount": len(clips)})
            if len(parts) == 4 and parts[3] in TITLES:
                return self.data(TITLES[parts[3]])
            if parts[-1] == "Resume":
                return self.data({"Items": [TITLES[RESUMED]], "TotalRecordCount": 1})
            if parts[-1] == "Latest":
                return self.data([TITLES[FEATURE], TITLES[RESUMED]])
            if len(parts) == 3:
                return self.data({"Items": [TITLES[FEATURE], TITLES[RESUMED]], "TotalRecordCount": 2})
        if url.path == "/Users/viewer/Views":
            return self.data({"Items": [], "TotalRecordCount": 0})
        self.reply(404)

    def do_POST(self):
        url = urlsplit(self.path)
        parts = url.path.strip("/").split("/")
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or "{}")
        if url.path == "/Users/AuthenticateByName" and body == {"Username": "viewer", "Pw": ""}:
            return self.data({"AccessToken": TOKEN, "User": {"Id": "viewer", "Name": "Viewer"}})
        if not self.authorized():
            return self.reply(401)
        if len(parts) == 3 and parts[0] == "Items" and parts[2] == "PlaybackInfo" and parts[1] in TITLES:
            movie = TITLES[parts[1]]
            preferred = body.get("MediaSourceId")
            selection = next((version for version in movie["MediaSources"] if preferred in (None, version["Id"])), None)
            if selection is None:
                return self.reply(400)
            with self.server.lock:
                identifier = f"playback-{len(self.server.sessions) + 1}"
                self.server.sessions[identifier] = (movie["Id"], selection["Id"])
            return self.data({"PlaySessionId": identifier, "MediaSources": [selection]})

        phases = {"/Sessions/Playing": "start", "/Sessions/Playing/Progress": "progress",
                  "/Sessions/Playing/Stopped": "stop"}
        if url.path in phases:
            with self.server.lock:
                expected = self.server.sessions.get(body.get("PlaySessionId"))
                received = (body.get("ItemId"), body.get("MediaSourceId"))
                if expected != received:
                    return self.reply(400)
                self.server.events.append({"phase": phases[url.path], "item": received[0], "source": received[1]})
            return self.reply(204)
        self.reply(404)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("provider", nargs="?", choices=("jellyfin", "emby"), default="jellyfin")
    options = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-cinema-") as work:
        movie = SHARED["fixture_media"](Path(work))
        with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
            server.movie = movie
            server.provider = options.provider
            server.lock = Lock()
            server.sessions = {}
            server.intro_requests = []
            server.events = []
            print(f"MOONFIN_CINEMA_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
