#!/usr/bin/env python3
"""Serve authenticated Jellyfin or Emby Cinema Mode intros, versions and playback reports."""

import argparse
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory
from threading import Event, Lock
from urllib.parse import parse_qs, urlsplit


SHARED = run_path(Path(__file__).with_name("run-native-track-fixture.py"))
TOKEN = SHARED["TOKEN"]
FEATURE = "11111111111111111111111111111111"
RESUMED = "22222222222222222222222222222222"
PREROLL = "33333333333333333333333333333333"
TV_DEFAULT = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
TV_SELECTED = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
TV_PREROLL = "cccccccccccccccccccccccccccccccc"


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
    def record(self, kind, item, source, session, **details):
        self.server.transport.append({"kind": kind, "item": item, "source": source, "session": session, **details})

    def log_request(self, code="-", size="-"):
        self.log_message('"%s %s %s" %s %s', self.command, urlsplit(self.path).path, self.request_version, code, size)

    def authorized(self):
        scheme = "Emby" if self.server.provider == "emby" else "MediaBrowser"
        return self.headers.get("Authorization", "").startswith(scheme + " ") and super().authorized()

    def do_GET(self):
        url = urlsplit(self.path)
        parts = url.path.strip("/").split("/")
        if self.server.apple_tv and url.path == "/fixture/cinema-transport":
            with self.server.lock:
                return self.data({"intros": self.server.intro_requests, "transport": self.server.transport})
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
                if self.server.apple_tv:
                    with self.server.lock:
                        self.record("media", *session, query["PlaySessionId"][0])
                return self.serve_movie()
            return self.reply(401)
        if not self.authorized():
            return self.reply(401)
        if self.server.apple_tv and len(parts) == 4 and parts[:3] == ["Plugins", "Edl", "ByItem"]:
            edition = parse_qs(url.query).get("mediaSourceId", [""])[0]
            with self.server.lock:
                self.record("edl", parts[3], edition, None)
            if parts[3] == FEATURE and edition == TV_SELECTED:
                return self.reply(200, b"0 6 0\n", "text/plain")
            return self.reply(404)
        if url.path in {"/Users/Me", "/Users/viewer"}:
            return self.data({"Id": "viewer", "Name": "Viewer"})
        if url.path == "/UserItems/Resume":
            return self.data({"Items": [self.server.titles[RESUMED]], "TotalRecordCount": 1})
        if parts[:3] == ["Users", "viewer", "Items"]:
            if len(parts) == 5 and parts[4] == "Intros":
                with self.server.lock:
                    self.server.intro_requests.append(parts[3])
                clips = [self.server.titles[PREROLL]] if parts[3] in (FEATURE, RESUMED) else []
                return self.data({"Items": clips, "TotalRecordCount": len(clips)})
            if len(parts) == 4 and parts[3] in self.server.titles:
                return self.data(self.server.titles[parts[3]])
            if parts[-1] == "Resume":
                return self.data({"Items": [self.server.titles[RESUMED]], "TotalRecordCount": 1})
            if parts[-1] == "Latest":
                return self.data([self.server.titles[FEATURE]] if self.server.apple_tv
                                 else [self.server.titles[FEATURE], self.server.titles[RESUMED]])
            if len(parts) == 3:
                return self.data({"Items": [self.server.titles[FEATURE], self.server.titles[RESUMED]], "TotalRecordCount": 2})
        if url.path == "/Users/viewer/Views":
            return self.data({"Items": [], "TotalRecordCount": 0})
        self.reply(404)

    def do_POST(self):
        url = urlsplit(self.path)
        parts = url.path.strip("/").split("/")
        if self.server.apple_tv and url.path == "/fixture/release-preroll-stop":
            self.server.release_stop.set()
            return self.reply(204)
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or "{}")
        if url.path == "/Users/AuthenticateByName" and body == {"Username": "viewer", "Pw": ""}:
            return self.data({"AccessToken": TOKEN, "User": {"Id": "viewer", "Name": "Viewer"}})
        if not self.authorized():
            return self.reply(401)
        if len(parts) == 3 and parts[0] == "Items" and parts[2] == "PlaybackInfo" and parts[1] in self.server.titles:
            movie = self.server.titles[parts[1]]
            preferred = body.get("MediaSourceId")
            selection = next((version for version in movie["MediaSources"] if preferred in (None, version["Id"])), None)
            if selection is None:
                return self.reply(400)
            with self.server.lock:
                identifier = f"playback-{len(self.server.sessions) + 1}"
                self.server.sessions[identifier] = (movie["Id"], selection["Id"])
                if self.server.apple_tv:
                    self.record("negotiate", movie["Id"], selection["Id"], identifier)
            return self.data({"PlaySessionId": identifier, "MediaSources": [selection]})

        phases = {"/Sessions/Playing": "start", "/Sessions/Playing/Progress": "progress",
                  "/Sessions/Playing/Stopped": "stop"}
        if url.path in phases:
            phase = phases[url.path]
            session = body.get("PlaySessionId")
            received = (body.get("ItemId"), body.get("MediaSourceId"))
            with self.server.lock:
                if self.server.sessions.get(session) != received:
                    return self.reply(400)
            if self.server.apple_tv and phase == "stop" and received[0] == PREROLL:
                with self.server.lock:
                    self.record("stop-request", *received, session)
                if not self.server.release_stop.wait(timeout=30):
                    return self.reply(503)
                if self.server.reject_stop:
                    with self.server.lock:
                        self.record("stop-rejected", *received, session)
                    return self.reply(409)
            with self.server.lock:
                self.server.events.append({"phase": phase, "item": received[0], "source": received[1]})
                if self.server.apple_tv:
                    self.record(phase, *received, session, ticks=body.get("PositionTicks"), paused=body.get("IsPaused"))
            return self.reply(204)
        self.reply(404)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("provider", nargs="?", choices=("jellyfin", "emby"), default="jellyfin")
    parser.add_argument("--apple-tv", choices=("accept-stop", "reject-stop"))
    options = parser.parse_args()
    if options.apple_tv and options.provider != "jellyfin":
        parser.error("The Apple TV Cinema Mode scenario uses Jellyfin.")
    with TemporaryDirectory(prefix="moonfin-cinema-") as work:
        movie = SHARED["fixture_media"](Path(work))
        with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
            server.movie = movie
            server.apple_tv = options.apple_tv is not None
            server.reject_stop = options.apple_tv == "reject-stop"
            server.release_stop = Event()
            server.transport = []
            server.titles = TITLES
            if server.apple_tv:
                # The TV test keeps exactly one eligible Home hero and uses GUIDs for the Jellyfin EDL route.
                server.titles = {
                    FEATURE: media(FEATURE, "Cinema Feature", source(TV_DEFAULT, "Default Version"),
                                   source(TV_SELECTED, "Selected Version")),
                    RESUMED: TITLES[RESUMED],
                    PREROLL: media(PREROLL, "Cinema Preview", source(TV_PREROLL, "Preview Version"), kind="Trailer"),
                }
            server.provider = options.provider
            server.lock = Lock()
            server.sessions = {}
            server.intro_requests = []
            server.events = []
            print(f"MOONFIN_CINEMA_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
