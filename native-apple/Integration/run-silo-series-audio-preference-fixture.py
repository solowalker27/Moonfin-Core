#!/usr/bin/env python3
"""Exercise an explicit Silo series audio choice across different HLS track orders."""

import argparse
import re
import runpy
import tempfile
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


AUDIO = runpy.run_path(str(Path(__file__).with_name("run-silo-audio-fixture.py")))
MAPPING = {"audio-first": ("episode-imdb-tt940-1-1", "effective-audio-first"),
           "audio-next": ("episode-imdb-tt940-1-2", "effective-audio-next")}
SERIES = "series-imdb-tt940"
SEASON = "season-imdb-tt940-1"
ROW = f"/api/v2/audio-prefs/{SERIES}"
FRENCH = {"title": "French Mix", "embedded_title": "French Movie Mix", "language": "fr",
          "codec": "aac", "channels": 1, "layout": "mono", "default": False}
ENGLISH = {"title": "English Tone", "embedded_title": "English Main", "language": "en",
           "codec": "aac", "channels": 1, "layout": "mono", "default": True}
REJECTED = {"title": "Unplayable Alternate", "embedded_title": "Unplayable", "language": "es", "codec": "aac"}
TRACKS = {"audio-first": [ENGLISH, FRENCH, REJECTED], "audio-next": [FRENCH, ENGLISH]}


def catalog_title(identifier):
    if identifier == SERIES:
        return {"content_id": SERIES, "type": "series", "title": "Series Audio Preferences"}
    session = next(session for session, (item_id, _) in MAPPING.items() if item_id == identifier)
    episode = 1 if session == "audio-first" else 2
    return {"content_id": identifier, "type": "episode", "title": f"Audio Episode {episode}",
            "series_id": SERIES, "season_number": 1, "episode_number": episode,
            "versions": [{"file_id": "advertised-" + session, "audio_tracks": [{"title": "Wrong File Mix"}]}]}


