#!/usr/bin/env python3
"""Prove in-player Leave Group against stock Jellyfin and a distinct owner."""

import argparse
from contextlib import ExitStack
from datetime import datetime, timezone
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import re
import secrets
import selectors
import socket
import subprocess
import tempfile
import time
from threading import Lock, Thread
from urllib.parse import parse_qs, urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
DVR = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-dvr.py"))
DVR_RELAY = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))["LibraryRelay"]
LIVE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin.py"))
TITLE = "SyncPlay Harbor"
GROUP = "Harbor Group"
OWNER = "sync-owner"
GUEST = "sync-guest"
TICKS = 10_000_000
POSITION = 8 * TICKS


def docker(*args):
    return subprocess.check_output(["docker", *args], text=True).strip()


def viewer(admin, address, name, access):
    password = secrets.token_urlsafe(18)
    account = admin.request("/Users/New", "POST", {"Name": name, "Password": password})
    policy = admin.request("/Users/" + account["Id"])["Policy"]
    policy.update(IsAdministrator=False, SyncPlayAccess=access)
    admin.request("/Users/" + account["Id"] + "/Policy", "POST", policy)
    client = LIVE["Jellyfin"](address)
    device = "moonfin-syncplay-" + name
    client.authorization = f'MediaBrowser Client="Moonfin", Device="Stock test", DeviceId="{device}", Version="1"'
    signed_in = client.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
    client.authorization += ', Token="' + signed_in["AccessToken"] + '"'
    assert signed_in["User"]["Policy"]["SyncPlayAccess"] == access and not signed_in["User"]["Policy"]["IsAdministrator"]
    return client, signed_in["User"]["Id"], password


def group(owner, group_id=None):
    return next((entry for entry in owner.request("/SyncPlay/List")
                 if entry["GroupName"] == GROUP and (group_id is None or entry["GroupId"] == group_id)), None)


