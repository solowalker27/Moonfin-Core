#!/usr/bin/env python3
"""Verify the Apple TV linked Favorite Movies row against two stock Jellyfin servers."""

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
from threading import Event, Lock, Thread
import time
from urllib.parse import parse_qs, urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
PAGING = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-hidden-paging.py"))
MERGED = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-merged-home.py"))
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinLinkedFavoriteMovieViewers"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinLinkedFavoriteMoviesPageAndOpenThroughTheirOwner"
LABEL = "stock-tv-linked-favorite-movies"
MOVIES = 21
TARGET_INDEX = 6


def movie_title(role, index):
    number = 2 * index + (role == "linked")
    return f"Favorite Film {number:02}"


class FavoritesRelay(MERGED["MergedRelay"]):
    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        query = {name.lower(): values[0] for name, values in parse_qs(route.query).items()}
        if self.command == "GET" and route.path.endswith("/Items") and (
            query.get("isfavorite", "").lower() == "true" or "IsFavorite" in query.get("filters", "").split(",")
        ):
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            response = json.loads(body) if status == 200 else {}
            with self.server.lock:
                self.server.receipt["favorites"].append({
                    "types": query.get("includeitemtypes"), "status": status,
                    "authorized": bool(token and token[1] in self.server.tokens
                                       and route.path == f"/Users/{self.server.viewer_id}/Items"),
                    "offset": int(query.get("startindex", "0")), "limit": int(query.get("limit", "0")),
                    "sort": query.get("sortby"), "direction": query.get("sortorder"),
                    "recursive": query.get("recursive"), "total": response.get("TotalRecordCount"),
                    "ids": [item["Id"] for item in response.get("Items", [])],
                })
        return super().reply(status, body, content_type, headers)


