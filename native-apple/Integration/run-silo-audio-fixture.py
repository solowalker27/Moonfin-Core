#!/usr/bin/env python3
"""Serve two distinct Silo HLS audio tracks under the household profile contract."""

import argparse
import re
import runpy
import subprocess
import tempfile
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
FILE = "audio-effective"
SESSION = "fixture-session"
ROOT = f"/api/v2/playback/transcode/{SESSION}"
SIDECARS = f"/api/v2/stream/{SESSION}/subtitles"
OFFSET = 73
FREQUENCIES = (440, 880)
EMBEDDED = {"id": f"file:{FILE}:subtitle:4", "index": 4}
REQUESTED_VERSION = {"file_id": "fixture-file", "audio_tracks": [{"title": "Wrong-file audio", "codec": "aac"}]}


class AudioFixture(BASE["Fixture"]):
    def authorized(self):
        return self.has_profile() and self.headers.get("X-Profile-Id") == "fixture-family"

    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path
        query = parse_qs(route.query)
        if path == "/fixture/audio":
            with self.server.state_lock:
                self.json({"openedFiles": self.server.opened_files, "replans": self.server.replans,
                           "captions": self.server.captions, "versionReads": self.server.version_reads,
                           "mediaRevisions": sorted(self.server.fragments), "position": self.server.position})
        elif path.startswith("/fixture/audio/probe/"):
            self.probe(path.rsplit("/", 1)[-1])
        elif path == "/api/v2/catalog/items/movie-fixture/versions":
            if not self.authorized() or query != {"image_size": ["large"], "file_id": [FILE]}:
                self.json({"code": "file_access_denied"}, 403)
                return
            with self.server.state_lock:
                self.server.version_reads += 1
            self.json({"items": [REQUESTED_VERSION, {"file_id": FILE, "audio_tracks": [
                {"title": "English Tone", "language": "en", "codec": "aac", "channels": 1, "default": True},
                {"title": "French Tone", "language": "fr", "codec": "aac", "channels": 1, "default": False},
            ]}]})
        elif path == "/api/v2/catalog/items/movie-fixture" and self.has_profile():
            self.json({**BASE["TITLE"], "versions": [REQUESTED_VERSION]})
        elif path.startswith(ROOT + "/"):
            self.video(path, query)
        elif path.startswith(SIDECARS + "/"):
            self.caption(path, query)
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
            if body.get("file_id") != "fixture-file" or body.get("protocol_version") != 3:
                self.json({"code": "validation_failed"}, 422)
                return
            with self.server.state_lock:
                self.server.opened_files.append(body["file_id"])
                self.server.replans = []
                self.server.captions = []
                self.server.fragments = {}
                self.server.version_reads = 0
                self.server.position = None
            self.plan(0, OFFSET, status=201)
            return
        with self.server.state_lock:
            next_revision = len(self.server.replans) + 1
            position = body.get("position_seconds", 0)
            if (next_revision > 3 or body.get("operation") != "track_change"
                    or body.get("failed_plan_id") != f"audio-plan-{next_revision - 1}"
                    or body.get("plan_attempt_key") != f"audio-key-{next_revision - 1}"
                    or body.get("selected_tracks") != self.selected(next_revision)
                    or not OFFSET < position < OFFSET + 56):
                self.json({"code": "validation_failed"}, 422)
                return
            self.server.replans.append({"audio": self.audio(next_revision), "embedded": next_revision == 1,
                                        "position": position})
        self.plan(next_revision, position)

    @staticmethod
    def audio(revision):
        return (0, 1, 1, 0)[revision]

    @classmethod
    def selected(cls, revision):
        index = cls.audio(revision)
        tracks = {"audio": {"id": f"file:{FILE}:audio:{index}", "index": index}}
        if revision < 2:
            tracks["subtitle"] = EMBEDDED
        return tracks

    def plan(self, revision, position, status=200):
        saved_index = (6, 6, 7, 9)[revision]
        embedded_url = f"{SIDECARS}/4.vtt?file_id={FILE}&embedded_stream_index=13&st=caption-{revision}"
        saved_url = f"{SIDECARS}/{saved_index}.vtt?file_id={FILE}&downloaded_subtitle_id=saved-59&st=caption-{revision}"
        subtitles = {"mode": "off", "inventory": [
            {"track_id": EMBEDDED["id"], "combined_index": 4, "source": "embedded", "codec": "subrip",
             "label": "Original Embedded", "language": "en", "delivery": "sidecar", "url": embedded_url},
            {"track_id": f"file:{FILE}:subtitle:{saved_index}", "combined_index": saved_index, "source": "downloaded",
             "codec": "subrip", "label": "Downloaded Spanish", "language": "es", "delivery": "sidecar", "url": saved_url},
        ]}
        if revision < 2:
            subtitles.update({"mode": "render", "track_id": EMBEDDED["id"]})
        self.json({"outcome": "playable", "session_id": SESSION, "playback_plan": {
            "delivery": "server_remux_hls", "plan_id": f"audio-plan-{revision}",
            "plan_attempt_key": f"audio-key-{revision}", "requested_media_file_id": "fixture-file",
            "effective_media_file_id": FILE, "selected_tracks": self.selected(revision), "subtitle": subtitles,
            "stream": {"url": f"{ROOT}/{revision}/main.m3u8?st=audio-{revision}", "container": "mp4", "protocol": "hls"},
            "timeline": {"player_start_seconds": position - OFFSET, "timeline_offset_seconds": OFFSET},
        }}, status)

    def video(self, path, query):
        match = re.fullmatch(re.escape(ROOT) + r"/([0-3])/(main\.m3u8|init\.mp4|segment[0-9]+\.m4s)", path)
        if not match:
            self.json({"code": "not_found"}, 404)
            return
        revision, name = match.groups()
        if query != {"token": ["fixture-access"], "st": [f"audio-{revision}"]}:
            self.json({"code": "invalid_token"}, 401)
            return
        with self.server.state_lock:
            admitted = int(revision) <= len(self.server.replans)
        folder = self.server.audio_media[self.audio(int(revision))]
        file = folder / name
        if not admitted or not file.is_file():
            self.json({"code": "not_found"}, 404)
            return
        if name.endswith(".m3u8"):
            authorization = f"?st=audio-{revision}&token=fixture-access"
            lines = file.read_text().splitlines()
            manifest = "\n".join(
                (line.replace('URI="init.mp4"', f'URI="init.mp4{authorization}"') if line.startswith("#") or not line
                 else line + authorization)
                for line in lines
            ) + "\n"
            self.response(200, manifest.encode(), "application/vnd.apple.mpegURL")
            return
        if self.command == "GET" and name.endswith(".m4s"):
            with self.server.state_lock:
                self.server.fragments.setdefault(int(revision), set()).add(name)
        self.response(200, file.read_bytes(), "video/mp4")

    def probe(self, raw_revision):
        if raw_revision not in ("0", "1", "2", "3"):
            self.json({"code": "not_found"}, 404)
            return
        revision = int(raw_revision)
        with self.server.state_lock:
            names = sorted(self.server.fragments.get(revision, set()))
        if not names:
            self.json({"code": "not_found"}, 404)
            return
        folder = self.server.audio_media[self.audio(revision)]
        data = (folder / "init.mp4").read_bytes() + b"".join((folder / name).read_bytes() for name in names)
        self.response(200, data, "video/mp4")

    def caption(self, path, query):
        with self.server.state_lock:
            revision = len(self.server.replans)
            ordinal = 4 if revision < 2 else (7 if revision == 2 else 9)
            pinned = {"embedded_stream_index": ["13"]} if revision < 2 else {"downloaded_subtitle_id": ["saved-59"]}
            expected = {"file_id": [FILE], "st": [f"caption-{revision}"], **pinned}
            if not self.authorized() or path != f"{SIDECARS}/{ordinal}.vtt" or query != expected:
                self.json({"code": "subtitle_access_denied"}, 403)
                return
            self.server.captions.append(ordinal)
        cue = "Original embedded cue" if revision < 2 else "Downloaded Spanish cue"
        self.response(200, f"WEBVTT\n\n00:01:14.000 --> 00:02:09.000\n{cue}\n".encode(), "text/vtt")


