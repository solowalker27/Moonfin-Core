#!/usr/bin/env python3
"""Verify stock Jellyfin iPhone Countdown Movie Details with explicit Radarr and Seerr contracts."""

import argparse
from datetime import date, timedelta
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock, Thread
from urllib.parse import parse_qs, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
STOCK = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-local-issue.py"))
ROOT = "/Moonfin/Seerr/Api"
CONTROL = "/fixture/countdown-movie/"
SONARR = "/Moonfin/Seerr/Sonarr/Calendar"
RADARR = "/Moonfin/Seerr/Radarr/Calendar"
TEST = ("MoonfinNativeUITests/ReleaseCalendarCountdownUITests/"
        "testCountdownFeaturedMovieOpensExactAuthorizedLocalOrUnlinkedSeerrDetails")


class CountdownMovieRelay(STOCK["LIBRARY"]["LibraryRelay"]):
    def exchange(self):
        route = urlsplit(self.path)
        server = self.server
        if route.path.startswith(CONTROL):
            if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
                return self.reply(404)
            phase = route.path.removeprefix(CONTROL)
            with server.lock:
                if self.command == "POST" and phase in ("wrong-kind", "denied", "conflict", "seerr", "other-viewer"):
                    server.phase = phase
                elif phase != "state" or self.command != "GET":
                    return self.reply(404)
                return self.reply(200, json.dumps(server.receipt).encode())

        if route.path in {"/Moonfin/Ping", SONARR, RADARR, "/Moonfin/Seerr/Status"} or route.path.startswith(ROOT + "/"):
            if not self.is_viewer(f"/Users/{server.viewer_id}/Items"):
                # The general server discovery handshake may ask for capability before sign-in.
                if route.path != "/Moonfin/Ping":
                    with server.lock:
                        server.receipt["unscopedReads"] += 1
                return self.reply(401)
            if self.command != "GET":
                with server.lock:
                    server.receipt["writes"] += 1
                return self.reply(403)
            return self.companion(route)
        return super().exchange()

    do_GET = exchange
    do_POST = exchange
    do_DELETE = exchange

    def companion(self, route):
        server = self.server
        stock = server.stock
        path = route.path
        if path == "/Moonfin/Ping":
            payload = {"installed": True, "settingsSyncEnabled": True, "calendarAvailable": True,
                       "seerrEnabled": True, "calendarReminders": False}
        elif path in {SONARR, RADARR}:
            query = parse_qs(route.query)
            if set(query) - {"unmonitored"} != {"start", "end"} or query.get("unmonitored", ["true"]) != ["true"]:
                return self.reply(400)
            window = f"{query['start'][0]}..{query['end'][0]}"
            source = "sonarr" if path == SONARR else "radarr"
            with server.lock:
                if window not in server.receipt["windows"][source]:
                    server.receipt["windows"][source].append(window)
                phase = server.phase
            variants = {
                "local": (stock["tmdb"]["movie"], "Local Calendar Premiere", stock["movie"]),
                "wrong-kind": (841021, "Wrong Kind Calendar Premiere", stock["series"]),
                "denied": (841022, "Denied Calendar Premiere", stock["missing"]),
                "conflict": (841023, "Conflicting Calendar Premiere", stock["movie"]),
                "seerr": (841024, "Unlinked Calendar Premiere", None),
                "other-viewer": (841025, "Foreign Account Calendar Premiere", None),
            }
            item_id, title, local = variants[phase]
            release = {"id": item_id, "tmdbId": item_id, "title": title, "overview": "Authored Radarr release synopsis",
                       "digitalRelease": (date.today() + timedelta(days=1)).isoformat(), "hasFile": False}
            if local:
                release.update(moonfinItemId=local, moonfinLibraryIds=[stock["movies"]])
            payload = [release] if path == RADARR else []
        elif path == ROOT + "/settings/discover":
            payload = []
        else:
            endpoint = path.removeprefix(ROOT)
            with server.lock:
                phase = server.phase
                server.receipt["seerrReads"].append(f"{phase}:{endpoint}")
            if endpoint == "/Moonfin/Seerr/Status":
                payload = {"enabled": True, "authenticated": True, "seerrUserId": 31}
            elif endpoint == "/auth/me":
                payload = {"id": 71 if phase == "other-viewer" else 31, "permissions": 32}
            elif endpoint == "/movie/841024" and phase == "seerr":
                payload = {"id": 841024, "title": "Authorized Remote Calendar Film", "mediaType": "movie",
                           "overview": "Authored exact unlinked Seerr synopsis", "onUserWatchlist": False}
            else:
                return self.reply(404)
        return self.reply(200, json.dumps(payload).encode())

    def request_rejection(self, path, query, body):
        if path.endswith("/PlaybackInfo") or path.startswith("/Sessions/Playing"):
            with self.server.lock:
                self.server.receipt["transport"] += 1
            return 403
        if self.command not in {"GET", "HEAD"} and path not in {
            "/Users/AuthenticateByName", "/Sessions/Capabilities", "/Sessions/Capabilities/Full",
        }:
            with self.server.lock:
                self.server.receipt["writes"] += 1
            return 403
        return None

    def catalog_rejection(self, path, query):
        return None

    def observe_response(self, path, query, body, status):
        server = self.server
        candidate = path.rsplit("/", 1)[-1]
        if candidate not in (server.stock["movie"], server.stock["series"], server.stock["missing"]):
            return
        if self.command != "GET" or not path.startswith("/Users/"):
            return
        with server.lock:
            if (path != f"/Users/{server.viewer_id}/Items/{candidate}"
                    or not self.is_viewer(f"/Users/{server.viewer_id}/Items")):
                server.receipt["unscopedReads"] += 1
            else:
                server.receipt["localReads"].append({"phase": server.phase, "id": candidate, "status": status})


