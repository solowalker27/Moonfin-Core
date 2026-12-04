#!/usr/bin/env python3
"""Rotate the credentials and HLS lease for one playing Silo household session."""

import argparse
import re
import runpy
import tempfile
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


BITMAP = runpy.run_path(str(Path(__file__).with_name("run-silo-bitmap-subtitle-fixture.py")))
ROOT, SESSION, FILE, OFFSET = (BITMAP[key] for key in ("HLS", "SESSION", "FILE", "OFFSET"))
AUDIO, SUBTITLE = (BITMAP[key] for key in ("AUDIO", "TRACK"))
OLD_TOKEN = "fixture-access"
NEW_TOKEN = "renewed-access"


class RenewalFixture(BITMAP["BitmapFixture"]):
    def has_account(self):
        token = NEW_TOKEN if self.server.expired else OLD_TOKEN
        return self.headers.get("Authorization") == f"Bearer {token}"

    @staticmethod
    def audio(_):
        return 0

    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/fixture/credentials":
            with self.server.state_lock:
                self.json({"starts": self.server.starts, "refreshes": self.server.refreshes,
                           "progress": self.server.progress_samples, "replans": self.server.replans,
                           "mediaRevisions": sorted(self.server.fragments), "stop": self.server.position})
        elif route.path.startswith(ROOT + "/"):
            self.video(route.path, parse_qs(route.query))
        else:
            super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        handled = ("/fixture/credentials/expire", "/api/v2/auth/refresh", "/api/v2/playback/start",
                   f"/api/v2/playback/{SESSION}/progress", f"/api/v2/playback/{SESSION}/replan")
        if path not in handled:
            return super().do_POST()
        body = self.body()
        with self.server.state_lock:
            if path == "/fixture/credentials/expire":
                if not self.server.fragments.get(0):
                    self.json({"code": "media_not_playing"}, 409)
                    return
                self.server.expired = True
                self.response(204)
            elif path == "/api/v2/auth/refresh":
                if not self.server.expired or body != {"refresh_token": "fixture-refresh"} or self.server.refreshes:
                    self.json({"code": "invalid_token"}, 401)
                    return
                self.server.refreshes += 1
                self.json({"access_token": NEW_TOKEN, "refresh_token": "renewed-refresh", "expires_in": 3600})
            elif not self.has_account():
                self.json({"code": "invalid_token"}, 401)
            elif not self.authorized():
                self.json({"code": "profile_verification_required"}, 403)
            elif path.endswith("/start"):
                if self.server.expired or body.get("file_id") != "fixture-file" or body.get("protocol_version") != 3:
                    self.json({"code": "invalid_start"}, 422)
                    return
                self.server.starts.append(body["file_id"])
                self.plan(0, OFFSET, 201)
            elif path.endswith("/progress"):
                if self.server.expired:
                    self.server.progress_samples.append({"position": body.get("position"), "paused": body.get("is_paused")})
                self.response(204)
            else:
                self.replan(body)

    def replan(self, body):
        position = body.get("position_seconds", 0)
        if (not self.server.expired or self.server.refreshes != 1 or self.server.replans
                or body.get("operation") != "track_change" or body.get("failed_plan_id") != "renewal-plan-0"
                or body.get("plan_attempt_key") != "renewal-key-0" or not body.get("replan_request_id")
                or body.get("selected_tracks") != {"audio": AUDIO, "subtitle": SUBTITLE}
                or not OFFSET + 1 < position < OFFSET + 58):
            self.json({"code": "invalid_replan"}, 422)
            return
        self.server.replans.append({"position": position, "audio": AUDIO["index"], "subtitle": SUBTITLE["index"]})
        self.plan(1, position, 200)

    def plan(self, revision, position, status=200):
        inventory = [{"track_id": SUBTITLE["id"], "combined_index": SUBTITLE["index"], "source": "embedded",
                      "delivery": "sidecar", "codec": "hdmv_pgs_subtitle", "label": "Bitmap PGS", "language": "en"}]
        self.json({"outcome": "playable", "session_id": SESSION, "playback_plan": {
            "delivery": "server_transcode_hls", "plan_id": f"renewal-plan-{revision}", "plan_attempt_key": f"renewal-key-{revision}",
            "effective_media_file_id": FILE, "selected_tracks": {"audio": AUDIO, "subtitle": SUBTITLE},
            "subtitle": {"mode": "burn_in", "track_id": SUBTITLE["id"], "inventory": inventory},
            "stream": {"url": f"{ROOT}/{revision}/main.m3u8?st=renewal-{revision}", "container": "mp4", "protocol": "hls"},
            "timeline": {"player_start_seconds": position - OFFSET, "timeline_offset_seconds": OFFSET},
        }}, status)

    def video(self, path, query):
        match = re.fullmatch(re.escape(ROOT) + r"/([01])/(main\.m3u8|init\.mp4|segment[0-9]+\.m4s)", path)
        if not match:
            self.json({"code": "not_found"}, 404)
            return
        phase, name = match.groups()
        revision = int(phase)
        with self.server.state_lock:
            token = NEW_TOKEN if self.server.expired else OLD_TOKEN
            authorized = (query == {"st": [f"renewal-{phase}"], "token": [token]}
                          and revision == int(self.server.expired) == len(self.server.replans))
        if not authorized:
            self.json({"code": "invalid_token"}, 401)
            return
        file = self.server.audio_media[0] / name
        if not file.is_file():
            self.json({"code": "not_found"}, 404)
            return
        if name == "main.m3u8":
            authorization = f"?st=renewal-{phase}&token={token}"
            lines = file.read_text().splitlines()
            manifest = "\n".join(
                (line.replace('URI="init.mp4"', f'URI="init.mp4{authorization}"') if line.startswith("#") or not line
                 else line + authorization)
                for line in lines
            ) + "\n"
            self.response(200, manifest.encode(), "application/vnd.apple.mpegURL", {"Cache-Control": "no-store"})
            return
        if self.command == "GET" and name.endswith(".m4s"):
            with self.server.state_lock:
                self.server.fragments.setdefault(revision, set()).add(name)
        self.response(200, file.read_bytes(), "video/mp4")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8109)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="silo-renewal-hls-") as directory:
        base = Path(directory)
        bitmap, burned = base / "fixture.sup", base / "burned"
        BITMAP["write_bitmap"](bitmap)
        BITMAP["make_renditions"](base / "source.mkv", bitmap, base / "plain", burned)
        with ThreadingHTTPServer(("127.0.0.1", args.port), RenewalFixture) as server:
            server.audio_media = [burned]
            server.state_lock = threading.Lock()
            server.enable_subtitles = False
            server.enable_remote_subtitles = False
            server.library_navigation = False
            server.expired = False
            server.starts = []
            server.progress_samples = []
            server.replans = []
            server.fragments = {}
            server.refreshes = 0
            server.position = None
            print(f"MOONFIN_SILO_RENEWAL_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
