#!/usr/bin/env python3
"""Verify iPhone Friends foreground notification scope on stock Jellyfin video."""
import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
from time import sleep
from urllib.parse import parse_qs, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
INTEGRATION = NATIVE / "Integration"
BROWSE = runpy.run_path(str(INTEGRATION / "run-live-jellyfin-library-browse-search.py"))
DVR = BROWSE["DVR"]
SOCIAL = runpy.run_path(str(INTEGRATION / "run-achievement-recap-fixture.py"))
ORIGIN = "/Plugins/AchievementBadges"
CONTROL = "/foreground-fixture/"
NAME = "Foreground Movie"
LIBRARY = "Foreground Movies"
HOSTED = "MoonfinNativeTests/AchievementBadgeTests/testForegroundFriendsCoalescesSummaryAndConsumesMutedOrOpenThreadArrivals"
UI = "MoonfinNativeUITests/AchievementFriendsUITests/testGlobalFriendsMessagesHonorsDeviceMuteOnTheExactStockMovieCover"
PHASES = {
    "baseline": "Already waiting before launch",
    "home": "New message while browsing",
    "muted": "Muted message during the Movie",
    "unmuted": "New message on the Movie player",
    "background": "Message arrived while the app was away",
}
TOKEN = re.compile(r'\bToken="([^"]+)"')


class ForegroundRelay(BROWSE["LibraryRelay"]):
    def info(self, status, value):
        return self.reply(status, json.dumps(value).encode())

    def catalog_rejection(self, path, query):
        return None

    def exchange(self):
        route = urlsplit(self.path)
        if route.path.startswith(CONTROL):
            return self.control(route)
        if route.path.startswith(ORIGIN + "/"):
            return self.companion(route)
        return super().exchange()

    do_GET = exchange
    do_POST = exchange
    do_HEAD = exchange
    do_DELETE = exchange

    def control(self, route):
        server = self.server
        if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
            return self.info(404, {})
        with server.lock:
            if route.path == CONTROL + "state" and self.command == "GET":
                return self.info(200, server.receipt)
            if route.path == CONTROL + "phase" and self.command == "POST":
                phase = parse_qs(route.query).get("phase", [""])[0]
                if phase in PHASES:
                    server.phase = phase
                    server.receipt["event"].append("phase:" + phase)
                    return self.info(200, {})
        return self.info(404, {})

    def companion(self, route):
        server = self.server
        prefix = f"{ORIGIN}/users/{server.viewer_id}"
        token = TOKEN.search(self.headers.get("Authorization", ""))
        with server.lock:
            if not token or token[1] not in server.tokens or route.query:
                server.receipt["socialWrites"].append("Unauthorized companion path " + route.path)
                return self.info(403, {})
            if self.command == "POST" and route.path == prefix + "/login-ping":
                return self.info(200, {})
            if self.command != "GET":
                server.receipt["socialWrites"].append(self.command + " " + route.path)
                return self.info(403, {})
            if route.path == ORIGIN + "/public-config":
                return self.info(200, {"FriendsEnabled": True, "ForcePrivacyMode": True})
            if route.path == prefix:
                return self.info(200, [])
            if route.path == prefix + "/summary":
                return self.info(200, {"Score": 0, "Unlocked": 0, "Total": 0})
            if route.path == prefix + "/friends":
                return self.info(200, SOCIAL["FRIENDS"])
            if route.path == prefix + "/preferences":
                return self.info(200, {**SOCIAL["PRIVACY_PREFS"], "MessageNotifications": True})
            if route.path == prefix + "/directory":
                return self.info(200, SOCIAL["DIRECTORY"])
            if route.path == prefix + "/blocked":
                return self.info(200, {"Blocked": [SOCIAL["BLOCKED_ID"]]})
            if route.path == prefix + "/messages/threads":
                server.receipt["inboxReads"] += 1
                server.receipt["event"].append("threads:" + server.phase)
                index = list(PHASES).index(server.phase) + 1
                friend = SOCIAL["GRACE_ID"]
                return self.info(200, {"Threads": [{
                    "conversationId": SOCIAL["DIRECT_THREAD"], "type": "dm", "otherUserId": friend,
                    "participants": [{"userId": friend}], "lastAt": f"2026-12-0{index}T00:00:00Z",
                    "lastMessage": PHASES[server.phase], "lastFromMe": False, "unreadCount": index,
                }]})
            if "/messages" in route.path or "/conversations/" in route.path:
                server.receipt["socialWrites"].append("Unexpected passive chat read " + route.path)
            return self.info(404, {})

    def observe_response(self, path, query, body, status):
        server = self.server
        if self.command != "POST":
            return
        with server.lock:
            if path in {"/Sessions/Playing", "/Sessions/Playing/Stopped"} and 200 <= status < 300:
                report = json.loads(body or b"{}")
                item = report.get("ItemId")
                server.receipt["starts" if path == "/Sessions/Playing" else "stops"].append(item)
            elif (not path.startswith("/Sessions/Playing") and not path.endswith("/PlaybackInfo")
                  and path not in {"/Users/AuthenticateByName", "/Sessions/Capabilities", "/Sessions/Capabilities/Full"}):
                server.receipt["serverWrites"].append(path)


