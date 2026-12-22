#!/usr/bin/env python3
"""Serve one authorized Silo session with a real burned-in PGS HLS rendition."""

import argparse
import runpy
import subprocess
import tempfile
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from struct import pack
from urllib.parse import parse_qs, urlsplit


AUDIO_FIXTURE = runpy.run_path(str(Path(__file__).with_name("run-silo-audio-fixture.py")))
HLS = AUDIO_FIXTURE["ROOT"]
SESSION = "fixture-session"
FILE = "bitmap-effective"
OFFSET = 81
AUDIO = {"id": f"file:{FILE}:audio:1", "index": 1}
TRACK = {"id": f"file:{FILE}:subtitle:7", "index": 7}
MANIFEST = f"{HLS}/main.m3u8?st=bitmap-signed"
WIDTH, HEIGHT = 320, 240


def write_bitmap(path, display_times=(0.25,), clear_time=59, *, color=(210, 146, 17)):
    glyphs = (
        ("11110", "10001", "10001", "11110", "10000", "10000", "10000"),
        ("01111", "10000", "10000", "10111", "10001", "10001", "01111"),
        ("01111", "10000", "10000", "01110", "00001", "00001", "11110"),
    )
    rows = ["0".join(glyph[row] for glyph in glyphs) for row in range(7)]
    scale = 5
    width, height = len(rows[0]) * scale, len(rows) * scale
    x, y = (WIDTH - width) // 2, 143
    bitmap = bytearray()
    for row in rows:
        line = b"".join(b"\x01" if pixel == "1" else b"\x00\x01" for pixel in row for _ in range(scale))
        bitmap.extend((line + b"\x00\x00") * scale)

    def segment(time, kind, data=b""):
        pts = round(time * 90_000)
        return pack(">2sIIBH", b"PG", pts, pts, kind, len(data)) + data

    reference = pack(">HBBHH", 0, 0, 0, x, y)
    window = pack(">BBHHHH", 1, 0, x, y, width, height)
    palette = bytes((0, 0, 0, 16, 128, 128, 0, 1, *color, 255))
    picture = pack(">HBB", 0, 0, 0xC0) + (len(bitmap) + 4).to_bytes(3, "big") + pack(">HH", width, height) + bitmap
    display_sets = []
    for number, time in enumerate(display_times):
        presentation = pack(">HHBHBBBB", WIDTH, HEIGHT, 0x10, number, 0x80, 0, 0, 1)
        display_sets.extend([
            segment(time, 0x16, presentation + reference),
            segment(time, 0x17, window),
            segment(time, 0x14, palette),
            segment(time, 0x15, picture),
            segment(time, 0x80),
        ])
    empty = pack(">HHBHBBBB", WIDTH, HEIGHT, 0x10, len(display_times), 0x00, 0, 0, 0)
    path.write_bytes(b"".join(display_sets + [segment(clear_time, 0x16, empty), segment(clear_time, 0x80)]))


