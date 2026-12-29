#!/usr/bin/env python3
"""Verify iPhone scrolling or Siri focus in the Jellyfin Movie recommendation rail."""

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
from threading import Lock, Thread
import time
from urllib.parse import urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
SERIES = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-search-tv-titles.py"))
BROWSE = SERIES["BROWSE"]
DVR = SERIES["DVR"]
UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneMovieRecommendationsContinuePastFifteen"
ORDER = "MoonfinNativeTests/HomeRecommendationTests/testExpandedMovieShelfPreservesItsPreviewOrderForBothSources"
TV_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinTVMovieRecommendationsKeepTheExactLateCardOnBack"
ANCHOR = "Atlas"
TAIL = "Orchard Signal"
WATCHED = "Atlas Previously Watched"
HIDDEN = "Atlas Restricted Film"
VISIBLE = [ANCHOR, WATCHED, *(f"Atlas Entry {number:02d}" for number in range(1, 17)), TAIL]
LIBRARY = "Atlas Archive"
RESTRICTED_LIBRARY = "Restricted Atlas Archive"


def prepare(root, origin):
    administrator = DVR["Jellyfin"](origin)
    DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
    username = "atlas-viewer-" + secrets.token_hex(4)
    owner, viewer, password = SERIES["sign_in"](origin, administrator, username, "atlas-recommendations-stock-setup")
    template = BROWSE["create_template"](root)
    for location, library, titles in (("visible", LIBRARY, VISIBLE), ("restricted", RESTRICTED_LIBRARY, [HIDDEN])):
        for name in titles:
            folder = root / "media" / location / (name + " (2005)")
            folder.mkdir(parents=True)
            asset = folder / folder.name
            os.link(template, asset.with_suffix(".mp4"))
            asset.with_suffix(".nfo").write_text(f"<movie><title>{name}</title><year>2005</year><genre>Drama</genre></movie>\n")
        administrator.add_library(library, "movies", "/media/" + location)
    administrator.request("/Library/Refresh", "POST")
    items = f"/Users/{viewer}/Items"
    views = f"/Users/{viewer}/Views"
    params = dict(Recursive="true", IncludeItemTypes="Movie", Fields="Genres,UserData,ProductionYear")
    for _ in range(65):
        indexed = {row["Name"]: row for row in owner.request(items + "?" + urlencode(params))["Items"]}
        libraries = {row["Name"]: row["Id"] for row in owner.request(views)["Items"]}
        if set(indexed) == set(VISIBLE) | {HIDDEN} and {LIBRARY, RESTRICTED_LIBRARY} <= libraries.keys():
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the exact Movie libraries and titles.")
    stock = {key: {"id": indexed[name]["Id"], "title": name} for key, name in (
        ("anchor", ANCHOR), ("tail", TAIL), ("watched", WATCHED), ("hidden", HIDDEN),
    )}
    for name in VISIBLE:
        assert indexed[name]["Genres"] == ["Drama"] and indexed[name]["ProductionYear"] == 2005
    policy = administrator.request(f"/Users/{viewer}")["Policy"]
    policy.update(EnableAllFolders=False, EnabledFolders=[libraries[LIBRARY]])
    administrator.request(f"/Users/{viewer}/Policy", "POST", policy)
    assert [row["Id"] for row in owner.request(views)["Items"]] == [libraries[LIBRARY]]
    visible = owner.request(items + "?" + urlencode(params | {"ParentId": libraries[LIBRARY]}))["Items"]
    assert {row["Name"] for row in visible} == set(VISIBLE)
    try:
        owner.request(items + "/" + stock["hidden"]["id"])
    except RuntimeError as refusal:
        assert str(refusal).endswith(("returned HTTP 401", "returned HTTP 403", "returned HTTP 404"))
        stock["hiddenStatus"] = int(str(refusal).rsplit(" ", 1)[1])
    else:
        raise RuntimeError("The ordinary fixture viewer can still read the restricted Movie.")
    owner.request("/UserPlayedItems/" + stock["watched"]["id"], "POST")
    time.sleep(1)
    owner.request("/UserPlayedItems/" + stock["anchor"]["id"], "POST")
    seeds = owner.request(items + "?" + urlencode(params | dict(Filters="IsPlayed", SortBy="DatePlayed", SortOrder="Descending")))
    assert [row["Id"] for row in seeds["Items"]] == [stock["anchor"]["id"], stock["watched"]["id"]]
    stock["allowedLibrary"] = libraries[LIBRARY]
    stock["visibleIDs"] = sorted(row["Id"] for row in visible)
    return viewer, username, password, stock


