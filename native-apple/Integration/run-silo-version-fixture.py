#!/usr/bin/env python3
"""Verify an exact nondefault Silo edition through lease renewal on real HLS."""

import argparse
import runpy
import tempfile
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


RENEWAL = runpy.run_path(str(Path(__file__).with_name("run-silo-credential-renewal-fixture.py")))
BITMAP = RENEWAL["BITMAP"]
BASE = BITMAP["AUDIO_FIXTURE"]["BASE"]
ALT = RENEWAL["FILE"]
OFFSET = RENEWAL["OFFSET"]
DEFAULT = {"file_id": "fixture-file", "resolution": "720p", "edition_raw": "Theatrical"}
ALTERNATE = {"file_id": ALT, "resolution": "1080p", "edition_raw": "Director's Cut"}


class VersionFixture(RENEWAL["RenewalFixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if route.path == "/api/v2/playback/capabilities" and self.authorized():
            self.json({"allowed": True, "protocol_versions": [3], "installation_id": "fixture-install",
                       "features": ["fixed_media_file_v1"]})
        elif route.path == "/api/v2/catalog/items/movie-fixture" and self.authorized():
            self.json({**BASE["TITLE"], "versions": []})
        elif route.path == "/api/v2/catalog/items/movie-fixture/versions" and query == {"image_size": ["large"]}:
            if not self.authorized():
                self.json({"code": "profile_verification_required"}, 403)
                return
            with self.server.state_lock:
                self.server.version_reads += 1
            self.json({"items": [DEFAULT, ALTERNATE]})
        elif route.path == "/fixture/version":
            with self.server.state_lock:
                self.json({"versionReads": self.server.version_reads})
        else:
            super().do_GET()

    def do_POST(self):
        if urlsplit(self.path).path != "/api/v2/playback/start":
            return super().do_POST()
        body = self.body()
        if not self.authorized():
            self.json({"code": "profile_verification_required"}, 403)
            return
        if (self.server.expired or body.get("protocol_version") != 3 or body.get("file_id") != ALT
                or body.get("allow_alternate_versions") is not False or body.get("profile_id") != "fixture-family"
                or body.get("installation_id") != "fixture-install"):
            self.json({"code": "invalid_version"}, 422)
            return
        with self.server.state_lock:
            self.server.starts.append(body["file_id"])
        self.plan(0, OFFSET, 201)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8110)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="silo-version-hls-") as directory:
        base = Path(directory)
        bitmap, burned = base / "fixture.sup", base / "burned"
        BITMAP["write_bitmap"](bitmap)
        BITMAP["make_renditions"](base / "source.mkv", bitmap, base / "plain", burned)
        with ThreadingHTTPServer(("127.0.0.1", args.port), VersionFixture) as server:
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
            server.version_reads = 0
            print(f"MOONFIN_SILO_VERSION_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
