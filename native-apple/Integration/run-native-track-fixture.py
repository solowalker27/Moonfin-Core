#!/usr/bin/env python3
"""Serve a multitrack MP4 to exercise AVPlayer's selectable local media groups."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
from urllib.parse import parse_qs, urlsplit


ITEM = "11111111111111111111111111111111"
SOURCE = "native-track-source"
ALTERNATE = "native-track-alternate"
SESSION = "native-track-session"
TOKEN = "synthetic-native-track-token"
TITLE = {"Id": ITEM, "Name": "Native Track Fixture", "Type": "Movie", "RunTimeTicks": 450_000_000}


def fixture_media(folder):
    movie = folder / "tracks.mp4"
    captions = []
    for language, text in [("english", "English embedded caption"), ("french", "French embedded caption")]:
        path = folder / f"{language}.srt"
        path.write_text(f"1\n00:00:03,000 --> 00:00:30,000\n{text}\n")
        captions.append(path)
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=12:duration=45",
        "-f", "lavfi", "-i", "sine=frequency=440:duration=45",
        "-f", "lavfi", "-i", "sine=frequency=880:duration=45",
        "-i", str(captions[0]), "-i", str(captions[1]),
        "-map", "0:v", "-map", "1:a", "-map", "2:a", "-map", "3:s", "-map", "4:s",
        "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=jpn",
        "-metadata:s:s:0", "language=eng", "-metadata:s:s:1", "language=fra",
        "-disposition:a:0", "default", "-disposition:a:1", "0",
        "-disposition:s:0", "0", "-disposition:s:1", "0",
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
        "-c:a", "aac", "-c:s", "mov_text", "-movflags", "+faststart", str(movie),
    ], check=True)
    return movie.read_bytes()


class Fixture(BaseHTTPRequestHandler):
    def reply(self, status, body=b"", mime="application/json", headers=None):
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.end_headers()
        if self.command != "HEAD":
            try:
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def data(self, payload):
        self.reply(200, json.dumps(payload).encode())

    def authorized(self):
        return f'Token="{TOKEN}"' in self.headers.get("Authorization", "")

    def serve_movie(self):
        media = self.server.movie
        headers = {"Accept-Ranges": "bytes"}
        requested = self.headers.get("Range")
        match = re.fullmatch(r"bytes=(\d+)-(\d*)", requested or "")
        if not match:
            return self.reply(200, media, "video/mp4", headers)
        start = int(match[1])
        end = min(int(match[2]) if match[2] else len(media) - 1, len(media) - 1)
        if start > end:
            return self.reply(416, headers={"Content-Range": f"bytes */{len(media)}"})
        headers["Content-Range"] = f"bytes {start}-{end}/{len(media)}"
        self.reply(206, media[start:end + 1], "video/mp4", headers)

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if route.path == "/tracks.mp4":
            return self.serve_movie()
        if route.path == "/System/Info/Public":
            return self.data({"ServerName": "Native Track Fixture"})
        if route.path == f"/Videos/{ITEM}/stream" and query.get("api_key") == [TOKEN]:
            expected_source = ALTERNATE if self.server.premiere_media else SOURCE
            if query.get("PlaySessionId") == [SESSION] and query.get("MediaSourceId") == [expected_source]:
                return self.serve_movie()
        if not self.authorized():
            return self.reply(401)
        if route.path == f"/Users/viewer/Items/{ITEM}":
            fields = set(query.get("Fields", [""])[0].split(","))
            if self.server.premiere_media and "Chapters" not in fields and not {"MediaSources", "MediaStreams"} <= fields:
                return self.reply(422)
            return self.data(self.premiere_title() if self.server.premiere_media else TITLE)
        if route.path == "/Users/viewer/Items" and query.get("SearchTerm") == [TITLE["Name"]]:
            return self.data({"Items": [TITLE], "TotalRecordCount": 1})
        if route.path.endswith("/Latest"):
            return self.data([])
        if route.path.startswith(("/Users/", "/Shows/", "/UserItems/")):
            return self.data({"Items": [], "TotalRecordCount": 0})
        self.reply(404)

    def do_POST(self):
        route = urlsplit(self.path).path
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or "{}")
        if route == "/Users/AuthenticateByName" and payload == {"Username": "viewer", "Pw": ""}:
            return self.data({"AccessToken": TOKEN, "User": {"Id": "viewer", "Name": "Viewer"}})
        if not self.authorized():
            return self.reply(401)
        if route == f"/Items/{ITEM}/PlaybackInfo":
            source = ALTERNATE if self.server.premiere_media else SOURCE
            if self.server.premiere_media and payload.get("MediaSourceId") != source:
                return self.reply(422)
            return self.data({"PlaySessionId": SESSION, "MediaSources": [{
                "Id": source, "Container": "mp4", "SupportsDirectPlay": True, "RunTimeTicks": TITLE["RunTimeTicks"],
            }]})
        if route in ("/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"):
            return self.reply(204)
        self.reply(404)

    def premiere_title(self):
        video = {"Type": "Video", "Index": 0, "Codec": "h264", "Width": 320, "Height": 180, "RealFrameRate": 12}
        return {**TITLE, "CommunityRating": 7.8, "CriticRating": 82, "MediaSources": [
            {"Id": SOURCE, "Name": "Standard", "Container": "mp4", "Size": len(self.server.movie),
             "MediaStreams": [video, {"Type": "Audio", "Index": 1, "Codec": "aac", "Title": "Standard English",
                                       "Language": "eng", "Channels": 1}]},
            {"Id": ALTERNATE, "Name": "Alternate", "Container": "mp4", "Size": len(self.server.movie),
             "MediaStreams": [video, {"Type": "Audio", "Index": 2, "Codec": "aac", "Title": "Alternate Japanese",
                                       "Language": "jpn", "Channels": 1},
                              {"Type": "Subtitle", "Index": 3, "Codec": "mov_text", "Language": "eng"}]},
        ]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--premiere-media", action="store_true")
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-native-tracks-") as work:
        with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
            server.movie = fixture_media(Path(work))
            server.premiere_media = args.premiere_media
            print(f"MOONFIN_NATIVE_TRACK_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
