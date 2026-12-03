#!/usr/bin/env python3
"""Serve a multitrack MP4 to exercise AVPlayer's selectable local media groups."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
from urllib.parse import parse_qs, urlsplit


ITEM = "11111111111111111111111111111111"
SOURCE = "native-track-source"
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
            if query.get("PlaySessionId") == [SESSION] and query.get("MediaSourceId") == [SOURCE]:
                return self.serve_movie()
        if not self.authorized():
            return self.reply(401)
        if route.path == f"/Users/viewer/Items/{ITEM}":
            return self.data(TITLE)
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
            return self.data({"PlaySessionId": SESSION, "MediaSources": [{
                "Id": SOURCE, "Container": "mp4", "SupportsDirectPlay": True, "RunTimeTicks": TITLE["RunTimeTicks"],
            }]})
        if route in ("/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"):
            return self.reply(204)
        self.reply(404)


def main():
    with TemporaryDirectory(prefix="moonfin-native-tracks-") as work:
        with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
            server.movie = fixture_media(Path(work))
            print(f"MOONFIN_NATIVE_TRACK_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
