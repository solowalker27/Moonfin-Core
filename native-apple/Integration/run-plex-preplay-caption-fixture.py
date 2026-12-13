#!/usr/bin/env python3
"""Serve authenticated Plex editions and external captions for a per-play selection test."""

import argparse
import runpy
import subprocess
import tempfile
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Lock
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-plex-home-activity-fixture.py")))
TRACKS = runpy.run_path(str(Path(__file__).with_name("run-native-track-fixture.py")))
MOVIE = BASE["RESUME"]
PREFIX = BASE["BASE"]


def captions(include_audio=False, include_embedded=False, server_subrip=False, split_audio=False):
    def stream(identifier, index, title):
        return {"streamType": 3, "id": identifier, "index": index, "key": f"/library/streams/{identifier}",
                "codec": "srt", "displayTitle": title}

    def version(identifier, part, resolution, streams):
        container = "mkv" if server_subrip and part == 420 else "mp4"
        return {"id": identifier, "container": container, "videoResolution": resolution, "duration": BASE["DURATION"],
                "Part": [{"id": part, "key": f"/library/parts/{part}/fixture.{container}", "Stream": streams}]}

    def audio(identifier, index, title, language):
        return {"streamType": 2, "id": identifier, "index": index, "codec": "aac", "displayTitle": title,
                "languageCode": language}

    standard_audio = [audio(51, 1, "Primary English", "eng"), audio(52, 2, "English Commentary", "en")] if include_audio else []
    alternate_audio = [audio(61, 1, "Alternate English", "eng"), audio(62, 2, "Alternate Japanese", "jpn")] if include_audio else []
    def embedded(identifier, index, title, language, codec="mov_text"):
        return {"streamType": 3, "id": identifier, "index": index, "codec": codec, "displayTitle": title,
                "languageCode": language}

    standard_text = ([embedded(73, 3, "Duplicate English A", "eng"), embedded(74, 4, "Duplicate English B", "en")]
                     if include_embedded else [])
    alternate_text = ([embedded(72, 4, "Embedded French", "fra"), embedded(75, 5, "Bitmap French", "fra", "pgssub")]
                      if include_embedded else [])
    saved = {"streamType": 3, "id": 71, "index": 3, "codec": "mov_text", "selected": True}
    if include_embedded:
        saved.update({"languageCode": "eng", "displayTitle": "Embedded English"})
    if server_subrip:
        alternate_text = [embedded(72, 4, "Embedded French", "fra", "srt"),
                          embedded(75, 5, "PGS French", "fra", "pgs"),
                          embedded(76, 8, "VobSub French", "fra", "vobsub")]
    standard = version(411, 410, "720", standard_audio + [stream(90, 6 if include_embedded else 4, "Standard English")] + standard_text)
    alternate = version(421, 420, "1080", alternate_audio + [stream(94, 7, "Alternate French"), saved] + alternate_text)
    if split_audio:
        alternate["Part"][0]["duration"] = 15_000
        alternate["Part"].append({"id": 425, "key": "/library/parts/425/fixture.mp4",
                                  "duration": BASE["DURATION"],
                                  "Stream": [audio(65, 1, "Japanese on file two", "jpn"),
                                             audio(66, 2, "English on file two", "eng")]})
        alternate["duration"] += 15_000
    return [standard, alternate]


def original_movie(directory, include_embedded):
    media = TRACKS["fixture_media"](directory)
    if not include_embedded:
        return media
    # Use a fixed image so the signed screenshot can identify the native text cue on it.
    fixed = directory / "embedded-original.mp4"
    subprocess.run([
        "ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", "color=c=navy:s=320x180:r=12:d=45",
        "-i", str(directory / "tracks.mp4"), "-map", "0:v:0", "-map", "1:a", "-map", "1:s",
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "copy", "-c:s", "copy",
        "-movflags", "+faststart", str(fixed),
    ], check=True)
    return fixed.read_bytes()


class PreplayCaptions(BASE["PlexHomeActivity"]):
    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == PREFIX + "/fixture/preplay-captions":
            with self.server.lock:
                return self.data({"parts": self.server.parts, "captions": self.server.captions,
                                  "writes": self.server.writes, "playing": self.server.playing,
                                  "unauthorized": self.server.unauthorized, "decisions": self.server.decisions})
        if route.path == PREFIX + "/library/metadata/41":
            if not self.authorized_plex():
                return self.reply(401)
            return self.container([{**MOVIE, "Media": captions(self.server.include_audio, self.server.include_embedded,
                                                               self.server.server_subrip, self.server.split_audio)}])
        if route.path.endswith("/transcode/universal/decision"):
            with self.server.lock:
                self.server.decisions.append(route.path)
            return self.reply(404)
        if route.path == PREFIX + "/library/parts/420/fixture.mkv":
            with self.server.lock:
                self.server.parts.append("420")
            return self.reply(404)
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
        allowed_parts = {"410", "420", "425"} if self.server.split_audio else {"410", "420"}
        if (query.get("X-Plex-Token") != [BASE["TOKEN"]] or query.get("X-Plex-Client-Identifier") != [BASE["DEVICE"]]
                or part_id not in allowed_parts):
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
    parser.add_argument("--embedded", action="store_true", help="Advertise embedded text and unsupported caption rows.")
    parser.add_argument("--server-subrip", action="store_true", help="Advertise MKV SubRip and PGS choices for preflight only.")
    parser.add_argument("--split-audio", action="store_true", help="Advertise a reordered two-file alternate edition.")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="plex-preplay-captions-") as directory:
        with ThreadingHTTPServer(("127.0.0.1", 0), PreplayCaptions) as server:
            server.movie = original_movie(Path(directory), args.embedded)
            server.include_audio = args.audio or args.split_audio
            server.split_audio = args.split_audio
            server.include_embedded = args.embedded
            server.server_subrip = args.server_subrip
            server.lock = Lock()
            server.activity = [MOVIE]
            server.playing = {}
            server.captions = []
            server.writes = []
            server.decisions = []
            server.parts = []
            server.paths = []
            server.unauthorized = []
            server.denied_details = []
            print(f"MOONFIN_PLEX_HOME_ACTIVITY_URL=http://127.0.0.1:{server.server_address[1]}{PREFIX}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
