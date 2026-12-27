#!/usr/bin/env python3
"""Verify which ordinary Jellyfin profile owns an Apple TV merged Home context action."""

import argparse
from contextlib import ExitStack, contextmanager
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import shutil
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock, Thread
from urllib.parse import urlsplit


NATIVE = Path(__file__).resolve().parents[1]
ACTIVITY = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-home-activity.py"))
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinMergedHomeViewers"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinMergedHomeUsesTheOwnerOfTheSelectedEpisode"


class MergedRelay(ACTIVITY["ActivityRelay"]):
    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        parts = path.strip("/").split("/")
        if self.command == "GET" and path in ("/UserItems/Resume", "/Shows/NextUp"):
            event, item = "shelves", parts[-1]
        elif self.command in {"POST", "DELETE"} and (
            parts[0] in {"UserPlayedItems", "UserFavoriteItems"} or parts[-1] == "UserData"
        ):
            event, item = "writes", parts[-2] if parts[-1] == "UserData" else parts[-1]
        else:
            return
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            self.server.receipt[event].append(dict(
                event=event, item=item, status=status, authorized=bool(token and token[1] in self.server.tokens),
            ))

    do_DELETE = ACTIVITY["ActivityRelay"].exchange


@contextmanager
def fixture(root, plugin, role, case, key):
    for part in ("media", "config", "cache"):
        (root / part).mkdir(parents=True)
    shutil.copytree(plugin, root / "config/plugins/Edl")
    owner = role == "owner"
    cut = (9 if case == "next-up" else 7) if owner else 3
    name = "Owner" if owner else "Origin"
    title = f"{name} Lantern"
    username = f"{name} Viewer"
    server_name = f"{name} Jellyfin"
    synopsis = f"Synopsis from the exact {name} Jellyfin episode."
    ACTIVITY["make_media"](root, cut, selected_title=title, synopsis=synopsis)
    container = subprocess.check_output([
        "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
        "--label", "org.moonfin.fixture=stock-tv-merged-home",
        "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
        "--mount", f"type=bind,source={root / 'config'},target=/config",
        "--mount", f"type=bind,source={root / 'cache'},target=/cache",
        "ghcr.io/jellyfin/jellyfin:12.4",
    ], text=True).strip()
    try:
        upstream = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
        stock, password = ACTIVITY["prepare"](upstream, case, cut, username=username, server_name=server_name,
                                             synopsis=synopsis, bookmark_ticks=240_000_000 if owner else 410_000_000)
        if stock["episode"]["title"] != title:
            raise RuntimeError("The exact authored episode title did not survive stock indexing.")
        stock.update(server=server_name, username=username)
        with ThreadingHTTPServer(("127.0.0.1", 0), MergedRelay) as relay:
            relay.upstream = urlsplit(upstream)
            relay.fixture_key = key
            relay.viewer_id = stock["viewer"]
            relay.tokens = set()
            relay.lock = Lock()
            relay.receipt = {"transport": [], "edl": [], "details": [], "shelves": [], "writes": []}
            thread = Thread(target=relay.serve_forever, daemon=True)
            thread.start()
            try:
                yield relay, stock, password
            finally:
                relay.shutdown()
                thread.join()
    finally:
        subprocess.check_output(["docker", "stop", container])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated Apple TV simulator ID.")
    parser.add_argument("--case", choices=("resume", "next-up", "play-on-select"), required=True)
    parser.add_argument("--plugin-build", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-stock-tv-merged-home-") as temporary, ExitStack() as stack:
        key = secrets.token_urlsafe(24)
        roles = {
            role: stack.enter_context(fixture(Path(temporary) / role, args.plugin_build, role, args.case, key))
            for role in ("owner", "origin")
        }
        profiles = {role: values[1] for role, values in roles.items()}
        owner, origin = profiles["owner"], profiles["origin"]
        if owner["episode"]["id"] != origin["episode"]["id"] or owner["viewer"] == origin["viewer"]:
            raise RuntimeError("The fixture requires two real ordinary viewers owning an identical stock episode ID.")
        environment = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_TV_MERGED_HOME_CASE": args.case,
            "TEST_RUNNER_MOONFIN_TV_MERGED_HOME_KEY": key,
            "TEST_RUNNER_MOONFIN_TV_MERGED_HOME_EPISODES": json.dumps(profiles),
        })
        for role, (relay, stock, password) in roles.items():
            prefix = f"TEST_RUNNER_MOONFIN_TV_MERGED_HOME_{role.upper()}_"
            environment.update({
                prefix + "URL": f"http://127.0.0.1:{relay.server_port}",
                prefix + "VIEWER": stock["viewer"],
                prefix + "USERNAME": stock["username"],
                prefix + "SERVER": stock["server"],
                prefix + "PASSWORD": password,
            })
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath",
                str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + HOST, "-only-testing:" + UI,
            ], env=environment).returncode
            if status == 0:
                summary = json.loads(subprocess.check_output([
                    "xcrun", "xcresulttool", "get", "test-results", "summary",
                    "--path", str(args.result_bundle.resolve()),
                ]))
                assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
        finally:
            result = {"stock": profiles}
            for role, (relay, _, _) in roles.items():
                with relay.lock:
                    result[role] = relay.receipt.copy()
            args.receipt.write_text(json.dumps(result, indent=2) + "\n")
    return status


if __name__ == "__main__":
    raise SystemExit(main())
