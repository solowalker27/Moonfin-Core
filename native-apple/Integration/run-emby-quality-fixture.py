#!/usr/bin/env python3
"""Serve an authenticated Emby quality fixture with real MP4 and HLS."""

from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock
from urllib.parse import parse_qs, urlsplit


SHARED = run_path(Path(__file__).with_name("run-native-track-fixture.py"))
ITEM, SOURCE, TITLE, TOKEN = (SHARED[name] for name in ("ITEM", "SOURCE", "TITLE", "TOKEN"))


class Fixture(SHARED["Fixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if route.path == "/fixture/quality-state":
            with self.server.lock:
                return self.data({"bitrates": list(self.server.plans.values()), "manifestReads": self.server.manifest_reads})
        if route.path == f"/Videos/{ITEM}/stream":
            session = query.get("PlaySessionId", [""])[0]
            with self.server.lock:
                valid = session in self.server.plans and self.server.plans[session] is None
            if valid and query.get("MediaSourceId") == [SOURCE] and query.get("api_key") == [TOKEN]:
                return self.serve_movie()
            return self.reply(401)
        parts = route.path.strip("/").split("/")
        if len(parts) == 3 and parts[0] == "quality":
            _, session, name = parts
            with self.server.lock:
                valid = self.server.plans.get(session) is not None
            if not valid or query.get("api_key") != [TOKEN]:
                return self.reply(401)
            if name == "master.m3u8":
                with self.server.lock:
                    self.server.manifest_reads += 1
                return self.reply(200, self.server.manifest, "application/vnd.apple.mpegurl")
            if segment := self.server.segments.get(name):
                return self.reply(200, segment, "video/mp2t")
            return self.reply(404)
        super().do_GET()

    def do_POST(self):
        route = urlsplit(self.path)
        if route.path != f"/Items/{ITEM}/PlaybackInfo":
            return super().do_POST()
        if not self.authorized():
            return self.reply(401)
        fields = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        if fields.get("MediaSourceId") not in (None, SOURCE):
            return self.reply(400)
        bitrate = fields.get("MaxStreamingBitrate")
        query = parse_qs(route.query)
        if bitrate is not None and (fields.get("EnableDirectPlay") or fields.get("EnableDirectStream")
                                    or query.get("maxStreamingBitrate") != [str(bitrate)]):
            return self.reply(400)
        with self.server.lock:
            session = f"quality-{len(self.server.plans) + 1}"
            self.server.plans[session] = bitrate
        source = {"Id": SOURCE, "Container": "mp4", "SupportsDirectPlay": True, "RunTimeTicks": TITLE["RunTimeTicks"]}
        if bitrate is not None:
            source["TranscodingUrl"] = (
                f"/quality/{session}/master.m3u8?VideoBitrate={bitrate - 128000}&AudioBitrate=128000"
            )
        return self.data({"PlaySessionId": session, "MediaSources": [source]})

    def do_DELETE(self):
        self.reply(204 if self.authorized() else 401)


def main():
    with TemporaryDirectory(prefix="moonfin-emby-quality-") as work:
        folder = Path(work)
        movie = SHARED["fixture_media"](folder)
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(folder / "tracks.mp4"),
                        "-map", "0:v:0", "-map", "0:a:0", "-c:v", "libx264", "-preset", "ultrafast", "-g", "24",
                        "-sc_threshold", "0", "-c:a", "copy", "-hls_time", "2", "-hls_playlist_type", "vod",
                        str(folder / "master.m3u8")], check=True)
        with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
            server.movie = movie
            server.lock = Lock()
            server.plans = {}
            server.manifest_reads = 0
            server.segments = {file.name: file.read_bytes() for file in folder.glob("*.ts")}
            lines = (folder / "master.m3u8").read_text().splitlines()
            server.manifest = ("\n".join(f"{line}?api_key={TOKEN}" if line.endswith(".ts") else line for line in lines) + "\n").encode()
            print(f"MOONFIN_EMBY_QUALITY_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
