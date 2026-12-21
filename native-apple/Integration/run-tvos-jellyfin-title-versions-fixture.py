#!/usr/bin/env python3
"""Serve exact authorized Jellyfin title editions and source-time reports on Apple TV."""

import json
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
import signal
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock
from urllib.parse import parse_qs, urlsplit


SHARED = run_path(Path(__file__).with_name("run-native-track-fixture.py"))
TOKEN = SHARED["TOKEN"]
ITEM = SHARED["ITEM"]
USER = "viewer"
STANDARD = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
EXTENDED = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
RUNTIME = 450_000_000


def source(identifier, name, bitrate):
    return {"Id": identifier, "Name": name, "Container": "mp4", "Bitrate": bitrate,
            "SupportsDirectPlay": True, "RunTimeTicks": RUNTIME}


SOURCES = {STANDARD: source(STANDARD, "Theatrical Cut", 1_500_000),
           EXTENDED: source(EXTENDED, "Extended Cut", 2_500_000)}
TITLE = {"Id": ITEM, "Name": "Edition Showcase", "Type": "Movie", "MediaType": "Video",
         "Overview": "Two authorized cuts of the same feature.", "RunTimeTicks": RUNTIME,
         "MediaSources": list(SOURCES.values()), "UserData": {"PlaybackPositionTicks": 60_000_000}}


def media(path, color, frequency):
    subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi", "-i",
                    f"color={color}:s=320x180:r=24", "-f", "lavfi", "-i",
                    f"sine=frequency={frequency}:sample_rate=44100", "-t", "45", "-c:v", "libx264", "-preset",
                    "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart", str(path)], check=True)
    return path.read_bytes()


class VersionsFixture(SHARED["Fixture"]):
    def authorized(self):
        return self.headers.get("Authorization", "").startswith("MediaBrowser ") and super().authorized()

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if route.path == "/fixture/title-versions":
            with self.server.lock:
                return self.data({"events": list(self.server.events)})
        if route.path == "/System/Info/Public":
            return self.data({"ServerName": "Jellyfin Editions Fixture"})
        if route.path == f"/Videos/{ITEM}/stream":
            source_id = query.get("MediaSourceId", [None])[0]
            session = query.get("PlaySessionId", [None])[0]
            with self.server.lock:
                allowed = (source_id in SOURCES and self.server.sessions.get(session) == source_id
                           and query.get("api_key") == [TOKEN] and query.get("Static") == ["true"])
                if allowed and self.command == "GET":
                    self.server.events.append({"event": "stream", "source": source_id, "session": session})
            return self.serve_movie(self.server.versions[source_id]) if allowed else self.reply(401)
        if not self.authorized():
            return self.reply(401)
        if route.path == f"/Plugins/Edl/ByItem/{ITEM}":
            source_id = query.get("mediaSourceId", [None])[0]
            if source_id not in SOURCES:
                return self.reply(422)
            with self.server.lock:
                self.server.events.append({"event": "edl", "source": source_id})
            return self.reply(200, b"4 9 0\n", "text/plain") if source_id == EXTENDED else self.reply(404)
        if route.path == "/Users/Me":
            return self.data({"Id": USER, "Name": "Viewer"})
        if route.path == f"/Users/{USER}/Items/{ITEM}":
            return self.data(TITLE)
        if route.path in (f"/Users/{USER}/Items", f"/Users/{USER}/Items/Resume", "/UserItems/Resume"):
            return self.data({"Items": [TITLE], "TotalRecordCount": 1})
        if route.path == f"/Users/{USER}/Items/Latest":
            return self.data([TITLE])
        return super().do_GET()

    def do_POST(self):
        route = urlsplit(self.path)
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or "{}")
        if route.path == "/Users/AuthenticateByName" and body == {"Username": USER, "Pw": ""}:
            return self.data({"AccessToken": TOKEN, "User": {"Id": USER, "Name": "Viewer"}})
        if not self.authorized():
            return self.reply(401)
        if route.path == f"/Items/{ITEM}/PlaybackInfo":
            source_id = body.get("MediaSourceId")
            if (source_id not in (None, *SOURCES) or body.get("UserId") != USER
                    or parse_qs(route.query).get("userId") != [USER] or not body.get("EnableDirectPlay")):
                return self.reply(422)
            with self.server.lock:
                session = f"edition-playback-{len(self.server.sessions) + 1}"
                self.server.sessions[session] = source_id or STANDARD
                self.server.events.append({"event": "negotiate", "source": source_id, "session": session})
            return self.data({"PlaySessionId": session, "MediaSources": list(SOURCES.values())})
        events = {"/Sessions/Playing": "start", "/Sessions/Playing/Progress": "progress", "/Sessions/Playing/Stopped": "stop"}
        if route.path in events:
            source_id, session = body.get("MediaSourceId"), body.get("PlaySessionId")
            with self.server.lock:
                if source_id not in SOURCES or self.server.sessions.get(session) != source_id or body.get("ItemId") != ITEM:
                    return self.reply(422)
                self.server.events.append({"event": events[route.path], "source": source_id, "session": session,
                                           "ticks": body.get("PositionTicks")})
            return self.reply(204)
        return self.reply(404)


def main():
    def stop(signum, _):
        raise SystemExit(signum)

    signal.signal(signal.SIGTERM, stop)
    with TemporaryDirectory(prefix="moonfin-tv-title-versions-") as folder:
        scratch = Path(folder)
        with ThreadingHTTPServer(("127.0.0.1", 0), VersionsFixture) as server:
            server.versions = {STANDARD: media(scratch / "theatrical.mp4", "navy", 440),
                               EXTENDED: media(scratch / "extended.mp4", "teal", 880)}
            server.lock = Lock()
            server.sessions = {}
            server.events = []
            print(f"MOONFIN_TV_JELLYFIN_TITLE_VERSIONS=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
