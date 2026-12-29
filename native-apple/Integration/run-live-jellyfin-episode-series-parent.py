#!/usr/bin/env python3
"""Verify an ordinary Episode Details card's exact Series and its Back path."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
import time
from urllib.parse import urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
SERIES = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-search-tv-titles.py"))
DVR = SERIES["DVR"]
BROWSE = SERIES["BROWSE"]
TESTS = {
    "iphone": ("MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneEpisodeDetailsOpensExactSeriesFromStandaloneSeason",),
    "tvos": (SERIES["TV_SEED"],
             "MoonfinNativeTVUITests/MoonfinUITests/testStockJellyfinAppleTVEpisodeDetailsOpensExactSeriesFromStandaloneSeason"),
}


def prepare(root, address):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    username = "episode-series-viewer-" + secrets.token_hex(4)
    owner, owner_id, password = SERIES["sign_in"](address, admin, username, "episode-series-parent-stock")
    SERIES["create_series_library"](root, admin)
    endpoint = f"/Users/{owner_id}/Items"
    episode_query = urlencode(dict(Recursive="true", IncludeItemTypes="Episode", SearchTerm="Cobalt Playhead"))
    for _ in range(55):
        items = owner.request(f"{endpoint}?{episode_query}")["Items"]
        if len(items) == 1 and items[0].get("SeasonId") and items[0].get("SeriesId"):
            episode, = items
            season = owner.request(f"{endpoint}/{episode['SeasonId']}")
            series = owner.request(f"{endpoint}/{episode['SeriesId']}")
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock did not index the exact Episode, Season and Series.")
    assert episode["Type"] == "Episode" and season["Type"] == "Season" and series["Type"] == "Series"
    assert episode["SeasonId"] == season["Id"] and season["SeriesId"] == episode["SeriesId"] == series["Id"]
    parent_query = urlencode(dict(UserId=owner_id, SeasonId=season["Id"]))
    children = owner.request(f"/Shows/{series['Id']}/Episodes?{parent_query}")["Items"]
    assert episode["Id"] in [item["Id"] for item in children]
    assert all(item["SeriesId"] == series["Id"] and item["SeasonId"] == season["Id"] for item in children)
    search = urlencode(dict(Recursive="true", SearchTerm=season["Name"], Limit=240,
                            ExcludeItemTypes="Person,Studio,Genre,MusicGenre,TvChannel"))
    matches = owner.request(f"{endpoint}?{search}")["Items"]
    assert any(item["Id"] == season["Id"] and item["Type"] == "Season" for item in matches)
    stock = {key: dict(id=item["Id"], title=item["Name"]) for key, item in (
        ("episode", episode), ("season", season), ("series", series), ("leading", children[0]),
    )}
    stock["peerSeasons"] = [item["Id"] for item in matches if item["Type"] == "Season" and item["Id"] != season["Id"]]
    return admin, owner_id, username, password, stock


class ParentRelay(BROWSE["SearchMoviePlaybackRelay"]):
    def do_POST(self):
        controls = {"/fixture/deny-parent": "deny", "/fixture/allow-parent": "allow", "/fixture/short-select": "short-select"}
        phase = controls.get(self.path)
        if phase is None:
            return self.exchange()
        server = self.server
        if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
            return self.reply(404)
        with server.lock:
            server.phase = phase
            body = json.dumps(server.receipt).encode()
        return self.reply(200, body)

    do_DELETE = BROWSE["LibraryRelay"].exchange

    def catalog_rejection(self, path, query):
        server = self.server
        if self.command == "GET" and path == f"/Users/{server.viewer_id}/Items/{server.stock['series']['id']}":
            authorized = self.authorized()
            with server.lock:
                if server.phase == "deny":
                    server.receipt["parentReads"].append(dict(phase="deny", item=server.stock["series"]["id"],
                                                               status=404, authorized=authorized))
                    return 404
        return super().catalog_rejection(path, query)

    def request_rejection(self, path, query, body):
        if self.command in {"POST", "DELETE"} and path.startswith(("/UserItems", "/UserFavoriteItems", "/UserPlayedItems",
                                                                  "/Items", "/Playlists", "/Sessions/Playing", "/Videos")):
            with self.server.lock:
                self.server.receipt["writes"].append(path)
            return 403
        return super().request_rejection(path, query, body)

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        server = self.server
        parts = path.strip("/").split("/")
        if self.command == "GET" and len(parts) == 4 and parts[0] == "Users" and parts[2] == "Items":
            item = parts[3]
            if item not in server.movie_ids:
                return
            authorized = self.authorized() and parts[1] == server.viewer_id
            with server.lock:
                server.receipt["parentReads"].append(dict(phase=server.phase, item=item, status=status, authorized=authorized))


def assert_receipt(receipt, stock):
    reads = receipt["parentReads"]
    assert all(read["authorized"] for read in reads)
    assert [read["item"] for read in reads if read["status"] == 404] == [stock["series"]["id"]]
    assert [read["item"] for read in reads if read["phase"] == "deny"] == [stock["episode"]["id"], stock["series"]["id"]]
    established = [read["item"] for read in reads if read["phase"] == "allow"]
    assert established[:3] == [stock[key]["id"] for key in ("episode", "series", "season")]
    assert next(read for read in reads if read["phase"] == "short-select")["item"] == stock["episode"]["id"]
    assert receipt["transport"] == receipt["writes"] == [] and receipt["wrongViewer"] == 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", nargs="?")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--probe", action="store_true", help="Check exact standalone Season Search against stock only.")
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    parser.add_argument("--receipt", type=Path)
    args = parser.parse_args()
    if not args.probe and (not all((args.device, args.derived_data, args.result_bundle, args.receipt)) or args.result_bundle.exists()):
        parser.error("Provide the device, derived data, a fresh result bundle and receipt.")
    with TemporaryDirectory(prefix="moonfin-live-episode-series-parent-") as temporary:
        root = Path(temporary)
        for name in ("media", "config", "cache"):
            (root / name).mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache", "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            admin, owner, username, password, stock = prepare(root, address)
            print("Stock Jellyfin " + admin.request("/System/Info/Public")["Version"], flush=True)
            if args.probe:
                print(json.dumps(stock, indent=2))
                return
            with ThreadingHTTPServer(("127.0.0.1", 0), ParentRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = owner
                relay.owned = relay.other = ""
                relay.stock = stock
                relay.phase = "idle"
                relay.lock, relay.released = Lock(), Event()
                relay.released.set()
                relay.tokens = set()
                relay.movie_ids = {stock[key]["id"] for key in ("episode", "season", "series")}
                relay.receipt = dict(pages=[], heldPages=0, outsidePages=0, serverSearches=0, wrongViewer=0,
                                     parentReads=[], details=[], transport=[], writes=[])
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                url = f"http://127.0.0.1:{relay.server_port}"
                env = dict(os.environ, **{"TEST_RUNNER_MOONFIN_EPISODE_SERIES_PARENT_" + key: value for key, value in {
                    "URL": url, "KEY": relay.fixture_key, "USER": username, "PASSWORD": password, "STOCK": json.dumps(stock),
                }.items()})
                tv = args.platform == "tvos"
                if tv:
                    env.update({
                        "TEST_RUNNER_MOONFIN_TV_EPISODE_DETAILS_STYLE": "modern",
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_URL": url,
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_USERNAME": username,
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_PASSWORD": password,
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_VIEWER": owner,
                    })
                tests = TESTS[args.platform]
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", "MoonfinNativeTV" if tv else "MoonfinNative",
                        "-derivedDataPath", str(args.derived_data.resolve()), "-jobs", "3", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", "-destination", "id=" + args.device, "-parallel-testing-enabled", "NO",
                        *("-only-testing:" + test for test in tests), "-resultBundlePath", str(args.result_bundle.resolve()),
                    ], check=True, env=env)
                    summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results",
                        "summary", "--path", str(args.result_bundle.resolve())]))
                    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
                finally:
                    relay.shutdown()
                    thread.join()
                    args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
                assert_receipt(relay.receipt, stock)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
