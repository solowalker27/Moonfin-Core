#!/usr/bin/env python3
"""Run signed Home shelf failure and recovery against a disposable stock Jellyfin."""

import argparse
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import shutil
from socket import SHUT_RDWR
import subprocess
import tempfile
from threading import Event, Lock, Thread
import time
from urllib.parse import parse_qs, urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
DVR = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-dvr.py"))
TEST = ("MoonfinNativeUITests/HomeVisibilityUITests/"
        "testStockJellyfinHomeRetainsFailedResumeShelfUntilAnAuthorizedRefresh")
HOSTED_TEST = ("MoonfinNativeTests/HomeResumeShelfLiveTests/"
               "testStockJellyfinDistinguishesATransientShelfFailureFromAnEmptyOrDeniedRead")
AUTOMATIC_TEST = ("MoonfinNativeUITests/HomeVisibilityUITests/"
                  "testStockJellyfinHomeAutomaticallyReloadsOnRealTransportRecovery")
USERNAME = "home-viewer"
TITLES = ("Home Original Bookmark", "Home Replacement Bookmark", "Home Unaffected Movie")


def arrange_movies(root, administrator, viewer, viewer_id):
    template = root / "template.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
        "testsrc2=duration=60:size=320x180:rate=24", "-c:v", "libx264", "-preset", "ultrafast",
        "-pix_fmt", "yuv420p", str(template),
    ], check=True)
    media = root / "media"
    for title in TITLES:
        directory = media / (title + " (2025)")
        directory.mkdir()
        stem = directory / directory.name
        shutil.copyfile(template, stem.with_suffix(".mp4"))
        stem.with_suffix(".nfo").write_text(f"<movie><title>{title}</title><year>2025</year></movie>\n")

    options = administrator.request("/System/Configuration")
    options["MinResumeDurationSeconds"] = 0
    administrator.request("/System/Configuration", "POST", options)
    administrator.add_library("Home Recovery Movies", "movies", "/media")
    administrator.request("/Library/Refresh", "POST")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "Fields": "MediaSources"})
    for _ in range(45):
        items = viewer.request(f"/Users/{viewer_id}/Items?{query}")["Items"]
        by_name = {item["Name"]: item for item in items}
        if all(title in by_name for title in TITLES):
            return [by_name[title] for title in TITLES]
        time.sleep(1)
    raise RuntimeError("Stock Jellyfin did not index the ordinary viewer’s exact fixture titles.")


class Fixture:
    def __init__(self, upstream, viewer, viewer_id, movies):
        self.upstream = upstream
        self.viewer = viewer
        self.viewer_id = viewer_id
        self.old, self.new, self.healthy = movies
        self.key = secrets.token_urlsafe(24)
        self.lock = Lock()
        self.app_tokens = set()
        self.mode = "live"
        self.transport_down = False
        self.ping_status = None
        self.resume_gate = Event()
        self.resume_gate.set()
        self.counts = dict(resumeFailures=0, resumeSuccesses=0, latestReads=0, wrongViewer=0,
                           pingSuccesses=0, pingDrops=0, pingUnavailable=0, pingDenied=0, fixtureDrops=0, heldResumeReads=0)
        viewer.seed_resume_bookmark(self.old, viewer_id)
        self.require_resume([self.old["Id"]])

    def require_resume(self, expected):
        scope = urlencode({"MediaTypes": "Video"})
        rows = self.viewer.request(f"/UserItems/Resume?{scope}")["Items"]
        if [row["Id"] for row in rows] != expected:
            raise RuntimeError("Stock Jellyfin did not return the exact expected bookmarks.")

    def control(self, action):
        with self.lock:
            if action == "fail":
                self.mode = "offline"
            elif action == "deny":
                self.mode = "denied"
            elif action == "restore":
                self.mode = "live"
            elif action == "transport-down":
                self.transport_down = True
            elif action == "probe-503":
                self.transport_down = False
                self.ping_status = 503
                self.replace_bookmark()
            elif action == "probe-403":
                self.ping_status = 403
            elif action == "probe-healthy":
                self.ping_status = None
            elif action == "recover":
                self.replace_bookmark()
                self.mode = "live"
            elif action == "hold-resume":
                self.resume_gate.clear()
            elif action == "release-resume":
                self.resume_gate.set()
            elif action == "empty":
                self.viewer.request("/UserPlayedItems/" + self.new["Id"], "POST")
                self.require_resume([])
            return self.counts.copy()

    def replace_bookmark(self):
        self.viewer.request("/UserPlayedItems/" + self.old["Id"], "POST")
        self.viewer.seed_resume_bookmark(self.new, self.viewer_id)
        self.require_resume([self.new["Id"]])


