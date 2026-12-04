#!/usr/bin/env python3
"""Serve a local Silo v2 fixture for the native iPhone playback UI test."""

import argparse
import json
import re
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


TOKENS = {"access_token": "fixture-access", "refresh_token": "fixture-refresh", "expires_in": 3600,
          "user": {"id": "viewer", "username": "viewer"}}

TITLE = {
    "content_id": "movie-fixture",
    "type": "movie",
    "title": "Fixture Movie",
    "overview": "A short native playback fixture.",
    "year": 2026,
    "versions": [{"file_id": "fixture-file", "resolution": "720p"}],
}


class Fixture(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def response(self, status, data=b"", content_type="application/json", headers=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        if self.command != "HEAD":
            try:
                self.wfile.write(data)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def json(self, value, status=200):
        self.response(status, json.dumps(value).encode())

    def body(self):
        length = int(self.headers.get("Content-Length", "0"))
        return json.loads(self.rfile.read(length)) if length else {}

    def has_account(self):
        return self.headers.get("Authorization") == "Bearer fixture-access"

    def has_profile(self):
        if not self.has_account():
            return False
        profile = self.headers.get("X-Profile-Id")
        proof = self.headers.get("X-Profile-Token")
        return (profile == "fixture-family" and proof == "fixture-proof") or (profile == "fixture-open" and proof is None)

    def profile_title(self):
        if self.server.enable_subtitles and self.headers.get("X-Profile-Id") == "fixture-open":
            return {**TITLE, "versions": [{"file_id": "fixture-open-file", "resolution": "480p"}]}
        return TITLE

    def subtitle_inventory(self, replaced=False):
        if not self.server.enable_subtitles:
            return None
        family = self.headers.get("X-Profile-Id") == "fixture-family"
        variant = "family-2" if replaced else ("family-1" if family else "open-1")
        root = "/api/v2/stream/fixture-session/subtitles/"
        file_id = self.profile_title()["versions"][0]["file_id"]
        index = 0 if family else 2
        label = "English (external)" if family else "French (external)"
        selected = f"file:{file_id}:subtitle:{index}"
        return {"mode": "off", "inventory": [
            {"track_id": selected, "combined_index": index, "source": "external", "delivery": "sidecar",
             "label": label, "language": "en" if family else "fr",
             "url": f"{root}{index}.vtt?file_id={file_id}&st={variant}"},
            {"track_id": f"file:{file_id}:subtitle:3", "combined_index": 3, "source": "external",
             "delivery": "sidecar", "label": "Bitmap sidecar", "url": f"{root}3.sup?file_id={file_id}"},
            {"track_id": "file:wrong-file:subtitle:4", "combined_index": 4, "source": "external",
             "delivery": "sidecar", "label": "Other file", "url": f"{root}4.vtt?file_id=wrong-file"},
            {"track_id": f"file:{file_id}:subtitle:5", "combined_index": 5, "source": "embedded",
             "delivery": "sidecar", "label": "Built-in caption", "url": f"{root}5.vtt?file_id={file_id}"},
        ]}

    def subtitle(self, path, query):
        variant = query.get("st", [None])[0]
        record = {
            "family-1": (0, "fixture-family", "00:00:00.000", "00:00:19.500", "Family sidecar cue"),
            "family-2": (0, "fixture-family", "00:00:20.000", "00:00:49.500", "Family replacement cue"),
            "open-1": (2, "fixture-open", "00:00:00.000", "00:00:19.500", "Open profile cue"),
        }.get(variant)
        file_id = self.profile_title()["versions"][0]["file_id"]
        with self.server.state_lock:
            if (not record or not self.has_profile() or query.get("token") is not None
                    or path.rsplit("/", 1)[-1] != f"{record[0]}.vtt"
                    or self.headers.get("X-Profile-Id") != record[1] or query.get("file_id") != [file_id]):
                self.server.rejected_subtitle_requests += 1
                record = None
            elif self.command == "GET":
                self.server.subtitle_requests.append(variant)
        if record:
            self.response(200, f"WEBVTT\n\n{record[2]} --> {record[3]}\n{record[4]}\n".encode(), "text/vtt")
        else:
            self.json({"code": "invalid_token"}, 401)

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path
        if path == "/fixture/playback":
            with self.server.state_lock:
                self.json({"mediaRequests": self.server.media_requests, "position": self.server.position,
                           "replannedMediaRequests": self.server.replanned_media_requests,
                           "qualityCap": self.server.quality_cap, "replanPosition": self.server.replan_position,
                           "subtitleFixture": self.server.enable_subtitles, "subtitleRequests": self.server.subtitle_requests,
                           "rejectedSubtitleRequests": self.server.rejected_subtitle_requests,
                           "startFiles": self.server.start_files})
        elif path == "/api/v2/system/info":
            self.json({"api_major": 2, "server_version": "fixture"})
        elif path == "/api/v2/auth/device/capability" and not self.has_account():
            self.json({"state": "available", "cancel": True})
        elif path == "/api/v2/profiles" and self.has_account():
            self.json({"items": [
                {"id": "fixture-family", "name": "Family", "has_pin": True, "is_primary": True},
                {"id": "fixture-open", "name": "Unprotected", "has_pin": False},
            ]})
        elif path == "/api/v2/settings/values/effective" and self.has_profile() and self.server.library_navigation:
            values = parse_qs(target.query)
            if set(values.get("keys", [])) != {"ui.library_order", "ui.disabled_library_ids"}:
                self.json({"code": "validation_failed"}, 422)
                return
            profile = self.headers["X-Profile-Id"]
            with self.server.state_lock:
                self.json({"items": [{"key": key, "value": value} for key, value in self.server.navigation[profile].items()]})
        elif path == "/api/v2/user/libraries" and self.has_profile():
            if self.server.library_navigation:
                names = {1: ("Movies", "movies"), 2: ("Shows", "series"), 3: ("Archive", "movies")}
                include_hidden = parse_qs(target.query).get("include_hidden") == ["true"]
                profile = self.headers["X-Profile-Id"]
                with self.server.state_lock:
                    hidden = self.server.navigation[profile]["ui.disabled_library_ids"]
                    self.json({"items": [{"id": identifier, "name": names[identifier][0], "type": names[identifier][1],
                                           "sort_order": identifier}
                                         for identifier in (3, 2, 1) if include_hidden or identifier not in hidden]})
            else:
                self.json({"items": [{"id": "1", "name": "Movies", "type": "movies"}]})
        elif path == "/api/v2/home/layout" and self.has_profile():
            self.json({"sections": [
                {"id": "watch", "section_type": "continue_watching", "title": "Continue Watching"},
                {"id": "gems", "section_type": "hidden_gems", "title": "Hidden Gems"},
            ]})
        elif path == "/api/v2/home/sections/watch/items" and self.has_profile():
            self.json({"items": []})
        elif path == "/api/v2/home/sections/gems/items" and self.has_profile() and parse_qs(target.query) == {"image_size": ["medium"]}:
            self.json({"items": [self.profile_title()]})
        elif path == "/api/v2/catalog" and self.has_profile():
            self.json({"items": [self.profile_title()], "page": {"has_more": False}})
        elif path == "/api/v2/catalog/items/movie-fixture" and self.has_profile():
            self.json(self.profile_title())
        elif path == "/api/v2/playback/capabilities" and self.has_profile():
            self.json({"state": "available", "allowed": True, "protocol_versions": [3], "installation_id": "fixture-install"})
        elif path == "/api/v2/stream/fixture-session":
            query = parse_qs(target.query)
            if query.get("st") == ["fixture-signed"] and query.get("token") == ["fixture-access"]:
                self.media(replanned=query.get("v") == ["2"])
            else:
                self.json({"code": "invalid_token"}, 401)
        elif self.server.enable_subtitles and path.startswith("/api/v2/stream/fixture-session/subtitles/"):
            self.subtitle(path, parse_qs(target.query))
        else:
            self.json({"code": "not_found"}, 404)

    def do_PUT(self):
        route = urlsplit(self.path)
        prefix = "/api/v2/settings/values/"
        if not self.server.library_navigation or not route.path.startswith(prefix):
            self.json({"code": "not_found"}, 404)
            return
        body = self.body()
        if not self.has_profile() or self.headers["X-Profile-Id"] != "fixture-family":
            self.json({"code": "profile_required"}, 403)
            return
        key = route.path.removeprefix(prefix)
        value = body.get("value")
        if (key not in {"ui.library_order", "ui.disabled_library_ids"} or
                parse_qs(route.query) != {"scope": ["profile"]} or not isinstance(value, list) or
                not all(type(identifier) is int and 1 <= identifier <= 3 for identifier in value)):
            self.json({"code": "validation_failed"}, 422)
            return
        with self.server.state_lock:
            self.server.navigation["fixture-family"][key] = value
        self.log_message("Saved Silo navigation %s %s", key, value)
        self.json({})

    def do_POST(self):
        path = urlsplit(self.path).path
        body = self.body()
        if path == "/api/v2/auth/login":
            if body == {"username": "viewer", "password": "fixture-password"}:
                self.json(TOKENS)
            else:
                self.json({"code": "invalid_token"}, 401)
        elif path == "/api/v2/auth/device/start" and not self.has_account():
            with self.server.state_lock:
                self.server.device_approved = False
            self.json({"device_code": "fixture-device", "user_code": "4821-7730", "expires_in": 120,
                       "interval": 1, "verification_uri_complete": "/activate?code=48217730"}, 201)
        elif path == "/api/v2/auth/device/poll" and body.get("device_code") == "fixture-device" and not self.has_account():
            with self.server.state_lock:
                approved = self.server.device_approved
            self.json({"status": "approved", "tokens": TOKENS} if approved else {"status": "pending", "poll_after": 1})
        elif path == "/fixture/approve-device":
            with self.server.state_lock:
                self.server.device_approved = True
            self.response(204)
        elif path == "/api/v2/profiles/fixture-family/verify-pin" and self.has_account():
            self.json({"valid": True, "profile_token": "fixture-proof"} if body.get("pin") == "1234" else {"valid": False})
        elif path == "/api/v2/playback/start" and self.has_profile():
            file_id = self.profile_title()["versions"][0]["file_id"]
            if body.get("file_id") != file_id or body.get("protocol_version") != 3:
                self.json({"code": "validation_failed"}, 422)
                return
            with self.server.state_lock:
                self.server.start_files.append(file_id)
                self.server.media_requests = 0
                self.server.replanned_media_requests = 0
                self.server.quality_cap = None
                self.server.replan_position = None
                self.server.position = None
            self.json({
                "outcome": "playable",
                "session_id": "fixture-session",
                "playback_plan": {
                    "delivery": "original_http",
                    "plan_id": "fixture-plan-1",
                    "plan_attempt_key": "v3:fixture-plan-1",
                    "selected_tracks": {},
                    "subtitle": self.subtitle_inventory(),
                    "stream": {"url": "/api/v2/stream/fixture-session?st=fixture-signed", "container": "mp4", "headers": {}},
                    "timeline": {"player_start_seconds": 0, "timeline_offset_seconds": 0},
                },
            }, 201)
        elif path == "/api/v2/playback/fixture-session/replan" and self.has_profile():
            if (body.get("operation") != "quality_change" or body.get("failed_plan_id") != "fixture-plan-1"
                    or body.get("plan_attempt_key") != "v3:fixture-plan-1" or "position_seconds" not in body):
                self.json({"code": "validation_failed"}, 422)
                return
            with self.server.state_lock:
                self.server.replan_position = body["position_seconds"]
                self.server.quality_cap = body.get("bandwidth_cap_kbps")
            self.json({
                "outcome": "playable",
                "session_id": "fixture-session",
                "playback_plan": {
                    "delivery": "original_http",
                    "plan_id": "fixture-plan-2",
                    "plan_attempt_key": "v3:fixture-plan-2",
                    "selected_tracks": {},
                    "subtitle": self.subtitle_inventory(replaced=True),
                    "stream": {"url": "/api/v2/stream/fixture-session?st=fixture-signed&v=2", "container": "mp4", "headers": {}},
                    "timeline": {"player_start_seconds": 0 if self.server.enable_subtitles else body["position_seconds"],
                                 "timeline_offset_seconds": 20 if self.server.enable_subtitles else 0},
                },
            })
        elif path in ("/api/v2/playback/fixture-session/progress", "/api/v2/auth/logout") and self.has_account():
            self.response(204)
        else:
            self.json({"code": "not_found"}, 404)

    def do_DELETE(self):
        body = self.body()
        if urlsplit(self.path).path == "/api/v2/playback/fixture-session" and self.has_profile() and body.get("stop_id"):
            with self.server.state_lock:
                self.server.position = body.get("position")
            self.response(204)
        else:
            self.json({"code": "not_found"}, 404)

    def media(self, replanned=False):
        media = self.server.media
        headers = {"Accept-Ranges": "bytes"}
        requested = self.headers.get("Range")
        if requested:
            match = re.fullmatch(r"bytes=(\d+)-(\d*)", requested)
            if not match:
                self.response(416, headers={"Content-Range": f"bytes */{len(media)}"})
                return
            start = int(match[1])
            end = min(int(match[2]) if match[2] else len(media) - 1, len(media) - 1)
            if start > end:
                self.response(416, headers={"Content-Range": f"bytes */{len(media)}"})
                return
            headers["Content-Range"] = f"bytes {start}-{end}/{len(media)}"
            payload = media[start:end + 1]
            status = 206
        else:
            payload = media
            status = 200
        if self.command == "GET":
            with self.server.state_lock:
                self.server.media_requests += 1
                if replanned:
                    self.server.replanned_media_requests += 1
        self.response(status, payload, "video/mp4", headers)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8098)
    parser.add_argument("--library-navigation", action="store_true")
    parser.add_argument("--media", type=Path, default=Path(__file__).resolve().parents[1] / "Resources" / "Demo.mp4")
    parser.add_argument("--subtitles", action="store_true")
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), Fixture) as server:
        server.media = args.media.read_bytes()
        server.enable_subtitles = args.subtitles
        server.subtitle_requests = []
        server.start_files = []
        server.rejected_subtitle_requests = 0
        server.state_lock = threading.Lock()
        server.library_navigation = args.library_navigation
        server.navigation = {
            "fixture-family": {"ui.library_order": [1, 2, 3], "ui.disabled_library_ids": [3]},
            "fixture-open": {"ui.library_order": [], "ui.disabled_library_ids": []},
        }
        server.position = None
        server.media_requests = 0
        server.replanned_media_requests = 0
        server.quality_cap = None
        server.replan_position = None
        server.device_approved = False
        print(f"MOONFIN_SILO_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
