#!/usr/bin/env python3
"""Exercise Apple TV's known Jellyfin server suggestions against two disposable stock servers."""
import argparse
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock, Thread
from time import sleep
from urllib.parse import urlsplit


NATIVE = Path(__file__).resolve().parents[1]
DVR = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))["DVR"]
SEED = "MoonfinNativeTVTests/LiveTVChannelPickerTests/testSeedAppleTVStockKnownJellyfinServerAccounts"
TEST = "MoonfinNativeTVUITests/MoonfinUITests/testAppleTVKeepsTheKnownJellyfinServerAfterRemovingItsLastAccount"
REMOVE_TEST = "MoonfinNativeTVUITests/MoonfinUITests/testAppleTVRemovesOnlyTheConfirmedUnusedJellyfinServer"


class Relay(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, body, content_type="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def exchange(self):
        server = self.server
        url = urlsplit(self.path)
        if url.path == "/fixture/state":
            if self.command != "GET" or self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
                return self.reply(404, b"{}")
            with server.lock:
                body = json.dumps(server.receipt).encode()
            return self.reply(200, body)

        scope, _, route = url.path.lstrip("/").partition("/")
        route = "/" + route
        if scope not in server.upstreams:
            with server.lock:
                server.receipt["requests"].append(dict(scope="unknown", event="unrouted", status=404))
            return self.reply(404, b"{}")

        upstream = server.upstreams[scope]
        content = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        request = route + ("?" + url.query if url.query else "")
        headers = {name: value for name, value in self.headers.items()
                   if name.lower() not in {"host", "connection", "accept-encoding", "x-moonfin-fixture-key"}}
        connection = HTTPConnection(upstream.hostname, upstream.port, timeout=15)
        try:
            connection.request(self.command, request, body=content or None, headers=headers)
            result = connection.getresponse()
            body = result.read()
            mime = result.getheader("Content-Type", "application/json")
        finally:
            connection.close()

        with server.lock:
            event = dict(scope=scope, event="read", status=result.status)
            if self.command == "POST" and route == "/Users/AuthenticateByName":
                viewer = json.loads(content).get("Username") == server.viewers[scope]["name"]
                event = dict(scope=scope, event="authenticate", status=result.status, exactViewer=viewer)
                if result.status == 200:
                    login = json.loads(body)
                    assert not login["User"]["Policy"]["IsAdministrator"]
                    assert login["User"]["Id"] == server.viewers[scope]["id"]
                    server.tokens[scope].add(login["AccessToken"])
            elif route.endswith("/Views") and result.status == 200:
                token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
                values = json.loads(body).get("Items", [])
                authorized = bool(token and token[1] in server.tokens[scope])
                expected_route = f"/Users/{server.viewers[scope]['id']}/Views"
                library = any(item["Name"] == server.viewers[scope]["library"] for item in values)
                event = dict(scope=scope, event="library", status=result.status,
                             exactViewer=authorized and route == expected_route, exactLibrary=library)
            server.receipt["requests"].append(event)
        self.reply(result.status, body, mime)

    do_GET = exchange
    do_POST = exchange
    do_HEAD = exchange


def initialize_stock(address, scope):
    administrator = DVR["Jellyfin"](address)
    DVR["initialize_server"](administrator, secrets.token_urlsafe(22))
    library = f"{scope.title()} Recent Fixture Movies"
    administrator.add_library(library, "movies", "/media")
    name = f"{scope.title()} Stock Fixture Viewer"
    password = secrets.token_hex(12)
    administrator.request("/Users/New", "POST", {"Name": name, "Password": password})
    connection = DVR["Jellyfin"](address)
    login = connection.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
    user = login["User"]
    assert not user["Policy"]["IsAdministrator"]
    connection.authorization += ', Token="' + login["AccessToken"] + '"'
    for _ in range(45):
        entries = connection.request(f"/Users/{user['Id']}/Views")["Items"]
        if any(entry["Name"] == library for entry in entries):
            break
        sleep(1)
    else:
        raise RuntimeError("The ordinary stock viewer could not access its exact fixture library.")
    version = administrator.request("/System/Info/Public")["Version"]
    print(f"Stock Jellyfin {version} verified an ordinary {scope} viewer and its own library.", flush=True)
    return {"name": name, "password": password, "id": user["Id"], "library": library}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--remove-recent", action="store_true", help="Exercise the explicit unused server removal flow.")
    args = parser.parse_args()
    method = REMOVE_TEST if args.remove_recent else TEST
    if args.result_bundle.exists():
        parser.error("Choose a new result bundle.")

    with TemporaryDirectory(prefix="moonfin-tv-known-stock-") as temporary:
        root = Path(temporary)
        containers = {}
        try:
            for scope in ("east", "west"):
                directory = root / scope
                for name in ("media", "cache", "config"):
                    (directory / name).mkdir(parents=True, exist_ok=True)
                containers[scope] = subprocess.check_output([
                    "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
                    "--mount", f"type=bind,source={directory / 'media'},target=/media,readonly",
                    "--mount", f"type=bind,source={directory / 'config'},target=/config",
                    "--mount", f"type=bind,source={directory / 'cache'},target=/cache",
                    "ghcr.io/jellyfin/jellyfin:12.4",
                ], text=True).strip()
            upstreams = {scope: "http://" + subprocess.check_output(
                ["docker", "port", container, "8096/tcp"], text=True).strip() for scope, container in containers.items()}
            assert len(set(upstreams.values())) == 2
            viewers = {scope: initialize_stock(address, scope) for scope, address in upstreams.items()}
            with ThreadingHTTPServer(("127.0.0.1", 0), Relay) as relay:
                relay.upstreams = {scope: urlsplit(address) for scope, address in upstreams.items()}
                relay.viewers = viewers
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.lock = Lock()
                relay.receipt = {"requests": []}
                relay.tokens = {scope: set() for scope in upstreams}
                server = Thread(target=relay.serve_forever, daemon=True)
                server.start()
                base = f"http://127.0.0.1:{relay.server_port}"
                environment = dict(os.environ, TEST_RUNNER_MOONFIN_TV_KNOWN_SERVER_FIXTURE=base,
                                   TEST_RUNNER_MOONFIN_TV_KNOWN_SERVER_KEY=relay.fixture_key)
                for scope, viewer in viewers.items():
                    for field in ("name", "password"):
                        environment[f"TEST_RUNNER_MOONFIN_TV_KNOWN_{scope.upper()}_{field.upper()}"] = viewer[field]
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", "MoonfinNativeTV", "-destination", f"id={args.device}",
                        "-derivedDataPath", str(args.derived_data), "-resultBundlePath", str(args.result_bundle),
                        "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", f"-only-testing:{SEED}", f"-only-testing:{method}",
                    ], env=environment, check=True)
                    summary = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle),
                    ]))
                    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
                finally:
                    relay.shutdown()
                    server.join()
                    args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
        finally:
            if containers:
                subprocess.run(["docker", "stop", *containers.values()], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
