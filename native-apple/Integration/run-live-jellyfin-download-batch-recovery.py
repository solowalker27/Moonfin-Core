#!/usr/bin/env python3
"""Verify one recovered native episode download batch on disposable stock Jellyfin."""

import argparse
from http.server import ThreadingHTTPServer
import hashlib
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
import tempfile
from threading import Event, Lock, Thread
from urllib.parse import parse_qs, urlencode, urlsplit


ROOT = Path(__file__).resolve().parents[1]
EDITION = runpy.run_path(str(ROOT / "Integration/run-download-edition-fixture.py"))
DVR = runpy.run_path(str(ROOT / "Integration/run-live-jellyfin-dvr.py"))
BROWSE = runpy.run_path(str(ROOT / "Integration/run-live-jellyfin-library-browse-search.py"))
ACTIVE = runpy.run_path(str(ROOT / "Integration/run-live-jellyfin-active-recording.py"))
TEST = ("MoonfinNativeTests/LiveDownloadTerminalNoticeTests/"
        "testStockRecoveredSmartOriginalBatchNotifiesOnceAndPlaysItsLocalEpisodes")
SERIES = "Offline Lantern Workshop"


def prepare(root):
    show = root / "media" / SERIES
    season = show / "Season 01"
    season.mkdir(parents=True)
    (show / "tvshow.nfo").write_text(f"<tvshow><title>{SERIES}</title><year>2025</year></tvshow>\n")
    files = {}
    for number, title in enumerate(("Gather the Pieces", "Hang the Lantern", "Store the Tools"), 1):
        stem = season / f"{SERIES} S01E{number:02}"
        stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{title}</title><season>1</season><episode>{number}</episode></episodedetails>\n")
        file = stem.with_suffix(".mp4")
        subprocess.run([
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", f"testsrc2=size={240 + number * 40}x180:rate=12",
            "-t", "9", "-an", "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(file),
        ], check=True)
        files[number] = file
    return files