def configure(origin, media):
    administrator = DVR["Jellyfin"](origin)
    DVR["initialize_server"](administrator, secrets.token_urlsafe(20))
    username = "foreground-friends-viewer"
    password = secrets.token_hex(8)
    administrator.request("/Users/New", "POST", {"Name": username, "Password": password})
    viewer = DVR["Jellyfin"](origin)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": username, "Pw": password})
    user = login["User"]
    assert not user["Policy"]["IsAdministrator"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    item = media / (NAME + " (2025)")
    item.mkdir()
    stem = item / item.name
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
        "testsrc2=duration=100:size=320x180:rate=24", "-c:v", "libx264", "-preset", "ultrafast",
        "-pix_fmt", "yuv420p", str(stem.with_suffix(".mp4")),
    ], check=True)
    stem.with_suffix(".nfo").write_text(f"<movie><title>{NAME}</title></movie>")
    administrator.add_library(LIBRARY, "movies", "/media")
    administrator.request("/Library/Refresh", "POST")
    for _ in range(45):
        items = viewer.request(f"/Users/{user['Id']}/Items?IncludeItemTypes=Movie&Recursive=true")["Items"]
        libraries = viewer.request(f"/Users/{user['Id']}/Views")["Items"]
        matched = next((row for row in items if row["Name"] == NAME), None)
        library = next((row for row in libraries if row["Name"] == LIBRARY), None)
        if matched and library:
            return user["Id"], username, password, library["Id"], matched["Id"]
        sleep(1)
    raise RuntimeError("The authorized ordinary viewer did not receive its generated Movie.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--ui-only", action="store_true")
    args = parser.parse_args()
    selectors = [UI] if args.ui_only else [HOSTED, UI]
    with TemporaryDirectory(prefix="moonfin-stock-foreground-friends-") as temporary:
        root = Path(temporary)
        for folder in ("media", "config", "cache"):
            (root / folder).mkdir()
        container = subprocess.check_output([
            "docker", "run", "--rm", "--detach", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=foreground-friends",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        print("Owned Jellyfin fixture " + container, flush=True)
        try:
            origin = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            viewer, user, password, library, movie = configure(origin, root / "media")
            with ThreadingHTTPServer(("127.0.0.1", 0), ForegroundRelay) as relay:
                relay.upstream = urlsplit(origin)
                relay.viewer_id, relay.tokens = viewer, set()
                relay.fixture_key, relay.phase = secrets.token_urlsafe(24), "baseline"
                relay.lock, relay.released = Lock(), Event()
                relay.receipt = dict(event=[], starts=[], stops=[], serverWrites=[], socialWrites=[], inboxReads=0)
                worker = Thread(target=relay.serve_forever, daemon=True)
                worker.start()
                environment = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_GLOBAL_FRIENDS_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_GLOBAL_FRIENDS_USER": user,
                    "TEST_RUNNER_MOONFIN_GLOBAL_FRIENDS_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_GLOBAL_FRIENDS_LIBRARY": library,
                    "TEST_RUNNER_MOONFIN_GLOBAL_FRIENDS_MOVIE": movie,
                    "TEST_RUNNER_MOONFIN_GLOBAL_FRIENDS_CONTROL": relay.fixture_key,
                })
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNative",
                        "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data.resolve()), "-jobs", "3",
                        "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                        *["-only-testing:" + selected for selected in selectors], "-resultBundlePath", str(args.result_bundle.resolve()),
                    ], env=environment, check=True)
                    summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results",
                                                                  "summary", "--path", str(args.result_bundle)]))
                    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(selectors), 0, 0)
                    assert relay.receipt["starts"] == relay.receipt["stops"] == [movie, movie]
                    assert not relay.receipt["socialWrites"] and not relay.receipt["serverWrites"]
                finally:
                    relay.shutdown()
                    worker.join()
                    args.receipt.write_text(json.dumps({"movie": movie, **relay.receipt}, indent=2) + "\n")
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)
            print("Retired owned Jellyfin fixture " + container, flush=True)


if __name__ == "__main__":
    main()
