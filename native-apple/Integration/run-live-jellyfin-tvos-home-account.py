#!/usr/bin/env python3
"""Verify Home account switching with two ordinary viewers on one stock Jellyfin."""

import argparse
from http.client import HTTPConnection
from http.server import ThreadingHTTPServer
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
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
KNOWN = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-known-server.py"))
DVR = KNOWN["DVR"]
SEED = "MoonfinNativeTVTests/LiveTVChannelPickerTests/testSeedAppleTVStockHomeAccountViewers"
TEST = "MoonfinNativeTVUITests/MoonfinUITests/testStockJellyfinAppleTVHomeAccountSwitchesExactSavedViewers"
VIEWERS = {
    "east": ("East Fixture Viewer", "East Fixture Movies", "Amber Meridian"),
    "west": ("West Fixture Viewer", "West Fixture Movies", "Cobalt Lantern"),
}


class Relay(KNOWN["Relay"]):
    def exchange(self):
        server = self.server
        route = urlsplit(self.path).path
        content = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        headers = {name: value for name, value in self.headers.items()
                   if name.lower() not in {"host", "connection", "accept-encoding"}}
        connection = HTTPConnection(server.upstream.hostname, server.upstream.port, timeout=20)
        try:
            connection.request(self.command, self.path, body=content or None, headers=headers)
            result = connection.getresponse()
            body = result.read()
            status = result.status
            mime = result.getheader("Content-Type", "application/json")
        finally:
            connection.close()

        with server.lock:
            if self.command == "POST" and route == "/Users/AuthenticateByName":
                name = json.loads(content)["Username"]
                scope = next((scope for scope, viewer in server.viewers.items() if viewer["name"] == name), None)
                exact = False
                if status == 200 and scope:
                    login = json.loads(body)
                    exact = login["User"]["Id"] == server.viewers[scope]["id"] and not login["User"]["Policy"]["IsAdministrator"]
                    if exact:
                        server.tokens[login["AccessToken"]] = scope
                server.receipt["authentication"].append(dict(scope=scope, status=status, exactViewer=exact))
            elif self.command == "GET" and route.endswith("/Views"):
                token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
                scope = server.tokens.get(token[1]) if token else None
                exact = False
                if status == 200 and scope:
                    viewer = server.viewers[scope]
                    visible = {item["Id"] for item in json.loads(body)["Items"]}
                    exact = route == f"/Users/{viewer['id']}/Views" and visible == {viewer["library"]}
                event = dict(scope=scope, status=status, exactViewerAndLibrary=exact)
                events = server.receipt["views"]
                if not events or event != events[-1]:
                    events.append(event)
            elif self.command not in {"GET", "HEAD"}:
                if route not in {"/Sessions/Capabilities", "/Sessions/Capabilities/Full"}:
                    server.receipt["unexpectedWrites"].append(dict(method=self.command, route=route, status=status))
        self.reply(status, body, mime)

    do_GET = do_POST = do_HEAD = do_PUT = do_DELETE = exchange


def write_media(root):
    for part in ("media", "config", "cache"):
        (root / part).mkdir()
    clip = root / "fixture.mp4"
    subprocess.run(["ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=gray:s=320x180:r=24:d=2",
                    "-c:v", "libx264", "-pix_fmt", "yuv420p", str(clip)], check=True)
    for scope, (_, _, title) in VIEWERS.items():
        folder = root / "media" / scope / f"{title} (2025)"
        folder.mkdir(parents=True)
        os.link(clip, folder / (folder.name + ".mp4"))
        (folder / (folder.name + ".nfo")).write_text(f"<movie><title>{title}</title><year>2025</year></movie>\n")


