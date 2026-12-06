#!/usr/bin/env python3
"""Verify remembered Silo series subtitles across authorized real playback sessions."""
import argparse
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


QUEUE = runpy.run_path(str(Path(__file__).with_name("run-silo-season-queue-fixture.py")))
SERIES = "series-imdb-tt940"
FIRST = "episode-imdb-tt940-1-1"
SECOND = "episode-imdb-tt940-1-2"
SCOPE = "season-imdb-tt940-1"
SESSION = {"pref-first": (FIRST, "pref-effective-first", 18, 16),
           "pref-next": (SECOND, "pref-effective-next", 11.5, 9.5)}
LANGUAGE = "playback.subtitle_language"
MODE = "playback.subtitle_mode"
ROW = f"/api/v2/subtitle-prefs/{SERIES}"
SETTINGS = {key: f"/api/v2/settings/values/{key}" for key in (LANGUAGE, MODE)}


def title(identifier):
    if identifier == SERIES:
        return {"content_id": SERIES, "type": "series", "title": "Remember Series Captions", "play_content_id": FIRST}
    session = next(session for session, fields in SESSION.items() if fields[0] == identifier)
    return {"content_id": identifier, "type": "episode", "title": "First Episode" if identifier == FIRST else "Next Episode",
            "series_id": SERIES, "versions": [{"file_id": "file-" + session}],
            "user_state": {"played": False, "position_seconds": SESSION[session][2]}}


def track(session, index):
    file = SESSION[session][1]
    result = {"track_id": f"file:{file}:subtitle:{index}", "combined_index": index,
              "source": "external" if index in (3, 7) else "downloaded",
              "codec": "subrip", "delivery": "sidecar", "language": "fr",
              "label": "French SDH" if index in (3, 7) else "Downloaded French",
              "forced": False, "hearing_impaired": index in (3, 7),
              "url": f"/api/v2/stream/{session}/subtitles/{index}.vtt?file_id={file}"}
    if index == 9:
        result["url"] += "&downloaded_subtitle_id=fixture-caption"
    return result


class TrackPreferencesFixture(QUEUE["SeasonQueueFixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        path = route.path
        if path == "/fixture/track-preferences":
            with self.server.state_lock:
                self.json({"events": self.server.events, "media": self.server.media_by_session,
                           "writes": self.server.writes, "caption_reads": self.server.caption_reads,
                           "unexpected": self.server.unexpected})
        elif path == "/api/v2/catalog" and self.authorized():
            self.json({"items": [title(SERIES)], "page": {"has_more": False}})
        elif path == f"/api/v2/catalog/series/{SERIES}/seasons" and self.authorized():
            if query != {"image_size": ["medium"], "include_artwork": ["true"]}:
                return self.reject()
            self.json({"items": [{"content_id": SCOPE, "type": "season", "title": "Season 1", "season_number": 1}]})
        elif path == f"/api/v2/catalog/items/{SCOPE}/episodes" and self.authorized():
            if query != {"image_size": ["medium"]}:
                return self.reject()
            self.json({"items": [title(FIRST), title(SECOND)]})
        elif path.startswith("/api/v2/catalog/items/"):
            identifier = path.rsplit("/", 1)[-1]
            if not self.authorized() or query != {"image_size": ["large"]} or identifier not in (SERIES, FIRST, SECOND):
                return self.reject()
            self.json(title(identifier))
        elif path.startswith("/api/v2/stream/") and "/subtitles/" in path:
            return self.caption(path, query)
        else:
            super().do_GET()

    def caption(self, path, query):
        pieces = path.split("/")
        if not self.authorized() or len(pieces) != 7 or pieces[4] not in SESSION:
            return self.reject()
        session = pieces[4]
        try:
            index = int(Path(pieces[6]).stem)
        except ValueError:
            return self.reject()
        if index not in ((3, 9) if session == "pref-first" else (7,)):
            return self.reject()
        expected = parse_qs(urlsplit(track(session, index)["url"]).query)
        if query != expected:
            return self.reject()
        with self.server.state_lock:
            self.server.caption_reads.append(index)
        cue = {3: "First series subtitle", 7: "Remembered series subtitle", 9: "Downloaded fixture cue"}[index]
        self.response(200, f"WEBVTT\n\n00:00:10.000 --> 00:01:45.000\n{cue}\n".encode(), "text/vtt")

    def do_PUT(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        path = route.path
        body = self.body()
        if not self.authorized():
            return self.reject()
        with self.server.state_lock:
            last = self.server.events[-1] if self.server.events else {}
            session = last.get("session") if last.get("kind") == "start" else None
        if session not in SESSION:
            return self.reject()
        mode = "always" if session == "pref-first" else "off"
        language = "fr" if session == "pref-first" else None
        if path == ROW:
            expected = {"subtitle_track_index": 3 if language else -1, "subtitle_language": language or "",
                        "subtitle_mode": mode}
            if language:
                expected["track_signature"] = {"source": "external", "language": "fr", "codec": "subrip",
                                               "label": "French SDH", "forced": False, "hearing_impaired": True}
            if query or body != expected:
                return self.reject()
            kind = "row"
        elif path in SETTINGS.values():
            kind = "language" if path == SETTINGS[LANGUAGE] else "mode"
            if query != {"scope": ["profile_series"], "series_id": [SERIES]}:
                return self.reject()
            if body != {"value": language if kind == "language" else mode}:
                return self.reject()
        else:
            return self.reject()
        with self.server.state_lock:
            self.server.writes.append({"session": session, "kind": kind})
        self.response(204)

    def start_playback(self, body):
        file = body.get("file_id") or ""
        session = file.removeprefix("file-")
        if (not self.authorized() or session not in SESSION or body.get("start_position") != SESSION[session][2]
                or body.get("profile_id") != "fixture-family" or body.get("installation_id") != "fixture-install"
                or body.get("protocol_version") != 3):
            return self.reject()
        _, effective, start, offset = SESSION[session]
        with self.server.state_lock:
            inherited = {entry["kind"] for entry in self.server.writes if entry["session"] == "pref-first"}
            self.server.events.append({"kind": "start", "session": session, "file": file, "position": start})
            self.server.media_by_session[session] = 0
        if session == "pref-first":
            subtitle = {"mode": "off", "inventory": [track(session, 3), track(session, 9)]}
        else:
            subtitle = {"mode": "off", "inventory": [track(session, 7)]}
            if inherited == {"row", "mode", "language"}:
                subtitle.update({"mode": "render", "track_id": f"file:{effective}:subtitle:7"})
        self.json({"outcome": "playable", "session_id": session, "playback_plan": {
            "delivery": "original_http", "plan_id": session, "requested_media_file_id": file, "effective_media_file_id": effective,
            "stream": {"url": f"/api/v2/stream/{session}?st=queue-fixture", "container": "mp4"},
            "subtitle": subtitle, "timeline": {"player_start_seconds": start - offset, "timeline_offset_seconds": offset},
        }}, 201)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8125)
    parser.add_argument("--media", type=Path, required=True)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), TrackPreferencesFixture) as server:
        server.state_lock = threading.Lock()
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        server.media = args.media.read_bytes()
        server.media_requests = 0
        server.events = []
        server.media_by_session = {}
        server.writes = []
        server.caption_reads = []
        server.unexpected = 0
        print(f"MOONFIN_SILO_TRACK_PREFERENCES_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