class RecoveryRelay(BROWSE["LibraryRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def exchange(self):
        route = urlsplit(self.path)
        backend = self.server
        if route.path.startswith("/fixture/"):
            if self.headers.get("X-Moonfin-Fixture-Key") != backend.fixture_key:
                return self.reply(404)
            if route.path == "/fixture/release" and self.command == "POST":
                backend.released.set()
                return self.reply(204)
            if route.path == "/fixture/offline" and self.command == "POST":
                backend.offline.set()
                return self.reply(204)
            if route.path == "/fixture/state" and self.command == "GET":
                with backend.lock:
                    data = json.dumps(backend.receipt).encode()
                return self.reply(200, data)
            return self.reply(404)
        if backend.offline.is_set():
            with backend.lock:
                backend.receipt["blocked"] += 1
            return self.reply(503)
        parts = route.path.strip("/").split("/")
        if self.command == "GET" and len(parts) == 3 and parts[0].lower() == "items" and parts[2].lower() == "download":
            item = parts[1]
            authorization = self.headers.get("Authorization", "")
            query = {name.lower(): values[0] for name, values in parse_qs(route.query).items()}
            with backend.lock:
                backend.receipt["downloads"].append({
                    "item": item, "authorized": any(f'Token="{token}"' in authorization for token in backend.tokens),
                    "source": query.get("mediasourceid"),
                })
            if item == backend.held_item and not backend.released.wait(45):
                return self.reply(504)
        return super().exchange()

    do_GET = do_POST = do_HEAD = do_DELETE = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    parser.add_argument("--xctestrun", type=Path, required=True)
    parser.add_argument("--result", type=Path, required=True)
    options = parser.parse_args()
    if options.result.exists():
        parser.error("--result must be a new result bundle.")

    with tempfile.TemporaryDirectory(prefix="moonfin-stock-download-batch-") as work:
        root = Path(work)
        files = prepare(root)
        for name in ("config", "cache"):
            (root / name).mkdir()
        docker = ACTIVE["docker"]
        container = docker("run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
                           "--mount", f"type=bind,source={root / 'config'},target=/config",
                           "--mount", f"type=bind,source={root / 'cache'},target=/cache",
                           "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                           "ghcr.io/jellyfin/jellyfin:12.4")
        try:
            address = "http://" + docker("port", container, "8096/tcp")
            admin = EDITION["Jellyfin"](address)
            DVR["initialize_server"](admin, secrets.token_urlsafe(18))
            owner_name, peer_name = "offline-batch-owner", "offline-batch-peer"
            viewer, user, password = EDITION["ordinary_downloader"](admin, owner_name)
            _, peer, peer_password = EDITION["ordinary_downloader"](admin, peer_name)
            admin.add_library("Offline Lantern Fixture", "tvshows", "/media")
            admin.request("/Library/Refresh", "POST")

            def episodes():
                query = urlencode({"Recursive": "true", "IncludeItemTypes": "Series"})
                series = next((item for item in viewer.request(f"/Users/{user}/Items?{query}")["Items"]
                               if item["Name"] == SERIES), None)
                if not series:
                    return None
                query = urlencode({"UserId": user, "Fields": "MediaSources"})
                rows = viewer.request(f"/Shows/{series['Id']}/Episodes?{query}")["Items"]
                return (series, rows) if len(rows) == len(files) else None

            series, rows = ACTIVE["wait_for"](episodes, "Stock Jellyfin did not import the three authored episodes.", attempts=55)
            members = []
            for row in sorted(rows, key=lambda item: item["IndexNumber"]):
                source, = row["MediaSources"]
                number = row["IndexNumber"]
                expected = files[number].read_bytes()
                if source["Id"] != row["Id"] or viewer.request(f"/Items/{row['Id']}/Download") != expected:
                    raise RuntimeError("The ordinary viewer did not receive the canonical stock episode's exact Original.")
                members.append({"id": row["Id"], "source": source["Id"], "number": number,
                                "sha256": hashlib.sha256(expected).hexdigest()})
            state = {"version": admin.request("/System/Info/Public")["Version"], "members": members, "downloads": [], "blocked": 0}
            with ThreadingHTTPServer(("127.0.0.1", 0), RecoveryRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = user
                relay.lock = Lock()
                relay.tokens = set()
                relay.released = Event()
                relay.offline = Event()
                relay.receipt = state
                relay.held_item = members[1]["id"]
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                environment = {
                    "MOONFIN_OFFLINE_BATCH_URL": f"http://127.0.0.1:{relay.server_port}",
                    "MOONFIN_OFFLINE_BATCH_KEY": relay.fixture_key,
                    "MOONFIN_OFFLINE_BATCH_USER": owner_name, "MOONFIN_OFFLINE_BATCH_PASSWORD": password,
                    "MOONFIN_OFFLINE_BATCH_PEER": peer_name, "MOONFIN_OFFLINE_BATCH_PEER_PASSWORD": peer_password,
                    "MOONFIN_OFFLINE_BATCH_SERIES": series["Id"], "MOONFIN_OFFLINE_BATCH_TITLE": series["Name"],
                }
                try:
                    EDITION["run_hosted_test"](options.device, options.xctestrun.resolve(), options.result.resolve(), environment, TEST)
                finally:
                    relay.released.set()
                    relay.shutdown()
                    thread.join()
                    with relay.lock:
                        print(json.dumps(state, sort_keys=True), flush=True)
                expected = [{"item": member["id"], "authorized": True, "source": None} for member in members[:2]]
                if sorted(state["downloads"], key=lambda event: event["item"]) != sorted(expected, key=lambda event: event["item"]) or state["blocked"]:
                    raise RuntimeError("Restore or local playback accessed a foreign, repeated, or unavailable stock route.")
        finally:
            docker("stop", container)


if __name__ == "__main__":
    main()