def seed(role, address):
    jellyfin = PAGING["DVR"]["Jellyfin"]
    admin = jellyfin(address)
    admin_id = PAGING["DVR"]["initialize_server"](admin, secrets.token_urlsafe(18))
    name = f"{role.title()} Favorites Server"
    username = f"{role.title()} Movie Viewer"
    config = admin.request("/System/Configuration")
    config.update(ServerName=name, MinResumeDurationSeconds=0)
    admin.request("/System/Configuration", "POST", config)
    admin.add_library("Fixture Movies", "movies", "/media/movies")
    library, = admin.request(f"/Users/{admin_id}/Views")["Items"]
    password = secrets.token_urlsafe(18)
    ordinary = admin.request("/Users/New", "POST", {"Name": username, "Password": password})
    policy = ordinary["Policy"]
    policy.update(EnableAllFolders=False, EnabledFolders=[library["Id"]])
    admin.request(f"/Users/{ordinary['Id']}/Policy", "POST", policy)
    viewer = jellyfin(address)
    viewer.authorization = viewer.authorization.replace(
        'DeviceId="moonfin-fixture"', 'DeviceId="moonfin-linked-favorites-evidence"',
    )
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": username, "Pw": password})
    viewer_id = login["User"]["Id"]
    assert viewer_id == ordinary["Id"] and not login["User"]["Policy"]["IsAdministrator"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    version = viewer.request("/System/Info/Public")
    assert version["Version"].startswith("12.4") and version["ServerName"] == name

    def list_items(**options):
        return viewer.request(f"/Users/{viewer_id}/Items?" + urlencode({"Recursive": "true", **options}))["Items"]

    admin.request("/Library/Refresh", "POST")
    titles = {movie_title(role, index) for index in range(MOVIES + 1)}
    for _ in range(45):
        indexed = {entry["Name"]: entry["Id"] for entry in list_items(IncludeItemTypes="Movie", Limit=80)}
        if titles == indexed.keys():
            break
        time.sleep(1)
    else:
        raise RuntimeError("The disposable ordinary catalog did not index the exact generated movies.")
    favorites = [indexed[movie_title(role, index)] for index in reversed(range(MOVIES))]
    for item in favorites:
        viewer.request(f"/UserFavoriteItems/{item}", "POST")
    target = indexed[movie_title(role, TARGET_INDEX)]
    ticks = 360_000_000 if role == "primary" else 480_000_000
    viewer.request(f"/UserItems/{target}/UserData", "POST", {
        "PlaybackPositionTicks": ticks, "LastPlayedDate": datetime.now(timezone.utc).isoformat(),
    })
    detail = viewer.request(f"/Users/{viewer_id}/Items/{target}?Fields=MediaSources")
    source, = detail["MediaSources"]
    assert detail["UserData"]["PlaybackPositionTicks"] == ticks
    assert detail["Overview"] == f"Exact {role} favorite movie at index {TARGET_INDEX}."
    favorites_data = list_items(IncludeItemTypes="Movie", Filters="IsFavorite", SortBy="SortName",
                                SortOrder="Descending", Limit=60)
    assert [entry["Id"] for entry in favorites_data] == favorites
    profile = {
        "server": name, "viewer": viewer_id, "username": username, "version": version["Version"],
        "favorites": [{"id": item["Id"], "name": item["Name"]} for item in favorites_data],
        "ordinaryFavorites": [entry["Id"] for entry in list_items(Filters="IsFavorite", Limit=60)],
        "excluded": indexed[movie_title(role, MOVIES)], "library": library["Id"],
        "target": target, "synopsis": detail["Overview"], "ticks": ticks, "source": source["Id"],
    }

    def readback():
        existing = list_items(IncludeItemTypes="Movie", Filters="IsFavorite", SortBy="SortName",
                              SortOrder="Descending", Limit=60)
        assert [entry["Id"] for entry in existing] == favorites
        data = viewer.request(f"/UserItems/{target}/UserData")
        excluded = viewer.request(f"/UserItems/{profile['excluded']}/UserData")
        assert not data["Played"] and not excluded["IsFavorite"] and excluded["PlaybackPositionTicks"] == 0
        return {"bookmark": data["PlaybackPositionTicks"], "favoritesRetained": True, "excludedUnchanged": True}

    return profile, password, readback


@contextmanager
def fixture(root, role, key):
    for part in ("media", "config", "cache"):
        (root / part).mkdir(parents=True)
    PAGING["make_media"](root, MOVIES + 1, 0, False)
    for index in range(MOVIES + 1):
        directory = root / "media" / "movies" / f"Paging Resume Movie {index:02} (2025)"
        nfo, = directory.glob("*.nfo")
        nfo.write_text(f"<movie><title>{movie_title(role, index)}</title><year>2025</year>"
                       f"<plot>Exact {role} favorite movie at index {index}.</plot></movie>\n")

    container = subprocess.check_output([
        "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
        "--label", f"org.moonfin.fixture={LABEL}",
        "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
        "--mount", f"type=bind,source={root / 'config'},target=/config",
        "--mount", f"type=bind,source={root / 'cache'},target=/cache",
        "ghcr.io/jellyfin/jellyfin:12.4",
    ], text=True).strip()
    try:
        upstream = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
        profile, password, readback = seed(role, upstream)
        with ThreadingHTTPServer(("127.0.0.1", 0), FavoritesRelay) as relay:
            relay.upstream = urlsplit(upstream)
            relay.fixture_key = key
            relay.viewer_id = profile["viewer"]
            relay.tokens = set()
            relay.lock = Lock()
            relay.receipt = {kind: [] for kind in ("favorites", "transport", "edl", "details", "shelves", "writes")}
            relay.released = Event()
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
    with TemporaryDirectory(prefix="moonfin-stock-tv-linked-favorite-movies-") as temporary, ExitStack() as stack:
        key = secrets.token_urlsafe(24)
        roles = {role: stack.enter_context(fixture(Path(temporary) / role, role, key)) for role in ("primary", "linked")}
        stock = {role: values[1] for role, values in roles.items()}
        assert stock["primary"]["viewer"] != stock["linked"]["viewer"]
        assert stock["primary"]["target"] == stock["linked"]["target"]
        assert [item["id"] for item in stock["primary"]["favorites"]] == [item["id"] for item in stock["linked"]["favorites"]]
        environment = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_TV_LINKED_FAVORITES_CASE": args.case,
            "TEST_RUNNER_MOONFIN_TV_LINKED_FAVORITES_KEY": key,
            "TEST_RUNNER_MOONFIN_TV_LINKED_FAVORITES_STOCK": json.dumps(stock),
        })
        for role, (relay, _, password, _) in roles.items():
            prefix = f"TEST_RUNNER_MOONFIN_TV_LINKED_FAVORITES_{role.upper()}_"
            environment.update({prefix + "URL": f"http://127.0.0.1:{relay.server_port}", prefix + "PASSWORD": password})
        readbacks = {}
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()),
                "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", "-only-testing:" + HOST, "-only-testing:" + UI,
            ], env=environment).returncode
            if status == 0:
                summary = json.loads(subprocess.check_output([
                    "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
                ]))
                assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
                readbacks = {role: callback() for role, (_, _, _, callback) in roles.items()}
                assert readbacks["primary"]["bookmark"] == stock["primary"]["ticks"]
                if args.case == "linked":
                    assert readbacks["linked"]["bookmark"] > stock["linked"]["ticks"]
                else:
                    assert readbacks["linked"]["bookmark"] == stock["linked"]["ticks"]
        finally:
            result = {"stock": stock, "readbacks": readbacks}
            for role, (relay, _, _, _) in roles.items():
                with relay.lock:
                    result[role] = relay.receipt.copy()
            args.receipt.write_text(json.dumps(result, indent=2) + "\n")
    return status


if __name__ == "__main__":
    raise SystemExit(main())