def prepare(address):
    admin = DVR["Jellyfin"](address)
    admin_id = DVR["initialize_server"](admin, secrets.token_urlsafe(22))
    version = admin.request("/System/Info/Public")["Version"]
    assert version.startswith("12.4")
    for scope, (_, library, _) in VIEWERS.items():
        admin.add_library(library, "movies", "/media/" + scope)
    views = {view["Name"]: view["Id"] for view in admin.request(f"/Users/{admin_id}/Views")["Items"]}
    admin.request("/Library/Refresh", "POST")
    viewers, clients = {}, {}
    for scope, (name, library, title) in VIEWERS.items():
        password = secrets.token_hex(12)
        ordinary = admin.request("/Users/New", "POST", {"Name": name, "Password": password})
        user_id = ordinary["Id"]
        policy = ordinary["Policy"] | dict(EnableAllFolders=False, EnabledFolders=[views[library]])
        admin.request(f"/Users/{user_id}/Policy", "POST", policy)
        client = DVR["Jellyfin"](address)
        client.authorization = client.authorization.replace('DeviceId="moonfin-fixture"', f'DeviceId="home-account-{scope}"')
        login = client.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
        assert login["User"]["Id"] == user_id and not login["User"]["Policy"]["IsAdministrator"]
        client.authorization += ', Token="' + login["AccessToken"] + '"'
        assert {item["Id"] for item in client.request(f"/Users/{user_id}/Views")["Items"]} == {views[library]}
        query = urlencode(dict(Recursive="true", IncludeItemTypes="Movie"))
        for _ in range(45):
            items = client.request(f"/Users/{user_id}/Items?{query}")["Items"]
            if [item["Name"] for item in items] == [title]:
                break
            sleep(1)
        else:
            raise RuntimeError("The stock ordinary viewer has no exact private movie.")
        viewers[scope] = dict(name=name, password=password, id=user_id, library=views[library], item=items[0]["Id"])
        clients[scope] = client
    assert viewers["east"]["item"] != viewers["west"]["item"]
    return version, viewers, clients


def user_data(viewers, clients):
    return {scope: clients[scope].request(f"/Users/{viewer['id']}/Items/{viewer['item']}")["UserData"]
            for scope, viewer in viewers.items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Choose a new result bundle.")

    with TemporaryDirectory(prefix="moonfin-tv-home-account-stock-") as temporary:
        root = Path(temporary)
        write_media(root)
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-tvos-home-account",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            print(f"Apple TV Home Account fixture container={container} stockPort={urlsplit(address).port}", flush=True)
            version, viewers, clients = prepare(address)
            before = user_data(viewers, clients)
            with ThreadingHTTPServer(("127.0.0.1", 0), Relay) as relay:
                print(f"Apple TV Home Account fixture relayPort={relay.server_port}", flush=True)
                relay.upstream, relay.viewers = urlsplit(address), viewers
                relay.lock, relay.tokens = Lock(), {}
                relay.receipt = dict(container=container, stockPort=relay.upstream.port, relayPort=relay.server_port,
                                     version=version, disjointStockViewers=True, authentication=[], views=[], unexpectedWrites=[])
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                prefix = "TEST_RUNNER_MOONFIN_TV_HOME_ACCOUNT_"
                state = {scope: {field: viewer[field] for field in ("name", "item")} for scope, viewer in viewers.items()}
                environment = dict(os.environ, **{prefix + "URL": f"http://127.0.0.1:{relay.server_port}",
                                                  prefix + "STOCK": json.dumps(state)})
                for scope, viewer in viewers.items():
                    for field in ("name", "password"):
                        environment[prefix + scope.upper() + "_" + field.upper()] = viewer[field]
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", "MoonfinNativeTV", "-destination", f"id={args.device}",
                        "-derivedDataPath", str(args.derived_data), "-resultBundlePath", str(args.result_bundle),
                        "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", f"-only-testing:{SEED}", f"-only-testing:{TEST}",
                    ], env=environment, check=True)
                    summary = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle),
                    ]))
                    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
                finally:
                    relay.shutdown()
                    thread.join()
                    relay.receipt["unchangedUserData"] = user_data(viewers, clients) == before
                    args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
                assert relay.receipt["authentication"] == [
                    dict(scope=scope, status=200, exactViewer=True) for scope in ("east", "west")
                ]
                assert relay.receipt["views"] == [
                    dict(scope=scope, status=200, exactViewerAndLibrary=True) for scope in ("east", "west", "east")
                ]
                assert not relay.receipt["unexpectedWrites"] and relay.receipt["unchangedUserData"]
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
