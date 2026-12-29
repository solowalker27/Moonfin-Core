#!/usr/bin/env python3
"""Verify Apple Search Home hides keep the exact stock Jellyfin bookmarks."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock, Thread
import time
from urllib.parse import urlsplit


NATIVE = Path(__file__).resolve().parents[1]
NEXT_UP = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-next-up-hide.py"))
HIDE = NEXT_UP["HIDE"]
TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
        "testStockJellyfinIPhoneSearchHidesOnlyTheSelectedLocalActivityWithoutResettingResume")
TV_SEED = ("MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/"
           "testSeedStockJellyfinHomeNextUpHideViewers")
TV_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
           "testStockJellyfinAppleTVSearchHidesOnlyTheSelectedLocalActivityWithoutResettingResume")
IPHONE_LIBRARY_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                       "testStockJellyfinIPhoneLibraryHidesOnlyTheExactBookmarkedMovieFromHome")
TV_LIBRARY_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                   "testStockJellyfinAppleTVLibraryHidesOnlyTheExactBookmarkedMovieFromHome")
IPHONE_EPISODE_DETAILS_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                               "testStockJellyfinIPhoneEpisodeDetailsHidesOnlyTheSelectedSeriesActivity")
TV_EPISODE_DETAILS_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                           "testStockJellyfinAppleTVEpisodeDetailsHidesOnlyTheFocusedSeriesActivity")


def add_movies(stock, viewer, other, *, library=False):
    titles = {"Amber Matinee", "Amber Preview", "Amber Reserve"} if library else {"Amber Matinee", "Amber Preview"}
    for _ in range(45):
        rows = viewer.request(f"/Users/{stock['viewer']}/Items?Recursive=true&IncludeItemTypes=Movie")["Items"]
        movies = {row["Name"]: row["Id"] for row in rows}
        if titles <= movies.keys():
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index both activity Movies.")
    items = stock["items"]
    for name, title in (("movie", "Amber Matinee"), ("freshMovie", "Amber Preview")):
        items[name] = {"id": movies[title], "title": title}
    HIDE["set_bookmark"](viewer, items["movie"], 180_000_000, 0)
    HIDE["set_bookmark"](other, items["movie"], 520_000_000, 0)
    if library:
        items["reserveMovie"] = {"id": movies["Amber Reserve"], "title": "Amber Reserve"}
        HIDE["set_bookmark"](viewer, items["reserveMovie"], 320_000_000, 0)
        HIDE["set_bookmark"](other, items["reserveMovie"], 270_000_000, 0)
        views = {row["Name"]: row for row in viewer.request(f"/Users/{stock['viewer']}/Views")["Items"]}
        stock["movieLibrary"] = views["Search Activity Movies"]["Id"]
        stock["seriesLibrary"] = views["Home Hide Television"]["Id"]
        assert views["Search Activity Movies"]["CollectionType"] == "movies"
        assert views["Home Hide Television"]["CollectionType"] == "tvshows"
    for episode, key in (("target", "targetParent"), ("fresh", "freshParent")):
        row = viewer.request(f"/Users/{stock['viewer']}/Items/{items[episode]['id']}")
        parent = viewer.request(f"/Users/{stock['viewer']}/Items/{row['SeriesId']}")
        assert parent["Type"] == "Series"
        items[key] = {"id": parent["Id"], "title": parent["Name"]}
        if library:
            assert not parent["UserData"].get("PlaybackPositionTicks"), parent["UserData"]
    initial = NEXT_UP["shelves"](viewer, stock["viewer"])
    assert {items[k]["id"] for k in ("movie", "target", "survivor", "nextSibling")} <= set(initial["resume"]), initial
    assert {items[k]["id"] for k in ("fresh", "nextSurvivor")} <= set(initial["nextUp"]), initial
    if library:
        assert items["reserveMovie"]["id"] in initial["resume"]
        assert items["freshMovie"]["id"] not in initial["resume"]
    native_next = viewer.request(f"/Shows/NextUp?UserId={stock['viewer']}")["Items"]
    (selected,) = [item for item in native_next if item.get("SeriesId") == items["freshParent"]["id"]]
    assert any(item["Id"] == items["nextSurvivor"]["id"] for item in native_next)
    items["nextTarget"] = {"id": selected["Id"], "title": selected["Name"]}


def add_episode_details(stock, viewer, other):
    viewer_id = stock["viewer"]
    items = stock["items"]
    views = {row["Name"]: row for row in viewer.request(f"/Users/{viewer_id}/Views")["Items"]}
    library = views["Home Hide Television"]
    assert library["CollectionType"] == "tvshows"
    stock["seriesLibrary"] = library["Id"]
    for key, parent_key, season_key in (("target", "targetParent", "targetSeason"),
                                        ("nextTarget", "freshParent", "freshSeason")):
        episode = viewer.request(f"/Users/{viewer_id}/Items/{items[key]['id']}")
        parent = items[parent_key]
        assert episode["Type"] == "Episode" and episode["SeriesId"] == parent["id"]
        season = viewer.request(f"/Users/{viewer_id}/Items/{episode['SeasonId']}")
        assert season["Type"] == "Season" and season["SeriesId"] == parent["id"]
        items[season_key] = {"id": season["Id"], "title": season["Name"]}
        for scope in ("", f"&SeasonId={season['Id']}"):
            listing = viewer.request(f"/Shows/{parent['id']}/Episodes?UserId={viewer_id}{scope}")["Items"]
            assert [row["Id"] for row in listing].count(episode["Id"]) == 1
    assert HIDE["user_data"](viewer, items["target"])["position"] > 0
    assert HIDE["user_data"](viewer, items["nextTarget"])["position"] == 0
    # Materialize the sibling from the selected Next Up series in the phone's first shelf viewport.
    HIDE["set_bookmark"](viewer, items["nextSibling"], 550_000_000, 0)
    HIDE["set_bookmark"](other, items["nextSibling"], 630_000_000, 0)


def capture(stock, viewer, other):
    state = NEXT_UP["snapshot"](stock, viewer, other)
    for key, profile in (("active", viewer), ("other", other)):
        names = ("movie", "freshMovie", "sibling", "survivor", "reserveMovie", "targetParent", "freshParent")
        if "movieLibrary" not in stock:
            names = names[:4]
        if "targetSeason" in stock["items"]:
            names += ("target", "nextTarget")
        for item in names:
            state[key][item] = HIDE["user_data"](profile, stock["items"][item])
    return state


class SearchActivityRelay(HIDE["HideRelay"]):
    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if self.command in {"POST", "DELETE", "PUT", "PATCH"} and path not in {
            "/Users/AuthenticateByName", "/Sessions/Capabilities/Full", "/Sessions/Capabilities"
        }:
            with self.server.lock:
                self.server.receipt["otherWrites"].append(dict(method=self.command, path=path, status=status))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Dedicated simulator identifier.")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    routes = parser.add_mutually_exclusive_group()
    routes.add_argument("--library", action="store_true", help="Exercise exact Movie Library activity instead of Search.")
    routes.add_argument("--episode-details", action="store_true", help="Exercise the Series and Season Episode menus.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()

    def media(root):
        NEXT_UP["make_media"](root)
        series = sorted((root / "media").iterdir())
        television = root / "media" / "television"
        television.mkdir()
        for folder in series:
            folder.rename(television / folder.name)
        titles = ("Amber Matinee", "Amber Preview", "Amber Reserve") if args.library else ("Amber Matinee", "Amber Preview")
        for title in titles:
            directory = root / "media" / "movies" / f"{title} (2025)"
            directory.mkdir(parents=True)
            os.link(root / "episode.mp4", directory / f"{directory.name}.mp4")
            genres = ""
            if args.library:
                genres = "<genre>Action</genre><genre>Drama</genre>" if title == "Amber Matinee" else "<genre>Drama</genre>"
            (directory / f"{directory.name}.nfo").write_text(f"<movie><title>{title}</title><year>2025</year>{genres}</movie>\n")

    # Reuse the proven stock Episode/Sibling/Next Up fixture while adding a separate Movie library.
    libraries = (("Home Hide Television", "tvshows", "/media/television"),
                 ("Search Activity Movies", "movies", "/media/movies"))
    route = "episode-details" if args.episode_details else "library" if args.library else "search"
    temporary = TemporaryDirectory(prefix=f"moonfin-stock-{args.platform}-{route}-activity-",
                                   dir=args.receipt.resolve().parent)
    with temporary as temp, HIDE["fixture"](Path(temp), media, libraries=libraries) as data:
        address, (stock, viewer, other, password, peer_password) = data
        NEXT_UP["arrange"](stock, viewer, other, combined=False)
        add_movies(stock, viewer, other, library=args.library)
        if args.episode_details:
            add_episode_details(stock, viewer, other)
        before = capture(stock, viewer, other)
        print("Stock Jellyfin " + stock["version"], flush=True)
        with ThreadingHTTPServer(("127.0.0.1", 0), SearchActivityRelay) as relay:
            relay.upstream = urlsplit(address)
            relay.fixture_key = secrets.token_urlsafe(24)
            relay.viewer_id = stock["viewer"]
            relay.tokens = set()
            relay.lock = Lock()
            relay.receipt = {key: [] for key in ("transport", "edl", "details", "writes", "otherWrites")}
            thread = Thread(target=relay.serve_forever, daemon=True)
            thread.start()
            env = dict(os.environ, **{
                "TEST_RUNNER_MOONFIN_SEARCH_ACTIVITY_URL": f"http://127.0.0.1:{relay.server_port}",
                "TEST_RUNNER_MOONFIN_SEARCH_ACTIVITY_USER": HIDE["VIEWER"],
                "TEST_RUNNER_MOONFIN_SEARCH_ACTIVITY_PASSWORD": password,
                "TEST_RUNNER_MOONFIN_SEARCH_ACTIVITY_KEY": relay.fixture_key,
                "TEST_RUNNER_MOONFIN_SEARCH_ACTIVITY_STOCK": json.dumps(stock),
            })
            if args.library:
                env["TEST_RUNNER_MOONFIN_LIBRARY_ACTIVITY"] = "1"
            scheme, tests = "MoonfinNative", (IPHONE_LIBRARY_TEST if args.library else TEST,)
            if args.episode_details:
                tests = (IPHONE_EPISODE_DETAILS_TEST,)
                env.update({
                    "TEST_RUNNER_MOONFIN_EPISODE_DETAILS_ACTIVITY": "1",
                    "TEST_RUNNER_MOONFIN_EPISODE_DETAILS_PEER": NEXT_UP["OTHER"],
                    "TEST_RUNNER_MOONFIN_EPISODE_DETAILS_PEER_PASSWORD": peer_password,
                })
            if args.platform == "tvos":
                test = TV_EPISODE_DETAILS_TEST if args.episode_details else TV_LIBRARY_TEST if args.library else TV_TEST
                scheme, tests = "MoonfinNativeTV", (TV_SEED, test)
                seed = {**stock, "legacyHiddenSeries": None}
                if args.episode_details:
                    seed["detailStyle"] = "modern"
                    episode = stock["items"]["sibling"]
                    parent = stock["items"]["targetParent"]
                    season = stock["items"]["targetSeason"]
                    leaf = viewer.request(f"/Users/{stock['viewer']}/Items/{episode['id']}")
                    assert leaf["SeriesId"] == parent["id"] and leaf["SeasonId"] == season["id"]
                env.update({
                    "TEST_RUNNER_MOONFIN_TV_NEXT_UP_HIDE_URL": env["TEST_RUNNER_MOONFIN_SEARCH_ACTIVITY_URL"],
                    "TEST_RUNNER_MOONFIN_TV_NEXT_UP_HIDE_USERNAME": HIDE["VIEWER"],
                    "TEST_RUNNER_MOONFIN_TV_NEXT_UP_HIDE_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_TV_NEXT_UP_HIDE_OTHER_USERNAME": NEXT_UP["OTHER"],
                    "TEST_RUNNER_MOONFIN_TV_NEXT_UP_HIDE_OTHER_PASSWORD": peer_password,
                    "TEST_RUNNER_MOONFIN_TV_NEXT_UP_HIDE_STOCK": json.dumps(seed),
                })
            try:
                status = subprocess.run([
                    "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                    "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                    "-destination", "id=" + args.device, "-parallel-testing-enabled", "NO", "-jobs", "3",
                    "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                    *("-only-testing:" + test for test in tests),
                ], env=env).returncode
            finally:
                relay.shutdown()
                thread.join()
                after = capture(stock, viewer, other)
                args.receipt.write_text(json.dumps({"stock": stock, "before": before, "after": after, **relay.receipt}, indent=2) + "\n")
            if status == 0:
                summary = json.loads(subprocess.check_output([
                    "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
                ]))
                assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
                assert before == after
                assert not any(relay.receipt[key] for key in ("transport", "edl", "writes", "otherWrites"))
            return status


if __name__ == "__main__":
    raise SystemExit(main())
