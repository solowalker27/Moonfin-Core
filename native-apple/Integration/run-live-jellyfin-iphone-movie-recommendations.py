#!/usr/bin/env python3
"""Verify the authorized stock Jellyfin Home recommendation rail."""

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
SERIES_UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneSeriesRecommendationsUseTheWatchedEpisodesParent"
ORDER = "MoonfinNativeTests/HomeRecommendationTests/testExpandedMovieShelfPreservesItsPreviewOrderForBothSources"
TV_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinTVMovieRecommendationsKeepTheExactLateCardOnBack"
TV_SERIES_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinTVSeriesRecommendationsKeepTheExactLateCardOnBack"
ANCHOR = "Atlas"
TAIL = "Orchard Signal"
WATCHED = "Atlas Previously Watched"
HIDDEN = "Atlas Restricted Film"
VISIBLE = [ANCHOR, WATCHED, *(f"Atlas Entry {number:02d}" for number in range(1, 17)), TAIL]
LIBRARY = "Atlas Archive"
RESTRICTED_LIBRARY = "Restricted Atlas Archive"


def create_title(filename, template, series):
    filename.mkdir(parents=True)
    name = filename.name.removesuffix(" (2005)")
    if series:
        (filename / "tvshow.nfo").write_text(f"<tvshow><title>{name}</title><year>2005</year><genre>Drama</genre></tvshow>\n")
        season = filename / "Season 01"
        season.mkdir()
        for number in range(1, 3 if name == ANCHOR else 2):
            episode = season / f"{name} S01E{number:02d}"
            os.link(template, episode.with_suffix(".mp4"))
            episode.with_suffix(".nfo").write_text(
                f"<episodedetails><title>{name} Chapter {number}</title><season>1</season><episode>{number}</episode></episodedetails>\n")
    else:
        asset = filename / filename.name
        os.link(template, asset.with_suffix(".mp4"))
        asset.with_suffix(".nfo").write_text(f"<movie><title>{name}</title><year>2005</year><genre>Drama</genre></movie>\n")


