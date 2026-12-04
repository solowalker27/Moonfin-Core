#!/usr/bin/env python3
"""Serve a generated multitrack trailer over authenticated Jellyfin-compatible HTTP."""

import argparse
import json
import re
import runpy
import subprocess
import tempfile
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


MODULE = Path(__file__).with_name("run-federated-search-fixture.py")
CatalogFixture = runpy.run_path(str(MODULE))["FixtureHandler"]
AUTH_SERVER = "scope"
TITLE = "gallery-first"
TRAILER = "preview-trailer"
USER_ID = "fixture"
TRAILER_SOURCE = "preview-source"
TRAILER_SESSION = "preview-session"
TRAILER_STREAM = f"/{AUTH_SERVER}/Videos/{TRAILER}/stream"


class PreviewFixture(CatalogFixture):
    media_bar_layout = True
    video = b""

    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == TRAILER_STREAM:
            return self.serve_stream(route)
        if route.path == f"/{AUTH_SERVER}/Users/{USER_ID}/Items/{TITLE}/LocalTrailers":
            if self.authorized(AUTH_SERVER):
                self.page([{"Id": TRAILER, "Type": "Trailer", "Name": "Generated Trailer",
                            "RunTimeTicks": 350_000_000}])
            return
        return super().do_GET()

    def do_HEAD(self):
        route = urlsplit(self.path)
        if route.path == TRAILER_STREAM:
            return self.serve_stream(route, headers_only=True)
        self.send_error(404)

    def do_POST(self):
        route = urlsplit(self.path)
        if route.path == f"/{AUTH_SERVER}/Items/{TRAILER}/PlaybackInfo":
            data = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
            if not self.authorized(AUTH_SERVER):
                return
            if (parse_qs(route.query).get("userId") != [USER_ID] or data.get("UserId") != USER_ID
                    or not data.get("EnableDirectPlay") or data.get("AutoOpenLiveStream")):
                self.send_error(422)
                return
            self.reply({"PlaySessionId": TRAILER_SESSION, "MediaSources": [
                {"Id": TRAILER_SOURCE, "Container": "mp4", "SupportsDirectPlay": True, "RunTimeTicks": 350_000_000}
            ]})
            return
        if f"/{AUTH_SERVER}/Sessions/Playing" in route.path or route.path.endswith("/PlaybackInfo"):
            self.send_error(422, "A Media Bar preview must negotiate only its local trailer and never report progress")
            return
        return super().do_POST()

    def serve_stream(self, route, headers_only=False):
        query = parse_qs(route.query)
        if (query.get("api_key") != [f"{AUTH_SERVER}-fixture-token"] or query.get("Static") != ["true"]
                or query.get("MediaSourceId") != [TRAILER_SOURCE] or query.get("PlaySessionId") != [TRAILER_SESSION]):
            self.send_error(403)
            return
        size = len(self.video)
        start, end = 0, size - 1
        interval = self.headers.get("Range")
        if interval:
            match = re.fullmatch(r"bytes=(\d+)-(\d*)", interval)
            if not match:
                self.send_error(416)
                return
            start = int(match.group(1))
            if match.group(2):
                end = min(end, int(match.group(2)))
            if start > end:
                self.send_error(416)
                return
        self.send_response(206 if interval else 200)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Content-Length", str(end - start + 1))
        self.send_header("Accept-Ranges", "bytes")
        if interval:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        if not headers_only:
            try:
                self.wfile.write(self.video[start:end + 1])
            except (BrokenPipeError, ConnectionResetError):
                pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="moonfin-trailer-preview-") as scratch:
        movie = Path(scratch) / "preview.mp4"
        english = Path(scratch) / "en.srt"
        french = Path(scratch) / "fr.srt"
        english.write_text("1\n00:00:00,000 --> 00:00:34,900\nPREVIEW CAPTIONS\n", encoding="utf-8")
        french.write_text("1\n00:00:00,000 --> 00:00:34,900\nSOUS-TITRES DE LA BANDE-ANNONCE\n", encoding="utf-8")
        subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error",
                        "-f", "lavfi", "-i", "color=c=magenta:s=320x180:r=24",
                        "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100",
                        "-i", str(english), "-i", str(french),
                        "-map", "0:v:0", "-map", "1:a:0", "-map", "2:s:0", "-map", "3:s:0",
                        "-t", "35", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac",
                        "-c:s", "mov_text", "-metadata:s:s:0", "language=eng",
                        "-metadata:s:s:1", "language=fra", "-disposition:s:0", "0", "-disposition:s:1", "0",
                        "-movflags", "+faststart", str(movie)], check=True)
        PreviewFixture.video = movie.read_bytes()
        with ThreadingHTTPServer(("127.0.0.1", args.port), PreviewFixture) as server:
            print(f"MOONFIN_MEDIA_BAR_PREVIEW_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