def make_renditions(source, bitmap, plain, burned):
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", f"color=c=navy:s={WIDTH}x{HEIGHT}:r=25",
        "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
        "-f", "lavfi", "-i", "sine=frequency=660:sample_rate=48000", "-f", "sup", "-i", str(bitmap),
        "-map", "0:v:0", "-map", "1:a:0", "-map", "2:a:0", "-map", "3:s:0", "-t", "60",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "ultrafast", "-g", "100", "-sc_threshold", "0",
        "-c:a", "aac", "-c:s", "copy", str(source),
    ], check=True)
    for folder, burn in ((plain, False), (burned, True)):
        folder.mkdir()
        video = ["-map", "0:v:0", "-c:v", "copy"]
        if burn:
            # FFmpeg's documented bitmap subtitle input to the complex overlay filter.
            # https://ffmpeg.org/ffmpeg-all.html#Complex-filtergraphs
            video = ["-filter_complex", "[0:v:0][0:s:0]overlay[burned]", "-map", "[burned]",
                     "-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "ultrafast", "-g", "100", "-sc_threshold", "0"]
        subprocess.run([
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(source), *video, "-map", "0:a:1", "-c:a", "copy",
            "-f", "hls", "-hls_time", "4", "-hls_playlist_type", "vod", "-hls_segment_type", "fmp4",
            "-hls_fmp4_init_filename", "init.mp4", "-hls_segment_filename", str(folder / "segment%03d.m4s"),
            str(folder / "main.m3u8"),
        ], check=True)


class BitmapFixture(AUDIO_FIXTURE["AudioFixture"]):
    @staticmethod
    def audio(revision):
        # The inherited media reader uses this index for the rendition folder.
        return int(revision == 1)

    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path
        query = parse_qs(route.query)
        if path == "/fixture/bitmap":
            with self.server.state_lock:
                self.json({"openedFiles": self.server.opened_files, "replans": self.server.replans,
                           "manifestRevisions": self.server.manifest_revisions, "sidecarReads": self.server.sidecar_reads,
                           "mediaRevisions": sorted(self.server.fragments), "position": self.server.position})
        elif path == "/api/v2/catalog/items/movie-fixture/versions":
            if not self.authorized() or query != {"image_size": ["large"], "file_id": [FILE]}:
                self.json({"code": "file_access_denied"}, 403)
                return
            self.json({"items": [{"file_id": FILE, "audio_tracks": [
                {"title": "Main Audio", "codec": "aac"}, {"title": "Selected 660 Hz Audio", "codec": "aac"}
            ]}]})
        elif path == f"{HLS}/main.m3u8":
            self.shared_manifest(query)
        elif path.startswith(f"/api/v2/stream/{SESSION}/subtitles/"):
            with self.server.state_lock:
                self.server.sidecar_reads += 1
            self.json({"code": "not_found"}, 404)
        else:
            super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path not in ("/api/v2/playback/start", f"/api/v2/playback/{SESSION}/replan"):
            return super().do_POST()
        body = self.body()
        if not self.authorized():
            self.json({"code": "profile_required"}, 403)
            return
        if path.endswith("/start"):
            hls = body.get("client_playback_context", {}).get("deliveries", {}).get("hls", {})
            subtitles = hls.get("subtitles", {})
            if (body.get("file_id") != "fixture-file" or body.get("protocol_version") != 3
                    or subtitles.get("embedded_bitmap") is not False or subtitles.get("sidecar_bitmap") is not False):
                self.json({"code": "validation_failed"}, 422)
                return
            with self.server.state_lock:
                self.server.opened_files.append(body["file_id"])
                self.server.replans = []
                self.server.fragments = {}
                self.server.manifest_revisions = []
                self.server.sidecar_reads = 0
                self.server.position = None
            self.plan(0, OFFSET, status=201)
            return
        with self.server.state_lock:
            revision = len(self.server.replans) + 1
            expected = {"audio": AUDIO}
            if revision == 1:
                expected["subtitle"] = TRACK
            position = body.get("position_seconds", 0)
            if (revision > 2 or body.get("operation") != "track_change"
                    or body.get("failed_plan_id") != f"bitmap-plan-{revision - 1}"
                    or body.get("plan_attempt_key") != f"bitmap-key-{revision - 1}"
                    or body.get("selected_tracks") != expected or not OFFSET + 1 < position < OFFSET + 58):
                self.json({"code": "validation_failed"}, 422)
                return
            self.server.replans.append({"audio": AUDIO["index"], "subtitle": TRACK["index"] if revision == 1 else None,
                                        "position": position})
        self.plan(revision, position)

    def plan(self, revision, position, status=200):
        pgs = {"track_id": TRACK["id"], "combined_index": TRACK["index"], "source": "embedded",
               "codec": "hdmv_pgs_subtitle", "label": "Bitmap PGS", "language": "en", "delivery": "sidecar",
               "forced": False, "default": False, "hearing_impaired": False,
               "url": f"/api/v2/stream/{SESSION}/subtitles/7.sup?file_id={FILE}&embedded_stream_index=11"}
        foreign = {**pgs, "track_id": "file:wrong-file:subtitle:8", "combined_index": 8,
                   "label": "Wrong-file PGS"}
        selected = {"audio": AUDIO}
        subtitle = {"mode": "off", "inventory": [pgs, foreign]}
        if revision == 1:
            subtitle.update({"mode": "burn_in", "track_id": TRACK["id"]})
            selected["subtitle"] = TRACK
        self.json({"outcome": "playable", "session_id": SESSION, "playback_plan": {
            "delivery": "server_transcode_hls" if revision == 1 else "server_remux_hls",
            "plan_id": f"bitmap-plan-{revision}", "plan_attempt_key": f"bitmap-key-{revision}",
            "effective_media_file_id": FILE, "selected_tracks": selected, "subtitle": subtitle,
            "stream": {"url": MANIFEST, "container": "mp4", "protocol": "hls"},
            "timeline": {"player_start_seconds": position - OFFSET, "timeline_offset_seconds": OFFSET},
        }}, status)

    def shared_manifest(self, query):
        if query != {"st": ["bitmap-signed"], "token": ["fixture-access"]}:
            self.json({"code": "invalid_token"}, 401)
            return
        with self.server.state_lock:
            revision = len(self.server.replans)
            if self.command == "GET":
                self.server.manifest_revisions.append(revision)
        folder = self.server.audio_media[self.audio(revision)]
        auth = f"?st=audio-{revision}&token=fixture-access"
        lines = (folder / "main.m3u8").read_text().splitlines()
        manifest = "\n".join(
            (line.replace('URI="init.mp4"', f'URI="{revision}/init.mp4{auth}"') if line.startswith("#") or not line
             else f"{revision}/{line}{auth}")
            for line in lines
        ) + "\n"
        self.response(200, manifest.encode(), "application/vnd.apple.mpegURL", {"Cache-Control": "no-store"})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8108)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="silo-bitmap-hls-") as directory:
        base = Path(directory)
        plain, burned = base / "plain", base / "burned"
        bitmap = base / "fixture.sup"
        write_bitmap(bitmap)
        make_renditions(base / "source.mkv", bitmap, plain, burned)
        with ThreadingHTTPServer(("127.0.0.1", args.port), BitmapFixture) as server:
            server.audio_media = [plain, burned]
            server.state_lock = threading.Lock()
            server.enable_subtitles = False
            server.enable_remote_subtitles = False
            server.library_navigation = False
            server.opened_files = []
            server.replans = []
            server.fragments = {}
            server.manifest_revisions = []
            server.sidecar_reads = 0
            server.position = None
            print(f"MOONFIN_SILO_BITMAP_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