def create_rendition(folder, frequency):
    folder.mkdir()
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=navy:s=320x240:r=25",
        "-f", "lavfi", "-i", f"sine=frequency={frequency}:sample_rate=48000", "-t", "60",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "ultrafast", "-g", "100", "-sc_threshold", "0",
        "-c:a", "aac", "-f", "hls", "-hls_time", "4", "-hls_playlist_type", "vod", "-hls_segment_type", "fmp4",
        "-hls_fmp4_init_filename", "init.mp4", "-hls_segment_filename", str(folder / "segment%03d.m4s"),
        str(folder / "main.m3u8"),
    ], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8107)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="silo-audio-hls-") as directory:
        folders = [Path(directory) / str(index) for index in range(len(FREQUENCIES))]
        for folder, frequency in zip(folders, FREQUENCIES):
            create_rendition(folder, frequency)
        with ThreadingHTTPServer(("127.0.0.1", args.port), AudioFixture) as server:
            server.audio_media = folders
            server.state_lock = threading.Lock()
            server.enable_subtitles = False
            server.enable_remote_subtitles = False
            server.library_navigation = False
            server.opened_files = []
            server.replans = []
            server.captions = []
            server.fragments = {}
            server.version_reads = 0
            server.position = None
            print(f"MOONFIN_SILO_AUDIO_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