class RecommendationRelay(BROWSE["LibraryRelay"]):
    do_GET = do_POST = do_HEAD = do_PUT = do_DELETE = BROWSE["LibraryRelay"].exchange

    def catalog_rejection(self, path, query):
        return None

    def authorized(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return bool(token and token[1] in self.server.tokens)

    def request_rejection(self, path, query, body):
        if (path.startswith("/Sessions/Playing") or path.endswith("/PlaybackInfo") or
                path.startswith("/Videos/") and ("stream" in path.lower() or path.endswith(".m3u8"))):
            with self.server.lock:
                self.server.receipt["playback"].append(path)
            return 403
        if self.command in {"POST", "DELETE", "PUT"} and path.startswith(("/UserItems", "/UserPlayedItems", "/UserFavoriteItems", "/Playlists")):
            with self.server.lock:
                self.server.receipt["writes"].append(path)
            return 403
        return None

    def observe_response(self, path, query, body, status):
        if self.command != "GET":
            return
        server = self.server
        items = f"/Users/{server.viewer_id}/Items"
        anchor = server.stock["anchor"]["id"]
        entry = None
        if (path == items and query.get("sortby") == "DatePlayed" and query.get("filters") == "IsPlayed"
                and query.get("limit") == "30"
                and query.get("fields") == "Overview,Genres,Tags,People,Studios,SeriesId"):
            entry = ("playedSeeds", dict(kind="seed", types=query.get("includeitemtypes")))
        elif (path == items and query.get("sortby") == "PremiereDate" and query.get("limit") == "100"
              and query.get("fields") == "Overview,Genres,Tags,People,Studios"):
            entry = ("recommendations", dict(kind="candidates", types=query.get("includeitemtypes")))
        elif path == f"/Items/{anchor}/Similar" and query.get("limit") == "100":
            entry = ("recommendations", dict(kind="similar", types=None))
        elif path.startswith(items + "/") and re.fullmatch(r"[a-f0-9]{32}", path.rsplit("/", 1)[-1]):
            entry = ("details", dict(item=path.rsplit("/", 1)[-1]))
        if entry is not None:
            key, row = entry
            with server.lock:
                server.receipt[key].append(dict(row, authorized=self.authorized() and (
                    row.get("kind") != "similar" or query.get("userid") == server.viewer_id), status=status))


def assert_receipt(receipt, stock):
    assert receipt["playback"] == receipt["writes"] == []
    assert {item["kind"] for item in receipt["recommendations"]} == {"candidates", "similar"}
    assert any(item["types"] == "Movie" for item in receipt["playedSeeds"])
    assert all(item["authorized"] and item["status"] == 200 for item in receipt["recommendations"] + receipt["playedSeeds"])
    assert all(item["types"] == "Movie" for item in receipt["recommendations"] if item["kind"] != "similar")
    assert any(row == {"item": stock["tail"]["id"], "authorized": True, "status": 200} for row in receipt["details"])
    assert all(row["item"] in stock["visibleIDs"] and row["authorized"] for row in receipt["details"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--ui-only", action="store_true", help="Retry the signed UI selector without repeating the ranking test.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a fresh result bundle.")
    with TemporaryDirectory(prefix=f"stock-{args.platform}-movie-recommendations-") as temporary:
        root = Path(temporary)
        for name in ("media", "config", "cache"):
            (root / name).mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            origin = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            viewer, username, password, stock = prepare(root, origin)
            print("Stock Jellyfin " + DVR["Jellyfin"](origin).request("/System/Info/Public")["Version"], flush=True)
            with ThreadingHTTPServer(("127.0.0.1", 0), RecommendationRelay) as relay:
                relay.upstream = urlsplit(origin)
                relay.viewer_id, relay.stock = viewer, stock
                relay.fixture_key, relay.lock, relay.tokens = secrets.token_urlsafe(24), Lock(), set()
                relay.receipt = dict(recommendations=[], playedSeeds=[], details=[], writes=[], playback=[], stock=stock)
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                relay_url = f"http://127.0.0.1:{relay.server_port}"
                prefix = "TV" if args.platform == "tvos" else "IPHONE"
                env = dict(os.environ, **{f"TEST_RUNNER_MOONFIN_{prefix}_MOVIE_RECOMMENDATIONS_" + key: value
                           for key, value in {"URL": relay_url, "KEY": relay.fixture_key,
                                              "USER": username, "PASSWORD": password, "STOCK": json.dumps(stock)}.items()})
                if args.platform == "tvos":
                    scheme, tests = "MoonfinNativeTV", (SERIES["TV_SEED"], TV_UI)
                    env.update({"TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_URL": relay_url,
                                "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_USERNAME": username,
                                "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_PASSWORD": password,
                                "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_VIEWER": viewer,
                                "TEST_RUNNER_MOONFIN_TV_MOVIE_RECOMMENDATION_ROW": "1"})
                else:
                    scheme, tests = "MoonfinNative", (UI,) if args.ui_only else (ORDER, UI)
                selectors = ["-only-testing:" + test for test in tests]
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                        "-derivedDataPath", str(args.derived_data.resolve()), "-jobs", "3", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", "-destination", "id=" + args.device, "-parallel-testing-enabled", "NO",
                        *selectors, "-resultBundlePath", str(args.result_bundle.resolve()),
                    ], check=True, env=env)
                    report = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                        "--path", str(args.result_bundle.resolve())]))
                    assert (report["passedTests"], report["failedTests"], report["skippedTests"]) == (len(selectors), 0, 0)
                finally:
                    relay.shutdown()
                    thread.join()
                    args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
                assert_receipt(relay.receipt, stock)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
