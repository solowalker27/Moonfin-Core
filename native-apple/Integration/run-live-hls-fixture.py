#!/usr/bin/env python3
"""Serve generated rolling HLS windows for the opt-in native Live TV tests."""

import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import re
import subprocess
import tempfile
from threading import Lock
import time
from urllib.parse import urlsplit


class Fixture(SimpleHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    extensions_map = {**SimpleHTTPRequestHandler.extensions_map, ".ts": "video/mp2t"}

    def do_GET(self):
        path = urlsplit(self.path).path
        if path.startswith("/stall/media/"):
            self.send_error(503, "The fixture tuner cannot deliver a segment yet")
            return
        if path not in ("/dvr/index.m3u8", "/short/index.m3u8", "/stall/index.m3u8"):
            super().do_GET()
            return

        count = 40 if path.startswith("/dvr/") else 5
        now = time.monotonic()
        with self.server.clock_lock:
            if self.server.clock is None:
                self.server.clock = now
            advance = max(0, int((now - self.server.clock) // 2))
        start = min(advance, len(self.server.segments) - count)
        lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:2",
                 f"#EXT-X-MEDIA-SEQUENCE:{start}", "#EXT-X-INDEPENDENT-SEGMENTS"]
        segment_root = "/stall/media/" if path.startswith("/stall/") else "/"
        for duration, segment in self.server.segments[start:start + count]:
            lines.extend([f"#EXTINF:{duration},", f"{segment_root}{segment}"])
        playlist = ("\n".join(lines) + "\n").encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/vnd.apple.mpegurl")
        self.send_header("Content-Length", str(len(playlist)))
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        try:
            self.wfile.write(playlist)
        except (BrokenPipeError, ConnectionResetError):
            pass


def generate_segments(folder, duration=180):
    subprocess.run(
        ["ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
         f"testsrc2=duration={duration}:size=320x180:rate=15", "-f", "lavfi", "-i",
         f"sine=frequency=500:duration={duration}", "-c:v", "libx264", "-pix_fmt", "yuv420p",
         "-preset", "ultrafast", "-c:a", "aac", "-g", "30", "-sc_threshold", "0",
         "-hls_time", "2", "-hls_playlist_type", "vod",
         "-hls_segment_filename", str(folder / "sequence%03d.ts"), str(folder / "all.m3u8")],
        check=True,
    )
    manifest = (folder / "all.m3u8").read_text()
    segments = re.findall(r"#EXTINF:([0-9.]+),\n(sequence[0-9]+\.ts)", manifest)
    if len(segments) < 40:
        raise RuntimeError("The generated HLS fixture is shorter than the DVR window.")
    return segments


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=38105)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="moonfin-live-hls-") as scratch:
        folder = Path(scratch)
        segments = generate_segments(folder)
        with ThreadingHTTPServer(("127.0.0.1", args.port), partial(Fixture, directory=folder)) as server:
            server.segments = segments
            server.clock = None
            server.clock_lock = Lock()
            print(f"MOONFIN_LIVE_HLS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
