#!/usr/bin/env python3
"""Check Apple TV linked Collection shelves with two disposable stock Jellyfin servers."""

import argparse
from contextlib import ExitStack, contextmanager
from datetime import datetime, timezone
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
from urllib.parse import urlsplit


NATIVE = Path(__file__).resolve().parents[1]
PAGING = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-hidden-paging.py"))
MERGED = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-merged-home.py"))
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinLinkedCollectionViewers"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinLinkedCollectionsKeepTheirAuthorizedOwner"


class CollectionsRelay(MERGED["MergedRelay"]):
    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        parent = query.get("parentid")
        if self.command != "GET" or (parent not in self.server.collection_ids
                                     and query.get("includeitemtypes") != "BoxSet"):
            return
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            self.server.receipt["collections"].append({
                "parent": parent, "status": status, "limit": int(query.get("limit", "0")),
                "start": int(query.get("startindex", "0")), "sort": query.get("sortby"),
                "direction": query.get("sortorder"), "recursive": query.get("recursive"),
                "authorized": bool(token and token[1] in self.server.tokens
                                   and path == f"/Users/{self.server.viewer_id}/Items"),
            })


@contextmanager
def fixture(root, role, key):
    for part in ("media", "config", "cache"):
        (root / part).mkdir(parents=True)
    PAGING["make_media"](root, 3, 1, False)
    for nfo in (root / "media/movies").glob("*/*.nfo"):
        nfo.write_text(nfo.read_text().replace("stock paging synopsis.", f"{role} Jellyfin synopsis."))
    container = subprocess.check_output([
        "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
        "--label", "org.moonfin.fixture=stock-tv-linked-collections",
        "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
        "--mount", f"type=bind,source={root / 'config'},target=/config",
        "--mount", f"type=bind,source={root / 'cache'},target=/cache",
        "ghcr.io/jellyfin/jellyfin:12.4",
    ], text=True).strip()
    try:
        address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
        name = f"{role.title()} Collections"
        username = f"{role.title()} Collection Viewer"
        stock, password, _, verify_stock = PAGING["prepare"](
            address, False, 3, 1, "edit-discovered", False, username=username, server_name=name,
        )
        selected = stock["editCollection"]
        viewer = PAGING["DVR"]["Jellyfin"](address)
        viewer.authorization = viewer.authorization.replace(
            'DeviceId="moonfin-fixture"', 'DeviceId="moonfin-linked-collections-evidence"',
        )
        login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": username, "Pw": password})
        assert login["User"]["Id"] == stock["viewer"] and not login["User"]["Policy"]["IsAdministrator"]
        viewer.authorization += ', Token="' + login["AccessToken"] + '"'
        assert viewer.request("/System/Info/Public")["ServerName"] == name
        ticks = 360_000_000 if role == "origin" else 480_000_000
        item = selected["targetMovie"]
        viewer.request(f"/UserItems/{item}/UserData", "POST", {
            "PlaybackPositionTicks": ticks, "LastPlayedDate": datetime.now(timezone.utc).isoformat(),
        })
        data = viewer.request(f"/Users/{stock['viewer']}/Items/{item}")
        assert data["UserData"]["PlaybackPositionTicks"] == ticks
        assert role + " Jellyfin synopsis." in data["Overview"]
        shows, = (library["Id"] for library in viewer.request(f"/Users/{stock['viewer']}/Views")["Items"]
                  if library.get("CollectionType") == "tvshows")
        profile = {
            "server": name, "viewer": stock["viewer"], "username": username,
            "version": stock["version"], "collection": selected["added"], "manual": selected["retained"],
            "manualMovie": selected["retainedMovie"], "item": item, "title": data["Name"],
            "synopsis": data["Overview"], "ticks": ticks, "source": selected["targetSource"],
            "hidden": stock["hidden"], "anchor": stock["editOrder"]["episodeID"],
            "hiddenLibraries": [library for library in stock["editOrder"]["libraryIDs"] if library != shows],
        }

        # Check that the evidence login left the original fixture sessions authorized.
        verify_stock()

        def readback():
            result = verify_stock()
            data = viewer.request(f"/UserItems/{item}/UserData")
            result.update(bookmarkTicks=data["PlaybackPositionTicks"], played=data["Played"])
            return result

        with ThreadingHTTPServer(("127.0.0.1", 0), CollectionsRelay) as relay:
            relay.upstream = urlsplit(address)
            relay.fixture_key = key
            relay.viewer_id = profile["viewer"]
            relay.collection_ids = {profile["collection"], profile["manual"]}
            relay.tokens = set()
            relay.lock = Lock()
            relay.receipt = {kind: [] for kind in ("collections", "transport", "edl", "details", "shelves", "writes")}
            thread = Thread(target=relay.serve_forever, daemon=True)
            thread.start()
            try:
                yield relay, profile, password, readback
            finally:
                relay.shutdown()
                thread.join()
    finally:
        subprocess.check_output(["docker", "stop", container])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated Apple TV simulator ID.")
    parser.add_argument("--case", choices=("linked", "merge-off"), required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-stock-tv-linked-collections-") as temporary, ExitStack() as stack:
        key = secrets.token_urlsafe(24)
        roles = {role: stack.enter_context(fixture(Path(temporary) / role, role, key)) for role in ("origin", "owner")}
        profiles = {role: values[1] for role, values in roles.items()}
        origin, owner = profiles["origin"], profiles["owner"]
        assert origin["viewer"] != owner["viewer"] and origin["item"] == owner["item"]
        assert origin["collection"] == owner["collection"]
        environment = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_TV_LINKED_COLLECTIONS_CASE": args.case,
            "TEST_RUNNER_MOONFIN_TV_LINKED_COLLECTIONS_KEY": key,
            "TEST_RUNNER_MOONFIN_TV_LINKED_COLLECTIONS_STOCK": json.dumps(profiles),
        })
        for role, (relay, _, password, _) in roles.items():
            prefix = f"TEST_RUNNER_MOONFIN_TV_LINKED_COLLECTIONS_{role.upper()}_"
            environment.update({prefix + "URL": f"http://127.0.0.1:{relay.server_port}", prefix + "PASSWORD": password})
        readbacks = {}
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
                    "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve())
                ]))
                assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
                readbacks = {role: callback() for role, (_, _, _, callback) in roles.items()}
                assert not any(read["played"] for read in readbacks.values())
                assert readbacks["origin"]["bookmarkTicks"] == origin["ticks"]
                if args.case == "linked":
                    assert readbacks["owner"]["bookmarkTicks"] > owner["ticks"]
                else:
                    assert readbacks["owner"]["bookmarkTicks"] == owner["ticks"]
        finally:
            result = {"stock": profiles, "readbacks": readbacks}
            for role, (relay, _, _, _) in roles.items():
                with relay.lock:
                    result[role] = relay.receipt.copy()
            args.receipt.write_text(json.dumps(result, indent=2) + "\n")
    return status


if __name__ == "__main__":
    raise SystemExit(main())
