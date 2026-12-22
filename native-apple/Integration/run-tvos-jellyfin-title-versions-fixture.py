#!/usr/bin/env python3
"""Serve exact authorized Jellyfin title editions, audio renditions, and source-time reports."""

import argparse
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
AUDIO = {
    STANDARD: [(1, "Theatrical English", "eng", 440), (13, "Theatrical German", "ger", 550)],
    EXTENDED: [(7, "Extended English", "eng", 660), (13, "Extended Japanese", "jpn", 880)],
}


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
        if route.path in (f"/Videos/{ITEM}/stream", f"/Videos/{ITEM}/audio.mp4"):
            source_id = query.get("MediaSourceId", [None])[0]
            session = query.get("PlaySessionId", [None])[0]
            selected = route.path.endswith("/audio.mp4")
            audio = query.get("AudioStreamIndex", [""])[0]
            if selected:
                index = int(audio) if audio.isdecimal() else None
                rendition = self.server.audio_media.get((source_id, index))
                matches_route = "Static" not in query
            else:
                index = None
                rendition = self.server.versions.get(source_id)
                matches_route = query.get("Static") == ["true"] and not audio
            with self.server.lock:
                allowed = (matches_route and rendition is not None and self.server.sessions.get(session) == (source_id, index)
                           and query.get("api_key") == [TOKEN]
                           and "SubtitleStreamIndex" not in query)
                if allowed and self.command == "GET":
                    self.server.events.append({"event": "stream", "source": source_id, "session": session, "audio": index})
            return self.serve_movie(rendition) if allowed else self.reply(401)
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
            return self.data(self.server.title)
        if route.path in (f"/Users/{USER}/Items", f"/Users/{USER}/Items/Resume", "/UserItems/Resume"):
            return self.data({"Items": [self.server.title], "TotalRecordCount": 1})
        if route.path == f"/Users/{USER}/Items/Latest":
            return self.data([self.server.title])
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
            audio = body.get("AudioStreamIndex")
            if (source_id not in (None, *SOURCES) or body.get("UserId") != USER
                    or parse_qs(route.query).get("userId") != [USER] or "SubtitleStreamIndex" in body):
                return self.reply(422)
            if audio is None:
                if body.get("EnableDirectPlay") is not True:
                    return self.reply(422)
                sources = list(self.server.sources.values())
            else:
                if ((source_id, audio) not in self.server.audio_media or body.get("EnableDirectPlay") is not False
                        or body.get("EnableDirectStream") is not False):
                    return self.reply(422)
                sources = [{**self.server.sources[source_id], "SupportsDirectPlay": False,
                            "TranscodingUrl": f"/Videos/{ITEM}/audio.mp4?VideoCodec=copy&AudioCodec=aac"}]
            with self.server.lock:
                session = f"edition-playback-{len(self.server.sessions) + 1}"
                self.server.sessions[session] = (source_id or STANDARD, audio)
                self.server.events.append({"event": "negotiate", "source": source_id, "session": session, "audio": audio})
            return self.data({"PlaySessionId": session, "MediaSources": sources})
        events = {"/Sessions/Playing": "start", "/Sessions/Playing/Progress": "progress", "/Sessions/Playing/Stopped": "stop"}
        if route.path in events:
            source_id, session = body.get("MediaSourceId"), body.get("PlaySessionId")
            with self.server.lock:
                authorized = self.server.sessions.get(session)
                if authorized is None or authorized[0] != source_id or body.get("ItemId") != ITEM:
                    return self.reply(422)
                self.server.events.append({"event": events[route.path], "source": source_id, "session": session,
                                           "ticks": body.get("PositionTicks"), "audio": authorized[1]})
            return self.reply(204)
        return self.reply(404)


def main():
    def stop(signum, _):
        raise SystemExit(signum)

    signal.signal(signal.SIGTERM, stop)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--audio-tracks", action="store_true")
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-tv-title-versions-") as folder:
        scratch = Path(folder)
        with ThreadingHTTPServer(("127.0.0.1", 0), VersionsFixture) as server:
            server.versions = {}
            server.sources = {source_id: {**value} for source_id, value in SOURCES.items()}
            server.audio_media = {}
            if args.audio_tracks:
                for source_id, tracks in AUDIO.items():
                    server.sources[source_id]["MediaStreams"] = [
                        {"Type": "Audio", "Index": index, "DisplayTitle": title, "Language": language,
                         "Codec": "aac", "Channels": 1, "IsDefault": order == 0}
                        for order, (index, title, language, _) in enumerate(tracks)
                    ]
                    color = "navy" if source_id == STANDARD else "teal"
                    for index, _, _, frequency in tracks:
                        server.audio_media[(source_id, index)] = media(scratch / f"{source_id[0]}-{index}.mp4", color, frequency)
                    server.versions[source_id] = server.audio_media[(source_id, tracks[0][0])]
            else:
                server.versions = {STANDARD: media(scratch / "theatrical.mp4", "navy", 440),
                                   EXTENDED: media(scratch / "extended.mp4", "teal", 880)}
            server.title = {**TITLE, "MediaSources": list(server.sources.values())}
            server.lock = Lock()
            server.sessions = {}
            server.events = []
            print(f"MOONFIN_TV_JELLYFIN_TITLE_VERSIONS=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
