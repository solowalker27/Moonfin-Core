#!/usr/bin/env python3
"""Exercise entirely filtered Apple TV Home pages on disposable stock Jellyfin."""

import argparse
from datetime import datetime, timedelta, timezone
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
from urllib.parse import urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
HIDE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-home-hide.py"))
DVR = HIDE["DVR"]
ACTIVITY = HIDE["ACTIVITY"]
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinHiddenHomePagingViewer"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinHiddenHomePagesKeepTheirRawOffsets"
RESUME_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinStandaloneResumePagesKeepTheirBookmarkAndScope"
ORDER_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinEditHomeMovesOneVisibleRowAcrossDisabledPinnedLibraries"
GROUPS_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinEditHomeGroupsStartCollapsedAndPreserveEnabledOrder"
USERNAME = "Hidden Home Paging Viewer"
PAGE_SIZE = 18
COUNT = 40
LATER_COUNT = 58
HIDDEN_RESUME_SERIES = "Paging Hidden Resume Series"
HIDDEN_RESUME_EPISODES = ("Paging Hidden Resume Episode 01", "Paging Hidden Resume Episode 02")


def make_media(root, movie_count, next_up_count, resume_series):
    clip = root / "fixture.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=navy:s=160x90:r=12:d=90",
        "-f", "lavfi", "-i", "anullsrc=channel_layout=stereo:sample_rate=48000", "-shortest", "-threads", "2",
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", str(clip),
    ], check=True)
    for index in range(movie_count):
        movie = f"Paging Resume Movie {index:02}"
        folder = root / "media" / "movies" / f"{movie} (2025)"
        folder.mkdir(parents=True)
        stem = folder / folder.name
        os.link(clip, stem.with_suffix(".mp4"))
        stem.with_suffix(".nfo").write_text(
            f"<movie><title>{movie}</title><year>2025</year><plot>{movie} stock paging synopsis.</plot></movie>\n"
        )
    shows = [(f"Paging Next Up Series {index:02}", (f"Prior Episode {index:02}", f"Paging Next Up Episode {index:02}"))
             for index in range(next_up_count)]
    if resume_series:
        shows.append((HIDDEN_RESUME_SERIES, HIDDEN_RESUME_EPISODES))
    for series, episodes in shows:
        show = root / "media" / "shows" / f"{series} (2025)"
        season = show / "Season 01"
        season.mkdir(parents=True)
        (show / "tvshow.nfo").write_text(f"<tvshow><title>{series}</title><year>2025</year></tvshow>\n")
        for number, title in enumerate(episodes, start=1):
            episode = season / f"{series} S01E{number:02}"
            os.link(clip, episode.with_suffix(".mp4"))
            episode.with_suffix(".nfo").write_text(
                f"<episodedetails><title>{title}</title><season>1</season><episode>{number}</episode>"
                f"<aired>2025-01-0{number}</aired><plot>{title} stock paging synopsis.</plot></episodedetails>\n"
            )


def actual_pages(viewer, viewer_id, endpoint, *allowed_counts):
    path = ("/UserItems/Resume?MediaTypes=Video" if endpoint == "resume" else f"/Shows/NextUp?UserId={viewer_id}")

    def read(offset):
        scope = urlencode({"Limit": PAGE_SIZE, "StartIndex": offset})
        return viewer.request(f"{path}&{scope}")

    first = read(0)
    count = first["TotalRecordCount"]
    assert count in allowed_counts, (endpoint, count, allowed_counts)
    found = []
    for offset in range(0, count, PAGE_SIZE):
        page = first if offset == 0 else read(offset)
        assert page["TotalRecordCount"] == count, (endpoint, page["TotalRecordCount"])
        assert len(page["Items"]) == min(count - offset, PAGE_SIZE)
        found.extend({"id": item["Id"], "title": item["Name"], "series": item.get("SeriesId")} for item in page["Items"])
    assert len({item["id"] for item in found}) == count
    return found