class Relay(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    @property
    def fixture(self):
        return self.server.fixture

    def reply(self, status, body=b"", content_type="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def drop_transport(self):
        self.close_connection = True
        self.connection.shutdown(SHUT_RDWR)

    def exchange(self):
        route = urlsplit(self.path)
        if route.path.startswith("/fixture/"):
            action = route.path.removeprefix("/fixture/")
            method = "GET" if action in {"state", "transport-check"} else "POST"
            actions = {"state", "fail", "recover", "deny", "restore", "empty",
                       "transport-down", "transport-check", "probe-503", "probe-403", "probe-healthy",
                       "hold-resume", "release-resume"}
            if (self.headers.get("X-Moonfin-Fixture-Key") != self.fixture.key or self.command != method
                    or action not in actions):
                return self.reply(404)
            if action == "transport-check":
                with self.fixture.lock:
                    if self.fixture.transport_down:
                        self.fixture.counts["fixtureDrops"] += 1
                        return self.drop_transport()
                return self.reply(200)
            receipt = self.fixture.control(action)
            return self.reply(200, json.dumps(receipt).encode())

        query = {key.lower(): value for key, value in parse_qs(route.query).items()}
        resume = route.path == "/UserItems/Resume" and query.get("mediatypes") == ["Video"]
        latest = route.path.endswith("/Items/Latest")
        ping = route.path == "/System/Ping"
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        wait_for_resume_release = False
        if resume or latest or ping:
            with self.fixture.lock:
                requested_user = query.get("userid", [self.fixture.viewer_id])
                correct_user = token is not None and token[1] in self.fixture.app_tokens \
                    and requested_user == [self.fixture.viewer_id]
                if latest:
                    parts = route.path.split("/")
                    correct_user = correct_user and parts[1:3] == ["Users", self.fixture.viewer_id]
                if not correct_user:
                    self.fixture.counts["wrongViewer"] += 1
                    return self.reply(403)
                if self.fixture.transport_down:
                    if ping:
                        self.fixture.counts["pingDrops"] += 1
                    return self.drop_transport()
                if ping and self.fixture.ping_status is not None:
                    counter = "pingUnavailable" if self.fixture.ping_status == 503 else "pingDenied"
                    self.fixture.counts[counter] += 1
                    return self.reply(self.fixture.ping_status)
                if resume and self.fixture.mode != "live":
                    self.fixture.counts["resumeFailures"] += 1
                    return self.reply(503 if self.fixture.mode == "offline" else 403)
                if resume and not self.fixture.resume_gate.is_set():
                    self.fixture.counts["heldResumeReads"] += 1
                    wait_for_resume_release = True
        if wait_for_resume_release and not self.fixture.resume_gate.wait(timeout=12):
            return self.reply(504)

        headers = {key: value for key, value in self.headers.items()
                   if key.lower() not in {"connection", "host", "accept-encoding", "x-moonfin-fixture-key"}}
        length = int(self.headers.get("Content-Length", "0"))
        connection = HTTPConnection(self.fixture.upstream.hostname, self.fixture.upstream.port, timeout=20)
        try:
            connection.request(self.command, self.path, self.rfile.read(length) if length else None, headers)
            response = connection.getresponse()
            body = response.read()
            if response.status == 200:
                with self.fixture.lock:
                    if route.path == "/Users/AuthenticateByName":
                        sign_in = json.loads(body)
                        if sign_in["User"]["Id"] == self.fixture.viewer_id and not sign_in["User"]["Policy"]["IsAdministrator"]:
                            self.fixture.app_tokens.add(sign_in["AccessToken"])
                    if ping:
                        self.fixture.counts["pingSuccesses"] += 1
                    if resume:
                        self.fixture.counts["resumeSuccesses"] += 1
                    if latest:
                        self.fixture.counts["latestReads"] += 1
            return self.reply(response.status, body, response.getheader("Content-Type", "application/octet-stream"))
        finally:
            connection.close()

    do_GET = exchange
    do_POST = exchange
    do_HEAD = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="The dedicated booted iPhone simulator identifier.")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path)
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument("--hosted", action="store_true", help="Run the signed model case without UI gestures.")
    selection.add_argument("--automatic", action="store_true", help="Run real transport loss and automatic Home recovery.")
    options = parser.parse_args()
    result = options.result_bundle.resolve()
    test_case = HOSTED_TEST if options.hosted else AUTOMATIC_TEST if options.automatic else TEST
    if result.exists():
        parser.error("--result-bundle must point to a new .xcresult path.")

    with tempfile.TemporaryDirectory(prefix="moonfin-live-home-recovery-") as temporary:
        root = Path(temporary)
        for folder in ("media", "config", "cache"):
            (root / folder).mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            port = subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            address = "http://" + port
            administrator = DVR["Jellyfin"](address)
            DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
            password = secrets.token_urlsafe(18)
            administrator.request("/Users/New", "POST", {"Name": USERNAME, "Password": password})
            viewer = DVR["Jellyfin"](address)
            sign_in = viewer.request("/Users/AuthenticateByName", "POST", {"Username": USERNAME, "Pw": password})
            if sign_in["User"]["Policy"]["IsAdministrator"]:
                raise RuntimeError("The test must use an ordinary Jellyfin viewer.")
            viewer.authorization += ', Token="' + sign_in["AccessToken"] + '"'
            viewer_id = sign_in["User"]["Id"]
            movies = arrange_movies(root, administrator, viewer, viewer_id)
            fixture = Fixture(urlsplit(address), viewer, viewer_id, movies)

            with ThreadingHTTPServer(("127.0.0.1", 0), Relay) as relay:
                relay.fixture = fixture
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                print("Stock Jellyfin " + administrator.request("/System/Info/Public")["Version"], flush=True)
                environment = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_HOME_RECOVERY_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_HOME_RECOVERY_USER": USERNAME,
                    "TEST_RUNNER_MOONFIN_HOME_RECOVERY_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_HOME_RECOVERY_KEY": fixture.key,
                    "TEST_RUNNER_MOONFIN_HOME_RECOVERY_OLD_ITEM": fixture.old["Id"],
                    "TEST_RUNNER_MOONFIN_HOME_RECOVERY_NEW_ITEM": fixture.new["Id"],
                    "TEST_RUNNER_MOONFIN_HOME_RECOVERY_HEALTHY_ITEM": fixture.healthy["Id"],
                })
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNative",
                        "-destination", "id=" + options.device, "-derivedDataPath", str(options.derived_data or root / "DerivedData"),
                        "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                        "-only-testing:" + test_case, "-resultBundlePath", str(result),
                    ], env=environment, check=True)
                    summary = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result),
                    ]))
                    if (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) != (1, 0, 0):
                        raise RuntimeError("The signed stock Home recovery test did not execute and pass.")
                finally:
                    relay.shutdown()
                    thread.join()
                    print(json.dumps(fixture.counts, sort_keys=True), flush=True)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
