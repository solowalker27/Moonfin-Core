#!/usr/bin/env python3
"""Serve authenticated Silo track selection with playable HLS and extracted WebVTT."""

import argparse
import json
import re
import runpy
import subprocess
import tempfile
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
FILE = "embedded-effective"
SESSION = "fixture-session"
ROOT = f"/api/v2/playback/transcode/{SESSION}"
SUBTITLES = f"/api/v2/stream/{SESSION}/subtitles"
OFFSET = 81
TRACKS = [(3, "Embedded English", "en"), (5, "Embedded French", "fr")]
AUDIO = {"id": f"file:{FILE}:audio:0", "index": 0}


class EmbeddedFixture(BASE["Fixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path
        if path == "/fixture/embedded":
            with self.server.state_lock:
                self.json({
                    "openedFiles": self.server.opened_files,
                    "replans": self.server.replans,
                    "mediaRevisions": sorted(self.server.media_revisions),
                    "subtitleRequests": self.server.subtitle_requests,
                    "position": self.server.position,
                    "delayPreferenceWrites": self.server.delay_preference_writes,
                })
            return
        if path.startswith(ROOT + "/"):
            self.video(path, parse_qs(route.query))
            return
        if path.startswith(SUBTITLES + "/"):
            self.captions(path, parse_qs(route.query))
            return
        super().do_GET()

    def do_PUT(self):
        path = urlsplit(self.path).path
        if self.server.delay_test and (path.startswith("/api/v2/subtitle-prefs/")
                or path.startswith("/api/v2/settings/values/playback.subtitle_")):
            with self.server.state_lock:
                self.server.delay_preference_writes += 1
            return self.json({"code": "subtitle_delay_must_remain_local"}, 422)
        return super().do_PUT()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path not in ("/api/v2/playback/start", f"/api/v2/playback/{SESSION}/replan"):
            return super().do_POST()
        body = self.body()
        if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
            self.json({"code": "profile_required"}, 403)
            return
        if path.endswith("/start"):
            if body.get("file_id") != "fixture-file" or body.get("protocol_version") != 3:
                self.json({"code": "validation_failed"}, 422)
                return
            with self.server.state_lock:
                self.server.opened_files.append(body["file_id"])
                self.server.replans = []
                self.server.media_revisions = set()
                self.server.subtitle_requests = []
                self.server.position = None
            self.send_plan(revision=0, position=OFFSET, index=None, status=201)
            return
        with self.server.state_lock:
            revision = len(self.server.replans)
            expected_index = [3, 5, None][revision] if revision < 3 else -1
            expected = {"audio": AUDIO}
            if expected_index is not None:
                expected["subtitle"] = {"id": f"file:{FILE}:subtitle:{expected_index}", "index": expected_index}
            position = body.get("position_seconds", 0)
            if (body.get("operation") != "track_change" or revision >= 3
                    or body.get("failed_plan_id") != f"embedded-plan-{revision}"
                    or body.get("plan_attempt_key") != f"embedded-key-{revision}"
                    or body.get("selected_tracks") != expected or not OFFSET + 1 < position < OFFSET + 58):
                self.json({"code": "validation_failed"}, 422)
                return
            self.server.replans.append({"index": expected_index, "position": position})
        self.send_plan(revision + 1, position, expected_index)

    def send_plan(self, revision, position, index, status=200):
        inventory = []
        for ordinal, label, language in TRACKS:
            row = {"track_id": f"file:{FILE}:subtitle:{ordinal}", "combined_index": ordinal,
                   "source": "embedded", "codec": "subrip", "language": language, "label": label,
                   "forced": False, "default": False, "hearing_impaired": False, "delivery": "sidecar"}
            if ordinal == index:
                row["url"] = f"{SUBTITLES}/{ordinal}.vtt?file_id={FILE}&embedded_stream_index={ordinal + 7}"
            inventory.append(row)
        inventory.append({**inventory[0], "track_id": "file:wrong-file:subtitle:8", "combined_index": 8,
                          "label": "Wrong-file track"})
        inventory.append({**inventory[0], "track_id": f"file:{FILE}:subtitle:9", "combined_index": 9,
                          "codec": "dvd_subtitle", "label": "Unsupported bitmap", "url": f"{SUBTITLES}/9.sup?file_id={FILE}"})
        selection = {"audio": AUDIO}
        subtitle = {"mode": "off", "inventory": inventory}
        if index is not None:
            subtitle.update({"mode": "render", "track_id": f"file:{FILE}:subtitle:{index}"})
            selection["subtitle"] = {"id": subtitle["track_id"], "index": index}
        self.json({"outcome": "playable", "session_id": SESSION, "playback_plan": {
            "delivery": "server_remux_hls", "plan_id": f"embedded-plan-{revision}",
            "plan_attempt_key": f"embedded-key-{revision}", "requested_media_file_id": "fixture-file",
            "effective_media_file_id": FILE, "selected_tracks": selection, "subtitle": subtitle,
            "stream": {"url": f"{ROOT}/{revision}/main.m3u8?st=fixture-{revision}", "container": "mpegts", "protocol": "hls"},
            "timeline": {"player_start_seconds": position - OFFSET, "timeline_offset_seconds": OFFSET},
        }}, status)

    def video(self, path, query, *, transport_marker=None):
        match = re.fullmatch(re.escape(ROOT) + r"/([0-3])/(main\.m3u8|segment[0-9]+\.ts)", path)
        if not match:
            self.json({"code": "not_found"}, 404)
            return
        revision, name = match.groups()
        if query != {"token": ["fixture-access"], "st": [f"fixture-{revision}"]}:
            self.json({"code": "invalid_token"}, 401)
            return
        file = self.server.hls / name
        if not file.is_file():
            self.json({"code": "not_found"}, 404)
            return
        if name.endswith(".m3u8"):
            lines = file.read_text().splitlines()
            segment_query = f"st=fixture-{revision}&token=fixture-access"
            if transport_marker is not None:
                segment_query += f"&silo_transport={transport_marker}"
            manifest = "\n".join(
                line if line.startswith("#") or not line else f"{line}?{segment_query}" for line in lines
            ) + "\n"
            self.response(200, manifest.encode(), "application/vnd.apple.mpegURL")
            return
        if self.command == "GET":
            with self.server.state_lock:
                self.server.media_revisions.add(int(revision))
        self.response(200, file.read_bytes(), "video/mp2t")

    def captions(self, path, query):
        with self.server.state_lock:
            selected = self.server.replans[-1]["index"] if self.server.replans else None
            if (not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family" or selected is None
                    or path != f"{SUBTITLES}/{selected}.vtt"
                    or query != {"file_id": [FILE], "embedded_stream_index": [str(selected + 7)]}):
                self.json({"code": "subtitle_access_denied"}, 403)
                return
            self.server.subtitle_requests.append(selected)
            source_position = self.server.replans[-1]["position"]
        language = "English" if selected == 3 else "French"
        if self.server.delay_test:
            previous, boundary, following = (self.timestamp(value) for value in
                                             (source_position - 1, source_position, source_position + 1))
            cues = (f"{previous} --> {boundary}\n{language} before anchor\n\n"
                    f"{boundary} --> {following}\n{language} after anchor\n")
        else:
            cues = f"00:01:22.000 --> 00:02:19.000\n{language} extracted cue\n"
        self.response(200, f"WEBVTT\n\n{cues}".encode(), "text/vtt")

    @staticmethod
    def timestamp(seconds):
        milliseconds = round(seconds * 1000)
        minutes, tail = divmod(milliseconds, 60000)
        seconds, milliseconds = divmod(tail, 1000)
        return f"00:{minutes:02d}:{seconds:02d}.{milliseconds:03d}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8106)
    parser.add_argument("--delay-test", action="store_true")
    parser.add_argument("--media", type=Path, default=Path(__file__).resolve().parents[1] / "Resources" / "Demo.mp4")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="silo-embedded-hls-") as directory:
        hls = Path(directory)
        subprocess.run([
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-stream_loop", "-1", "-i", str(args.media.resolve()),
            "-f", "lavfi", "-i", "sine=frequency=600:sample_rate=48000", "-t", "60", "-map", "0:v:0", "-map", "1:a:0",
            "-c:v", "libx264", "-preset", "ultrafast", "-vf", "scale=320:-2", "-force_key_frames", "expr:gte(t,n_forced*4)",
            "-c:a", "aac", "-f", "hls", "-hls_time", "4", "-hls_playlist_type", "vod",
            "-hls_segment_filename", str(hls / "segment%03d.ts"), str(hls / "main.m3u8"),
        ], check=True)
        with ThreadingHTTPServer(("127.0.0.1", args.port), EmbeddedFixture) as server:
            server.hls = hls
            server.delay_test = args.delay_test
            server.delay_preference_writes = 0
            server.state_lock = threading.Lock()
            server.enable_subtitles = False
            server.enable_remote_subtitles = False
            server.library_navigation = False
            server.opened_files = []
            server.replans = []
            server.media_revisions = set()
            server.subtitle_requests = []
            server.position = None
            variable = "MOONFIN_SILO_SUBTITLE_DELAY_URL" if args.delay_test else "MOONFIN_SILO_EMBEDDED_FIXTURE_URL"
            print(f"{variable}=http://127.0.0.1:{server.server_address[1]}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