def prepare(address, exhaust, movie_count, next_up_count, layout, hold_first):
    resume_series = layout in {"standalone-resume", "standalone-both"}
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    if not version.startswith("12.4"):
        raise RuntimeError(f"Expected stock Jellyfin 12.4, got {version}.")
    viewer, viewer_id, password = HIDE["ordinary_viewer"](admin, address, USERNAME)
    config = admin.request("/System/Configuration")
    config["MinResumeDurationSeconds"] = 0
    admin.request("/System/Configuration", "POST", config)
    admin.add_library("Paging Movies", "movies", "/media/movies")
    admin.add_library("Paging Shows", "tvshows", "/media/shows")
    admin.request("/Library/Refresh", "POST")
    movies = [f"Paging Resume Movie {index:02}" for index in range(movie_count)]
    titles = set(movies)
    if resume_series:
        titles.update(HIDDEN_RESUME_EPISODES)
    for prefix in ("Prior Episode", "Paging Next Up Episode"):
        titles.update(f"{prefix} {index:02}" for index in range(next_up_count))
    for _ in range(55):
        request = f"/Users/{viewer_id}/Items?Recursive=true&IncludeItemTypes=Movie,Episode"
        items = {entry["Name"]: entry["Id"] for entry in viewer.request(request)["Items"]}
        if titles.issubset(items):
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index all controlled Home paging media.")
    now = datetime.now(timezone.utc)
    for index in range(next_up_count):
        played_at = (now - timedelta(minutes=index)).isoformat()
        prior = items[f"Prior Episode {index:02}"]
        viewer.request(f"/UserPlayedItems/{prior}?" + urlencode({"DatePlayed": played_at}), "POST")
    resume_titles = [*HIDDEN_RESUME_EPISODES, *movies] if resume_series else movies
    bookmark_ticks = {}
    for index, title in enumerate(resume_titles):
        played_at = (now - timedelta(minutes=index)).isoformat()
        item = items[title]
        ticks = 220_000_000 + index * 10_000
        viewer.request(f"/UserItems/{item}/UserData", "POST",
                       {"PlaybackPositionTicks": ticks, "LastPlayedDate": played_at})
        bookmark_ticks[item] = ticks
    resume = actual_pages(viewer, viewer_id, "resume", len(resume_titles))
    next_counts = (next_up_count, next_up_count + 1) if resume_series else (next_up_count,)
    next_up = actual_pages(viewer, viewer_id, "nextUp", *next_counts)
    assert all(item["series"] for item in next_up)
    edit_order = layout in {"edit-order", "edit-groups"}
    resume_prefix = 0 if edit_order or layout == "standalone" else len(resume) if exhaust else 2 * PAGE_SIZE
    next_prefix = 0 if edit_order or layout == "standalone-resume" else len(next_up) if exhaust else 2 * PAGE_SIZE
    hidden = {f"series:{item['series']}" if item["series"] else f"item:{item['id']}" for item in resume[:resume_prefix]}
    for item in next_up[:next_prefix]:
        hidden.update((f"series:{item['series']}", f"nextUp:series:{item['series']}"))
    resume_ids = {item["id"] for item in resume[:PAGE_SIZE]}
    visible_next_up = [item for item in next_up[next_prefix:next_prefix + PAGE_SIZE]
                       if not resume_series or item["id"] not in resume_ids]
    stock = {"version": version, "viewer": viewer_id, "exhaust": exhaust, "hidden": sorted(hidden),
             "standalone": layout != "combined", "holdsFirstPage": hold_first, "both": layout == "standalone-both",
             "visibleResume": resume[resume_prefix:resume_prefix + PAGE_SIZE], "visibleNextUp": visible_next_up,
             "rawResume": resume, "rawNextUp": next_up, "details": {}}
    for item in visible_next_up:
        data = viewer.request(f"/Users/{viewer_id}/Items/{item['id']}")
        stock["details"][item["id"]] = data["Overview"]
    if layout == "standalone" and hold_first:
        item = stock["visibleResume"][0]
        stock["details"][item["id"]] = viewer.request(f"/Users/{viewer_id}/Items/{item['id']}")["Overview"]
    if resume_series:
        series_ids = {item["series"] for item in resume[:resume_prefix] if item["title"] in HIDDEN_RESUME_EPISODES}
        assert len(series_ids) == 1 and None not in series_ids
        stock["hiddenSeries"] = series_ids.pop()
        stock["hiddenEpisodes"] = [items[title] for title in HIDDEN_RESUME_EPISODES]
        if not exhaust:
            item = stock["visibleResume"][1]
            data = viewer.request(f"/Users/{viewer_id}/Items/{item['id']}")
            stock["details"][item["id"]] = data["Overview"]
            source, = data["MediaSources"]
            assert data["UserData"]["PlaybackPositionTicks"] == bookmark_ticks[item["id"]]
            stock["bookmark"] = {"source": source["Id"], "ticks": bookmark_ticks[item["id"]]}
    if edit_order:
        libraries = viewer.request(f"/Users/{viewer_id}/Views")["Items"]
        movie_library, = (library for library in libraries if library["Name"] == "Paging Movies")
        movie, = resume
        episode, = next_up
        data = viewer.request(f"/Users/{viewer_id}/Items/{movie['id']}")
        source, = data["MediaSources"]
        stock["editOrder"] = {"libraryIDs": [library["Id"] for library in libraries], "pinnedLibraryID": movie_library["Id"],
                              "movieID": movie["id"], "episodeID": episode["id"], "movieDetails": data["Overview"],
                              "source": source["Id"], "ticks": bookmark_ticks[movie["id"]]}
    return stock, password


