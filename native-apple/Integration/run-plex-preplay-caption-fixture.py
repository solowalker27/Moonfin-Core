#!/usr/bin/env python3
"""Serve authenticated Plex editions and external captions for a per-play selection test."""

import argparse
import runpy
import tempfile
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Lock
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-plex-home-activity-fixture.py")))
TRACKS = runpy.run_path(str(Path(__file__).with_name("run-native-track-fixture.py")))
MOVIE = BASE["RESUME"]
PREFIX = BASE["BASE"]


def captions(include_audio=False):
    def stream(identifier, index, title):
        return {"streamType": 3, "id": identifier, "index": index, "key": f"/library/streams/{identifier}",
                "codec": "srt", "displayTitle": title}

    def version(identifier, part, resolution, streams):
        return {"id": identifier, "container": "mp4", "videoResolution": resolution, "duration": BASE["DURATION"],
                "Part": [{"id": part, "key": f"/library/parts/{part}/fixture.mp4", "Stream": streams}]}

    def audio(identifier, index, title, language):
        return {"streamType": 2, "id": identifier, "index": index, "codec": "aac", "displayTitle": title,
                "languageCode": language}

    standard_audio = [audio(51, 1, "Primary English", "eng"), audio(52, 2, "English Commentary", "en")] if include_audio else []
    alternate_audio = [audio(61, 1, "Alternate English", "eng"), audio(62, 2, "Alternate Japanese", "jpn")] if include_audio else []
    return [version(411, 410, "720", standard_audio + [stream(90, 4, "Standard English")]),
            version(421, 420, "1080", alternate_audio + [stream(94, 7, "Alternate French"),
                                                         {"streamType": 3, "id": 71, "index": 3, "codec": "mov_text", "selected": True}])]


class PreplayCaptions(BASE["PlexHomeActivity"]):
    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == PREFIX + "/fixture/preplay-captions":
            with self.server.lock:
                return self.data({"parts": self.server.parts, "captions": self.server.captions,
                                  "writes": self.server.writes, "playing": self.server.playing,
                                  "unauthorized": self.server.unauthorized})
        if route.path == PREFIX + "/library/metadata/41":
            if not self.authorized_plex():
                return self.reply(401)
            return self.container([{**MOVIE, "Media": captions(self.server.include_audio)}])
        if route.path in (PREFIX + "/library/streams/90", PREFIX + "/library/streams/94"):
            if not self.authorized_plex() or route.query:
                return self.reply(401)
            identifier = int(route.path.rsplit("/", 1)[-1])
            with self.server.lock:
                self.server.captions.append(identifier)
            body = f"1\n00:00:15,000 --> 00:00:42,000\nPlex fixture {'French' if identifier == 94 else 'English'} cue\n"
            return self.reply(200, body.encode(), "text/plain")
        return super().do_GET()

    def serve_part(self, part_id, query, path):
        if (query.get("X-Plex-Token") != [BASE["TOKEN"]] or query.get("X-Plex-Client-Identifier") != [BASE["DEVICE"]]
                or part_id not in {"410", "420"}):
            with self.server.lock:
                self.server.unauthorized.append(path)
            return self.reply(403)
        with self.server.lock:
            self.server.parts.append(part_id)
        return self.serve_movie()

    def authorized_plex(self):
        return (self.headers.get("X-Plex-Token") == BASE["TOKEN"] and self.headers.get("X-Plex-Client-Identifier") == BASE["DEVICE"]
                and not self.headers.get("Authorization") and not self.headers.get("X-Emby-Token"))

    def do_PUT(self):
        with self.server.lock:
            self.server.writes.append(urlsplit(self.path).path)
        self.reply(405)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--audio", action="store_true", help="Advertise exact pre-play audio rows for the generated original.")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="plex-preplay-captions-") as directory:
        with ThreadingHTTPServer(("127.0.0.1", 0), PreplayCaptions) as server:
            server.movie = TRACKS["fixture_media"](Path(directory))
            server.include_audio = args.audio
            server.lock = Lock()
            server.activity = [MOVIE]
            server.playing = {}
            server.captions = []
            server.writes = []
            server.parts = []
            server.paths = []
            server.unauthorized = []
            server.denied_details = []
            print(f"MOONFIN_PLEX_HOME_ACTIVITY_URL=http://127.0.0.1:{server.server_address[1]}{PREFIX}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