def prepare(root, origin, series):
    administrator = DVR["Jellyfin"](origin)
    DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
    username = "atlas-viewer-" + secrets.token_hex(4)
    owner, viewer, password = SERIES["sign_in"](origin, administrator, username, "atlas-recommendations-stock-setup")
    template = BROWSE["create_template"](root)
    for location, library, titles in (("visible", LIBRARY, VISIBLE), ("restricted", RESTRICTED_LIBRARY, [HIDDEN])):
        for name in titles:
            create_title(root / "media" / location / (name + " (2005)"), template, series)
        administrator.add_library(library, "tvshows" if series else "movies", "/media/" + location)
    administrator.request("/Library/Refresh", "POST")
    items = f"/Users/{viewer}/Items"
    views = f"/Users/{viewer}/Views"
    content = "Series" if series else "Movie"
    params = dict(Recursive="true", IncludeItemTypes=content, Fields="Genres,UserData,ProductionYear,SeriesId")
    for _ in range(65):
        indexed = {row["Name"]: row for row in owner.request(items + "?" + urlencode(params))["Items"]}
        libraries = {row["Name"]: row["Id"] for row in owner.request(views)["Items"]}
        ready = set(indexed) == set(VISIBLE) | {HIDDEN} and {LIBRARY, RESTRICTED_LIBRARY} <= libraries.keys()
        if ready and series:
            ready = all(indexed[name].get("Genres") == ["Drama"] for name in VISIBLE)
        if ready and series:
            episodes = owner.request(items + "?" + urlencode(params | dict(IncludeItemTypes="Episode")))["Items"]
            ready = sum(item.get("SeriesId") == indexed[ANCHOR]["Id"] for item in episodes) == 2 and len(episodes) == len(indexed) + 1
        if ready:
            break
        time.sleep(1)
    else:
        raise RuntimeError(f"Stock Jellyfin did not index the exact {content} libraries and titles.")
    stock = {key: {"id": indexed[name]["Id"], "title": name} for key, name in (
        ("anchor", ANCHOR), ("tail", TAIL), ("watched", WATCHED), ("hidden", HIDDEN),
    )}
    for name in VISIBLE:
        assert indexed[name]["Genres"] == ["Drama"]
        if not series:
            assert indexed[name]["ProductionYear"] == 2005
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
        raise RuntimeError(f"The ordinary fixture viewer can still read the restricted {content}.")
    owner.request("/UserPlayedItems/" + stock["watched"]["id"], "POST")
    seeds_query = params | dict(Filters="IsPlayed", SortBy="DatePlayed", SortOrder="Descending")
    if series:
        latest = sorted((item for item in episodes if item["SeriesId"] == stock["anchor"]["id"]), key=lambda item: item["IndexNumber"])
        for episode in latest:
            time.sleep(1)
            owner.request("/UserPlayedItems/" + episode["Id"], "POST")
        seeds = owner.request(items + "?" + urlencode(seeds_query | dict(IncludeItemTypes="Episode")))["Items"]
        stock["seedEpisodes"] = [item["Id"] for item in reversed(latest)]
        assert [item["Id"] for item in seeds[:2]] == stock["seedEpisodes"]
        assert all(item["SeriesId"] == stock["anchor"]["id"] for item in seeds[:2])
        assert any(item["SeriesId"] == stock["watched"]["id"] for item in seeds[2:])
    else:
        time.sleep(1)
        owner.request("/UserPlayedItems/" + stock["anchor"]["id"], "POST")
        seeds = owner.request(items + "?" + urlencode(seeds_query))["Items"]
        assert [row["Id"] for row in seeds] == [stock["anchor"]["id"], stock["watched"]["id"]]
    stock["content"] = content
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
        entry = None
        if (path == items and query.get("sortby") == "DatePlayed" and query.get("filters") == "IsPlayed"
                and query.get("limit") == "30"
                and query.get("fields") == "Overview,Genres,Tags,People,Studios,SeriesId"):
            entry = ("playedSeeds", dict(kind="seed", types=query.get("includeitemtypes")))
        elif (path == items and query.get("sortby") == "PremiereDate" and query.get("limit") == "100"
              and query.get("fields") == "Overview,Genres,Tags,People,Studios"):
            entry = ("recommendations", dict(kind="candidates", types=query.get("includeitemtypes")))
        elif query.get("limit") == "100" and (similar := re.fullmatch(r"/Items/([a-f0-9]{32})/Similar", path)):
            entry = ("recommendations", dict(kind="similar", types=None, anchor=similar[1]))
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
    content = stock["content"]
    assert any(item["types"] == ("Episode" if content == "Series" else "Movie") for item in receipt["playedSeeds"])
    assert all(item["authorized"] and item["status"] == 200 for item in receipt["recommendations"] + receipt["playedSeeds"])
    assert all(item["types"] == content for item in receipt["recommendations"] if item["kind"] == "candidates")
    assert all(item["anchor"] == stock["anchor"]["id"] for item in receipt["recommendations"] if item["kind"] == "similar")
    if content == "Series":
        assert any(row == {"item": stock["anchor"]["id"], "authorized": True, "status": 200} for row in receipt["details"])
    assert any(row == {"item": stock["tail"]["id"], "authorized": True, "status": 200} for row in receipt["details"])
    assert all(row["item"] in stock["visibleIDs"] and row["authorized"] for row in receipt["details"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--series", action="store_true", help="Run only the TV Shows recommendation case for the selected platform.")
    parser.add_argument("--ui-only", action="store_true", help="Retry the signed UI selector without repeating the ranking test.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a fresh result bundle.")
    media = "series" if args.series else "movie"
    with TemporaryDirectory(prefix=f"stock-{args.platform}-{media}-recommendations-") as temporary:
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
            viewer, username, password, stock = prepare(root, origin, args.series)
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
                env = dict(os.environ, **{f"TEST_RUNNER_MOONFIN_{prefix}_{media.upper()}_RECOMMENDATIONS_" + key: value
                           for key, value in {"URL": relay_url, "KEY": relay.fixture_key,
                                              "USER": username, "PASSWORD": password, "STOCK": json.dumps(stock)}.items()})
                if args.platform == "tvos":
                    scheme, tests = "MoonfinNativeTV", (SERIES["TV_SEED"], TV_SERIES_UI if args.series else TV_UI)
                    env.update({"TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_URL": relay_url,
                                "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_USERNAME": username,
                                "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_PASSWORD": password,
                                "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_VIEWER": viewer,
                                f"TEST_RUNNER_MOONFIN_TV_{media.upper()}_RECOMMENDATION_ROW": "1"})
                elif args.series:
                    scheme, tests = "MoonfinNative", (SERIES_UI,)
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
