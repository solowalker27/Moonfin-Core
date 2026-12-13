#!/usr/bin/env python3
"""Serve authorized Silo edition choices and distinct pre-selected HLS tracks."""

import runpy
import tempfile
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


AUDIO = runpy.run_path(str(Path(__file__).with_name("run-silo-audio-fixture.py")))
FILE = AUDIO["FILE"]
ROOT = AUDIO["ROOT"]
SESSION = AUDIO["SESSION"]
SIDECARS = AUDIO["SIDECARS"]
OFFSET = AUDIO["OFFSET"]
TITLE = {**AUDIO["BASE"]["TITLE"], "user_state": {"position_seconds": OFFSET + 2}}
STANDARD = {"file_id": "fixture-file", "file_name": "Standard Cut.mkv", "audio_tracks": [
    {"title": "Standard English"}, {"title": "Standard Commentary"},
]}
ALT = {"file_id": FILE, "file_name": "Extended Cut.mkv", "audio_tracks": [
    {"title": "English Tone"}, {"title": "French Tone"},
], "subtitle_tracks": [
    {"index": 13, "embedded_title": "Embedded Choice", "language": "en", "codec": "subrip", "external": False},
    {"index": 40, "embedded_title": "Sidecar One", "codec": "srt", "external": True},
    {"index": 41, "embedded_title": "Sidecar Two", "codec": "srt", "external": True},
]}


class PreplayFixture(AUDIO["AudioFixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/fixture/preplay":
            with self.server.state_lock:
                return self.json({"starts": self.server.starts, "stops": self.server.stops,
                                  "captions": self.server.captions, "mediaReads": len(self.server.fragments.get(0, [])),
                                  "preferenceWrites": self.server.preference_writes})
        if route.path == "/fixture/preplay/probe":
            return self.probe("0")
        if route.path == "/api/v2/catalog/items/movie-fixture" and self.authorized():
            return self.json({**TITLE, "versions": [STANDARD, ALT]})
        if route.path == "/api/v2/playback/capabilities" and self.authorized():
            return self.json({"allowed": True, "installation_id": "fixture-install", "protocol_versions": [3],
                              "features": ["fixed_media_file_v1"]})
        if route.path.startswith(SIDECARS + "/"):
            query = parse_qs(route.query)
            expected = {"file_id": [FILE], "st": ["preplay-caption"], "embedded_stream_index": ["13"]}
            if not self.authorized() or route.path != f"{SIDECARS}/2.vtt" or query != expected:
                return self.json({"code": "subtitle_access_denied"}, 403)
            with self.server.state_lock:
                self.server.captions.append(2)
            return self.response(200, b"WEBVTT\n\n00:01:14.000 --> 00:02:10.000\nPreselected native cue\n", "text/vtt")
        return super().do_GET()

    def do_POST(self):
        route = urlsplit(self.path).path
        if route != "/api/v2/playback/start":
            return super().do_POST()
        body = self.body()
        if not self.authorized():
            return self.json({"code": "profile_required"}, 403)
        with self.server.state_lock:
            first = not self.server.starts
            audio = 1 if first else None
            subtitle = 2 if first else None
            original = body.get("client_playback_context", {}).get("deliveries", {}).get("original_http", {})
            if (len(self.server.starts) >= 2 or body.get("file_id") != FILE or body.get("profile_id") != "fixture-family"
                    or body.get("allow_alternate_versions") is not False or body.get("start_position") != OFFSET + 2
                    or body.get("audio_track_index") != audio or body.get("subtitle_track_index") != subtitle
                    or original.get("enabled") is not False):
                return self.json({"code": "wrong_preplay_choice"}, 422)
            self.server.starts.append({"file": FILE, "audio": audio, "subtitle": subtitle, "position": body["start_position"]})
            self.server.active_audio = audio or 0
            self.server.fragments = {}
        audio_choice = {"id": f"file:{FILE}:audio:{self.server.active_audio}", "index": self.server.active_audio}
        selected = {"audio": audio_choice}
        captions = {"mode": "off"}
        if first:
            key = f"file:{FILE}:subtitle:2"
            selected["subtitle"] = {"id": key, "index": 2}
            captions = {"mode": "render", "track_id": key, "inventory": [{
                "track_id": key, "combined_index": 2, "source": "embedded", "codec": "subrip",
                "label": "Embedded Choice", "delivery": "sidecar",
                "url": f"{SIDECARS}/2.vtt?file_id={FILE}&embedded_stream_index=13&st=preplay-caption",
            }]}
        return self.json({"outcome": "playable", "session_id": SESSION, "playback_plan": {
            "delivery": "server_remux_hls", "plan_id": "preplay-plan", "plan_attempt_key": "preplay-key",
            "effective_media_file_id": FILE, "selected_tracks": selected, "subtitle": captions,
            "stream": {"url": f"{ROOT}/0/main.m3u8?st=audio-0", "container": "mp4", "protocol": "hls"},
            "timeline": {"player_start_seconds": 2, "timeline_offset_seconds": OFFSET},
        }}, 201)

    def do_DELETE(self):
        body = self.body()
        if urlsplit(self.path).path != f"/api/v2/playback/{SESSION}" or not self.authorized() or not body.get("stop_id"):
            return self.json({"code": "unknown_session"}, 404)
        with self.server.state_lock:
            self.server.stops.append(body.get("position"))
        return self.response(204)

    def do_PUT(self):
        self.body()
        with self.server.state_lock:
            self.server.preference_writes += 1
        self.json({"code": "unexpected_preference_write"}, 405)

    def audio(self, revision):
        return self.server.active_audio


def main():
    with tempfile.TemporaryDirectory(prefix="silo-preplay-") as directory:
        folders = [Path(directory) / str(index) for index in range(2)]
        for folder, frequency in zip(folders, AUDIO["FREQUENCIES"]):
            AUDIO["create_rendition"](folder, frequency)
        with ThreadingHTTPServer(("127.0.0.1", 0), PreplayFixture) as server:
            server.audio_media = folders
            server.state_lock = threading.Lock()
            server.enable_subtitles = False
            server.enable_remote_subtitles = False
            server.library_navigation = False
            server.replans = []
            server.starts = []
            server.stops = []
            server.captions = []
            server.fragments = {}
            server.active_audio = 0
            server.preference_writes = 0
            server.progress_reports = []
            print(f"MOONFIN_SILO_PREPLAY_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