class PagingRelay(ACTIVITY["ActivityRelay"]):
    def request_rejection(self, path, query, body):
        if path != self.server.hold_path or query.get("startindex") != "18":
            return None
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            if self.server.receipt["held"] or not token or token[1] not in self.server.tokens:
                return None
            self.server.receipt["held"] = True
        return None if self.server.released.wait(25) else 504

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        kind = {"/UserItems/Resume": "resume", "/Shows/NextUp": "nextUp"}.get(path)
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            authorized = bool(token and token[1] in self.server.tokens)
            if kind and self.command == "GET":
                scope = (query.get("userid") == self.server.viewer_id if kind == "nextUp"
                         else query.get("mediatypes") == "Video" and "userid" not in query)
                self.server.receipt["pages"].append({"source": kind, "offset": int(query.get("startindex", "0")),
                                                     "limit": int(query.get("limit", "0")), "status": status,
                                                     "authorized": authorized and scope})
            elif "startindex" in query and query["startindex"] != "0":
                self.server.receipt["otherPaging"].append(dict(path=path, status=status))

    do_DELETE = ACTIVITY["ActivityRelay"].exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated Apple TV simulator ID.")
    parser.add_argument("--case", choices=("later-visible", "exhausted"), required=True)
    parser.add_argument("--layout", choices=("combined", "standalone", "standalone-resume", "standalone-both", "edit-order", "edit-groups"), default="combined")
    parser.add_argument("--hold-first", action="store_true", help="Hold the first continuation of the row under test.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.hold_first and (args.layout not in {"standalone", "standalone-both"} or args.case != "later-visible"):
        parser.error("--hold-first requires later-visible with the standalone or standalone-both layout.")
    edit_home_tests = {"edit-order": ORDER_UI, "edit-groups": GROUPS_UI}
    if args.layout in edit_home_tests and args.case != "later-visible":
        parser.error("The Edit Home layouts use the later-visible case.")
    with TemporaryDirectory(prefix="moonfin-stock-tv-hidden-paging-") as temporary:
        root = Path(temporary)
        for name in ("media", "config", "cache"):
            (root / name).mkdir()
        exhaust = args.case == "exhausted"
        resume_series = args.layout in {"standalone-resume", "standalone-both"}
        resume_count = LATER_COUNT if resume_series and not exhaust else COUNT
        movie_count = resume_count - (len(HIDDEN_RESUME_EPISODES) if resume_series else 0)
        next_up_count = COUNT if exhaust or args.layout == "standalone-resume" else LATER_COUNT
        if args.layout in edit_home_tests:
            movie_count, next_up_count = 1, 1
        test = edit_home_tests.get(args.layout, RESUME_UI if resume_series else UI)
        make_media(root, movie_count, next_up_count, resume_series)
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-tv-hidden-paging",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = prepare(address, exhaust, movie_count, next_up_count, args.layout, args.hold_first)
            with ThreadingHTTPServer(("127.0.0.1", 0), PagingRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = stock["viewer"]
                relay.tokens = set()
                relay.lock = Lock()
                relay.hold_path = ({"standalone": "/Shows/NextUp", "standalone-both": "/UserItems/Resume"}[args.layout]
                                   if args.hold_first else None)
                relay.released = Event()
                relay.receipt = {"transport": [], "details": [], "edl": [], "pages": [], "otherPaging": [], "held": False}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                environment = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_TV_HIDDEN_PAGING_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_TV_HIDDEN_PAGING_USERNAME": USERNAME,
                    "TEST_RUNNER_MOONFIN_TV_HIDDEN_PAGING_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_TV_HIDDEN_PAGING_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_HIDDEN_PAGING_STOCK": json.dumps(stock),
                })
                try:
                    status = subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                        "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath",
                        str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                        "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                        "-only-testing:" + HOST, "-only-testing:" + test,
                    ], env=environment).returncode
                    if status == 0:
                        summary = json.loads(subprocess.check_output([
                            "xcrun", "xcresulttool", "get", "test-results", "summary",
                            "--path", str(args.result_bundle.resolve()),
                        ]))
                        assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
                finally:
                    with relay.lock:
                        args.receipt.write_text(json.dumps({"stock": stock, **relay.receipt}, indent=2) + "\n")
                    relay.shutdown()
                    thread.join()
        finally:
            subprocess.check_output(["docker", "stop", container])
    return status


if __name__ == "__main__":
    raise SystemExit(main())