class SeriesAudioPreferenceFixture(AUDIO["AudioFixture"]):
    def reject(self):
        with self.server.state_lock:
            self.server.unexpected += 1
        return self.json({"code": "unexpected_audio_request"}, 422)

    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path
        query = parse_qs(route.query)
        if path == "/fixture/series-audio":
            with self.server.state_lock:
                return self.json({"starts": self.server.starts, "stops": self.server.stops,
                                  "preferenceReads": self.server.preference_reads, "writes": self.server.writes,
                                  "deniedReplans": self.server.denied_replans, "mediaRevisions": sorted(self.server.fragments),
                                  "unexpected": self.server.unexpected})
        if path == ROW:
            if not self.authorized() or query or self.headers.get("Cache-Control") != "no-cache":
                return self.reject()
            with self.server.state_lock:
                self.server.preference_reads += 1
                saved = self.server.saved_choice
            if saved is None:
                return self.json({"code": "not_found"}, 404)
            return self.json({**saved, "profile_id": "fixture-family", "series_id": SERIES})
        if path == "/api/v2/user/libraries" and self.authorized():
            return self.json({"items": [{"id": 1, "name": "Shows", "type": "series"}]})
        if path == "/api/v2/catalog" and self.authorized():
            return self.json({"items": [catalog_title(SERIES)], "page": {"has_more": False}})
        if path == f"/api/v2/catalog/series/{SERIES}/seasons" and self.authorized():
            return self.json({"items": [{"content_id": SEASON, "title": "Season 1", "season_number": 1}]})
        if path == f"/api/v2/catalog/items/{SEASON}/episodes" and self.authorized():
            return self.json({"items": [catalog_title(item) for item, _ in MAPPING.values()]})
        if path.startswith("/api/v2/catalog/items/") and path.endswith("/versions"):
            identifier = path.split("/")[-2]
            matches = [(session, file_id) for session, (item, file_id) in MAPPING.items() if item == identifier]
            if not self.authorized() or len(matches) != 1:
                return self.reject()
            session, file_id = matches[0]
            if query != {"image_size": ["large"], "file_id": [file_id]}:
                return self.reject()
            return self.json({"items": [{"file_id": "advertised-" + session, "audio_tracks": [{"title": "Wrong File Mix"}]},
                                        {"file_id": file_id, "audio_tracks": TRACKS[session]}]})
        if path.startswith("/api/v2/catalog/items/"):
            identifier = path.rsplit("/", 1)[-1]
            if self.authorized() and identifier in {SERIES, *(item for item, _ in MAPPING.values())}:
                return self.json(catalog_title(identifier))
        if path.startswith("/api/v2/playback/transcode/"):
            match = re.fullmatch(r"/api/v2/playback/transcode/(audio-first|audio-next)/([0-2])/(.*)", path)
            if match and (match[1] == "audio-next") == (match[2] == "2"):
                return self.video(f"{AUDIO['ROOT']}/{match[2]}/{match[3]}", query)
            return self.reject()
        return super().do_GET()

    def do_PUT(self):
        if urlsplit(self.path).path != ROW or not self.authorized():
            return self.reject()
        body = self.body()
        if body != {"audio_track_index": 1, "audio_language": "fr", "track_signature": FRENCH}:
            return self.reject()
        with self.server.state_lock:
            self.server.writes.append(body)
            self.server.saved_choice = body
        return self.response(204)

    def do_POST(self):
        path = urlsplit(self.path).path
        if path.startswith("/api/v2/playback/audio-") and path.endswith("/progress") and self.authorized():
            self.body()
            return self.response(204)
        if path not in ("/api/v2/playback/start", "/api/v2/playback/audio-first/replan"):
            return super().do_POST()
        body = self.body()
        if not self.authorized():
            return self.reject()
        if path.endswith("/start"):
            session = (body.get("file_id") or "").removeprefix("advertised-")
            if session not in MAPPING or body.get("audio_track_index") is not None or body.get("protocol_version") != 3:
                return self.reject()
            index = 0
            revision = 0
            if session == "audio-next":
                saved = (self.server.saved_choice or {}).get("track_signature")
                index = next((i for i, track in enumerate(TRACKS[session]) if track == saved), 1)
                revision = 2
                with self.server.state_lock:
                    self.server.next_rendition = 1 if index == 0 else 0
                    self.server.replans.append("next-episode")
            with self.server.state_lock:
                self.server.starts.append({"session": session, "index": index})
            return self.series_plan(session, revision, index, 0, 201)
        audio = body.get("selected_tracks", {}).get("audio", {})
        position = body.get("position_seconds", 0)
        if body.get("operation") != "track_change" or body.get("plan_attempt_key") != "series-audio-key-0" or position <= 0:
            return self.reject()
        if audio == {"id": "file:effective-audio-first:audio:2", "index": 2}:
            with self.server.state_lock:
                self.server.denied_replans += 1
            return self.json({"code": "audio_unavailable"}, 422)
        if audio != {"id": "file:effective-audio-first:audio:1", "index": 1}:
            return self.reject()
        with self.server.state_lock:
            self.server.replans.append("explicit-first")
        return self.series_plan("audio-first", 1, 1, position)

    def series_plan(self, session, revision, index, position, status=200):
        effective = MAPPING[session][1]
        self.json({"outcome": "playable", "session_id": session, "playback_plan": {
            "delivery": "server_remux_hls", "plan_id": f"series-audio-plan-{revision}",
            "plan_attempt_key": f"series-audio-key-{revision}", "effective_media_file_id": effective,
            "selected_tracks": {"audio": {"id": f"file:{effective}:audio:{index}", "index": index}},
            "stream": {"url": f"/api/v2/playback/transcode/{session}/{revision}/main.m3u8?st=audio-{revision}",
                       "container": "mp4", "protocol": "hls"},
            "timeline": {"player_start_seconds": position, "timeline_offset_seconds": 0},
        }}, status)

    def audio(self, revision):
        return self.server.next_rendition if revision == 2 else revision

    def do_DELETE(self):
        session = urlsplit(self.path).path.rsplit("/", 1)[-1]
        body = self.body()
        if not self.authorized() or session not in MAPPING or not body.get("stop_id"):
            return self.reject()
        with self.server.state_lock:
            self.server.stops.append(session)
        return self.response(204)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="silo-series-audio-preference-") as directory:
        folders = [Path(directory) / str(index) for index in range(2)]
        for folder, frequency in zip(folders, AUDIO["FREQUENCIES"]):
            AUDIO["create_rendition"](folder, frequency)
        with ThreadingHTTPServer(("127.0.0.1", args.port), SeriesAudioPreferenceFixture) as server:
            server.audio_media = folders
            server.state_lock = threading.Lock()
            server.library_navigation = False
            server.enable_subtitles = False
            server.enable_remote_subtitles = False
            server.starts = []
            server.stops = []
            server.writes = []
            server.replans = []
            server.fragments = {}
            server.preference_reads = 0
            server.denied_replans = 0
            server.saved_choice = None
            server.next_rendition = 0
            server.unexpected = 0
            print(f"MOONFIN_SILO_SERIES_AUDIO_PREFERENCE_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