def stock(cleanup):
    root = Path(cleanup.enter_context(tempfile.TemporaryDirectory(prefix="moonfin-stock-syncplay-")))
    media = root / "media" / "movies" / (TITLE + " (2025)")
    media.mkdir(parents=True)
    (root / "config").mkdir()
    (root / "cache").mkdir()
    stem = media / media.name
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", "testsrc2=duration=65:size=640x360:rate=24",
        "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "fast", "-c:a", "aac",
        "-shortest", "-movflags", "+faststart", str(stem) + ".mp4"], check=True)
    Path(str(stem) + ".nfo").write_text(f"<movie><title>{TITLE}</title><year>2025</year></movie>\n")
    container = docker("run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
        "--mount", f"type=bind,source={root / 'config'},target=/config",
        "--mount", f"type=bind,source={root / 'cache'},target=/cache",
        "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
        "ghcr.io/jellyfin/jellyfin:12.4")
    cleanup.callback(docker, "stop", container)
    address = "http://" + docker("port", container, "8096/tcp")
    admin = LIVE["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    admin.add_library("SyncPlay fixtures", "movies", "/media/movies")
    owner, owner_id, _ = viewer(admin, address, OWNER, "CreateAndJoinGroups")
    guest, guest_id, password = viewer(admin, address, GUEST, "JoinGroups")
    time.sleep(2)
    admin.request("/Library/Refresh", "POST")
    query = urlencode(dict(Recursive="true", IncludeItemTypes="Movie", SearchTerm=TITLE))
    for _ in range(40):
        rows = owner.request(f"/Users/{owner_id}/Items?{query}")["Items"]
        if len(rows) == 1 and rows[0]["Name"] == TITLE:
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock did not index the exact synthetic SyncPlay movie.")
    item = rows[0]["Id"]
    assert guest.request(f"/Users/{guest_id}/Items/{item}")["Id"] == item
    owner.request("/SyncPlay/New", "POST", {"GroupName": GROUP})
    membership = group(owner)
    assert membership is not None and membership["Participants"] == [OWNER]
    return admin, address, owner, guest, guest_id, password, membership["GroupId"], item


class SyncPlayRelay(DVR_RELAY):
    def exchange(self):
        route = urlsplit(self.path)
        fixture = self.server
        if route.path in {"/fixture/state", "/fixture/start", "/fixture/pause", "/fixture/deny", "/fixture/allow", "/fixture/owner-seek"}:
            action = route.path.rsplit("/", 1)[1]
            if (self.headers.get("X-Moonfin-Fixture-Key") != fixture.fixture_key
                    or self.command != ("GET" if action == "state" else "POST")):
                return self.reply(404)
            if action == "start":
                fixture.start_group()
            elif action == "pause":
                fixture.pause_group()
            elif action == "owner-seek":
                fixture.seek_after_leave()
            elif action == "deny":
                fixture.refuse_leave = True
            elif action == "allow":
                fixture.refuse_leave = False
            current = group(fixture.owner, fixture.group_id)
            with fixture.lock:
                result = json.dumps(dict(**fixture.receipt, stock=current)).encode()
            return self.reply(200, result)
        if route.path == "/socket" and self.headers.get("Upgrade", "").lower() == "websocket":
            token, = parse_qs(route.query).get("ApiKey", [""])
            if token not in fixture.tokens:
                return self.reply(403)
            return self.bridge_socket()
        return super().exchange()

    def bridge_socket(self):
        self.close_connection = True
        endpoint = self.server.upstream
        with socket.create_connection((endpoint.hostname, endpoint.port), timeout=10) as upstream:
            headers = [(name, value) for name, value in self.headers.items() if name.lower() != "host"]
            request = f"{self.requestline}\r\nHost: {endpoint.netloc}\r\n"
            request += "".join(f"{name}: {value}\r\n" for name, value in headers) + "\r\n"
            upstream.sendall(request.encode("iso-8859-1"))
            upstream.settimeout(None)
            connections = {self.connection: upstream, upstream: self.connection}
            with selectors.DefaultSelector() as selector:
                for source in connections:
                    selector.register(source, selectors.EVENT_READ)
                try:
                    while events := selector.select(timeout=90):
                        for event, _ in events:
                            data = event.fileobj.recv(65536)
                            if not data:
                                return
                            connections[event.fileobj].sendall(data)
                except (BrokenPipeError, ConnectionResetError):
                    return

    def catalog_rejection(self, path, query):
        return None

    def authorized(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return bool(token and token[1] in self.server.tokens)

    def request_rejection(self, path, query, payload):
        if self.command == "POST" and path == "/SyncPlay/Leave":
            if not self.authorized() or self.server.refuse_leave:
                self.record(path, {}, 403)
                return 403
        return None

    def observe_response(self, path, query, body, status):
        if path == "/Users/AuthenticateByName" and status == 200:
            return
        if (self.command == "POST" and (path.startswith(("/SyncPlay/", "/Sessions/Playing"))
                or path.endswith("/PlaybackInfo"))):
            self.record(path, json.loads(body or b"{}"), status)

    def record(self, path, payload, status):
        with self.server.lock:
            self.server.receipt["events"].append(dict(path=path, status=status, authorized=self.authorized(),
                item=payload.get("ItemId"), session=payload.get("PlaySessionId"), ticks=payload.get("PositionTicks"),
                paused=payload.get("IsPaused"), occurrence=payload.get("PlaylistItemId")))

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        if urlsplit(self.path).path == "/Users/AuthenticateByName" and status == 200:
            signed_in = json.loads(body)
            if signed_in["User"]["Id"] == self.server.viewer_id and not signed_in["User"]["Policy"]["IsAdministrator"]:
                with self.server.lock:
                    self.server.tokens.add(signed_in["AccessToken"])
        return super().reply(status, body, content_type, headers)

    do_GET = do_POST = do_HEAD = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()

    with ExitStack() as cleanup:
        admin, address, owner, guest, guest_id, password, group_id, item = stock(cleanup)
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), SyncPlayRelay))
        relay.upstream = urlsplit(address)
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.viewer_id = guest_id
        relay.owner = owner
        relay.group_id = group_id
        relay.tokens = set()
        relay.lock = Lock()
        relay.refuse_leave = False
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], id=group_id, name=GROUP,
                             item=item, title=TITLE, owner=OWNER, guest=GUEST, events=[], ownerSeeks=[])

        def start_group():
            assert set(group(owner, group_id)["Participants"]) == {OWNER, GUEST}
            owner.request("/SyncPlay/SetNewQueue", "POST",
                          {"PlayingQueue": [item], "PlayingItemPosition": 0, "StartPositionTicks": POSITION})
        def pause_group():
            ready = next(event for event in reversed(relay.receipt["events"]) if event["path"] == "/SyncPlay/Ready"
                         and event["authorized"] and event["occurrence"] and 200 <= event["status"] < 300)
            when = datetime.now(timezone.utc).isoformat()
            owner.request("/SyncPlay/Ready", "POST", {"PlaylistItemId": ready["occurrence"],
                          "PositionTicks": POSITION, "IsPlaying": False, "When": when})
            for _ in range(30):
                if group(owner, group_id)["State"] == "Playing":
                    break
                time.sleep(0.1)
            owner.request("/SyncPlay/Pause", "POST")
            owner.request("/SyncPlay/Seek", "POST", {"PositionTicks": POSITION})
            relay.receipt["ownerSeeks"].append(POSITION)

        def seek_after_leave():
            assert group(owner, group_id)["Participants"] == [OWNER]
            owner.request("/SyncPlay/Seek", "POST", {"PositionTicks": 16 * TICKS})
            relay.receipt["ownerSeeks"].append(16 * TICKS)

        relay.start_group = start_group
        relay.pause_group = pause_group
        relay.seek_after_leave = seek_after_leave
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        url = f"http://127.0.0.1:{relay.server_port}"
        environment = dict(os.environ, TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_URL=url,
                           TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_PASSWORD=password,
                           TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_KEY=relay.fixture_key)
        if args.platform == "tvos":
            scheme = "MoonfinNativeTV"
            guest_token = re.search(r'\bToken="([^"]+)"', guest.authorization)[1]
            relay.tokens.add(guest_token)
            environment.update(TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_USER=guest_id,
                               TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_TOKEN=guest_token)
            selectors = (
                "MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVJellyfinSyncPlayGuest",
                "MoonfinNativeTVUITests/TVSyncPlayPlaybackUITests/testAppleTVLeavesSyncPlayAndKeepsTheExactLocalPlayer",
            )
        else:
            scheme = "MoonfinNative"
            selectors = ("MoonfinNativeUITests/PlaybackChromeUITests/testStockJellyfinLeavesSyncPlayInTheSameLocalPlayer",)
        try:
            status = subprocess.run(["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", scheme, "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *("-only-testing:" + selector for selector in selectors),
            ], env=environment).returncode
        finally:
            current = group(owner, group_id)
            args.receipt.write_text(json.dumps(dict(**relay.receipt, stock=current), indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                         "--path", str(args.result_bundle.resolve())]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(selectors), 0, 0)
        return status


if __name__ == "__main__":
    raise SystemExit(main())