def run_ui(args, origin, stock, password):
    with ThreadingHTTPServer(("127.0.0.1", 0), CountdownMovieRelay) as relay:
        relay.upstream = urlsplit(origin)
        relay.viewer_id = stock["viewer"]
        relay.stock = stock
        relay.tokens = set()
        relay.lock = Lock()
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.phase = "local"
        relay.receipt = dict(localReads=[], seerrReads=[], windows=dict(sonarr=[], radarr=[]),
                             writes=0, transport=0, unscopedReads=0)
        worker = Thread(target=relay.serve_forever, daemon=True)
        worker.start()
        data = dict(URL=f"http://127.0.0.1:{relay.server_port}", USER=STOCK["VIEWER"], PASSWORD=password,
                    KEY=relay.fixture_key, STOCK=json.dumps(stock))
        env = dict(os.environ, **{f"TEST_RUNNER_MOONFIN_COUNTDOWN_MOVIE_{key}": value for key, value in data.items()})
        try:
            subprocess.run(["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                            "-scheme", "MoonfinNative", "-destination", f"id={args.device}",
                            "-derivedDataPath", str(args.derived_data), "-jobs", "3", "-testLanguage", "en",
                            "-testRegion", "US", "-parallel-testing-enabled", "NO",
                            "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", "-only-testing:" + TEST,
                            "-resultBundlePath", str(args.result_bundle)], check=True, env=env)
            result = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                         "--path", str(args.result_bundle)]))
            assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (1, 0, 0)
            assert not any(relay.receipt[key] for key in ("writes", "transport", "unscopedReads"))
        finally:
            relay.shutdown()
            worker.join()
            print("Retired the owned Radarr and Seerr fixture relay.", flush=True)
            args.receipt.write_text(json.dumps({"stock": stock, **relay.receipt}, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--receipt", required=True, type=Path)
    parser.add_argument("--derived-data", required=True, type=Path)
    parser.add_argument("--result-bundle", required=True, type=Path)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Supply a fresh result bundle.")
    with TemporaryDirectory(prefix="moonfin-stock-iphone-calendar-countdown-movie-") as directory:
        root = Path(directory)
        STOCK["media"](root)
        (root / "config").mkdir()
        label = "org.moonfin.fixture=iphone-countdown-movie-" + secrets.token_hex(6)
        container = subprocess.check_output([
            "docker", "run", "--rm", "--detach", "--publish", "127.0.0.1::8096", "--label", label,
            "--mount", f'type=bind,source={root / "config"},target=/config',
            "--mount", f'type=bind,source={root / "media"},target=/media,readonly', STOCK["IMAGE"],
        ], text=True).strip()
        print(f"Owned Jellyfin fixture container {container}", flush=True)
        try:
            origin = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = STOCK["seed"](origin)
            stock["missing"] = secrets.token_hex(16)
            run_ui(args, origin, stock, password)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)
            print(f"Retired owned Jellyfin fixture container {container}", flush=True)


if __name__ == "__main__":
    main()
