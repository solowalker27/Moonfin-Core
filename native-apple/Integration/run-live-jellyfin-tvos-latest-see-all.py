#!/usr/bin/env python3
"""Verify Apple TV's default Latest See All against ordinary stock Jellyfin libraries."""

import argparse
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
BROWSE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
DVR = BROWSE["DVR"]
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinLatestSeeAllViewer"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinLatestSeeAllOpensTheExactLibrary"
USERNAME = "Latest Shelf Viewer"
LIBRARIES = {
    "movies": ("Latest Test Movies", "movies"),
    "shows": ("Latest Test Shows", "tvshows"),
    "empty": ("Latest Empty Movies", "movies"),
    "private": ("Private Test Movies", "movies"),
}
TARGET = "A Bookmarked Morning"
SIBLING = "B Second Screening"
SERIES = "Latest Lantern Series"
HIDDEN = "Hidden Night Screening"
SYNOPSIS = "The exact authorized movie reached from its Latest library shelf."
TICKS = 180_000_000


class LatestRelay(BROWSE["TVLibraryCardPlaybackRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
        parent = query.get("parentid")
        if self.command == "GET" and parent and route.path.endswith(("/Items", "/Items/Latest")):
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            result = json.loads(body) if status == 200 else []
            items = result if isinstance(result, list) else result["Items"]
            kind = "latest" if route.path.endswith("/Latest") else "browse"
            suffix = "/Items/Latest" if kind == "latest" else "/Items"
            authorized = bool(token and token[1] in self.server.tokens
                              and route.path == f"/Users/{self.server.viewer_id}{suffix}")
            entry = dict(event=kind, library=parent, authorized=authorized, status=status,
                         types=query.get("includeitemtypes"), limit=int(query.get("limit", "0")),
                         ids=[item["Id"] for item in items])
            with self.server.lock:
                self.server.receipt["catalog"].append(entry)
        if self.command in {"POST", "DELETE"} and (route.path.startswith(("/UserFavoriteItems", "/UserPlayedItems"))
                                                  or route.path.endswith("/UserData")):
            with self.server.lock:
                self.server.receipt["writes"].append(dict(method=self.command, status=status))
        return super().reply(status, body, content_type, headers)


def build_fixture(root, admin, base_url):
    clip = root / "source.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=24:d=80",
        "-f", "lavfi", "-i", "anullsrc=channel_layout=stereo:sample_rate=48000", "-shortest", "-threads", "2",
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", str(clip),
    ], check=True)
    for key in LIBRARIES:
        (root / "media" / key).mkdir()
    for key, titles in (("movies", (TARGET, SIBLING)), ("private", (HIDDEN,))):
        for title in titles:
            folder = root / "media" / key / (title + " (2025)")
            folder.mkdir()
            stem = folder / folder.name
            os.link(clip, stem.with_suffix(".mp4"))
            plot = SYNOPSIS if title == TARGET else title
            stem.with_suffix(".nfo").write_text(
                f"<movie><title>{title}</title><year>2025</year><plot>{plot}</plot></movie>\n"
            )
    show = root / "media" / "shows" / (SERIES + " (2025)")
    season = show / "Season 01"
    season.mkdir(parents=True)
    (show / "tvshow.nfo").write_text(f"<tvshow><title>{SERIES}</title><year>2025</year></tvshow>\n")
    episode = season / f"{SERIES} S01E01"
    os.link(clip, episode.with_suffix(".mp4"))
    episode.with_suffix(".nfo").write_text(
        "<episodedetails><title>Lantern Arrival</title><season>1</season>"
        "<episode>1</episode><aired>2025-01-01</aired></episodedetails>\n"
    )
    admin_id = DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    config = admin.request("/System/Configuration")
    config["MinResumeDurationSeconds"] = 0
    admin.request("/System/Configuration", "POST", config)
    for key, (name, kind) in LIBRARIES.items():
        admin.add_library(name, kind, "/media/" + key)
    sources = {view["Name"]: view for view in admin.request(f"/Users/{admin_id}/Views")["Items"]}
    ids = {key: sources[name]["Id"] for key, (name, _) in LIBRARIES.items()}
    password = secrets.token_urlsafe(18)
    ordinary = admin.request("/Users/New", "POST", {"Name": USERNAME, "Password": password})
    policy = ordinary["Policy"]
    policy.update(EnableAllFolders=False, EnabledFolders=[ids[key] for key in ("movies", "shows", "empty")])
    admin.request(f"/Users/{ordinary['Id']}/Policy", "POST", policy)
    viewer = DVR["Jellyfin"](base_url)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": USERNAME, "Pw": password})
    viewer_id = login["User"]["Id"]
    assert viewer_id == ordinary["Id"] and not login["User"]["Policy"]["IsAdministrator"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    authorized_views = {view["Id"] for view in viewer.request(f"/Users/{viewer_id}/Views")["Items"]}
    assert authorized_views == {ids[key] for key in ("movies", "shows", "empty")}
    version = viewer.request("/System/Info/Public")["Version"]
    assert version.startswith("12.4")

    def items(key, kind):
        return viewer.request(f"/Users/{viewer_id}/Items?" + urlencode({
            "ParentId": ids[key], "IncludeItemTypes": kind, "Recursive": "true", "Fields": "Overview,MediaSources",
        }))["Items"]

    def latest(key):
        return viewer.request(f"/Users/{viewer_id}/Items/Latest?" + urlencode({"ParentId": ids[key], "Limit": 18}))

    admin.request("/Library/Refresh", "POST")
    for _ in range(45):
        movies = {item["Name"]: item for item in items("movies", "Movie")}
        shows = {item["Name"]: item for item in items("shows", "Series")}
        if movies.keys() == {TARGET, SIBLING} and shows.keys() == {SERIES} and all(m.get("MediaSources") for m in movies.values()):
            latest_movies = latest("movies")
            latest_shows = latest("shows")
            if {item["Id"] for item in latest_movies} == {item["Id"] for item in movies.values()} and latest_shows:
                break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the exact authorized Latest and browse items.")
    assert latest("empty") == []
    target = movies[TARGET]
    assert target["Overview"] == SYNOPSIS
    user_data = f"/UserItems/{target['Id']}/UserData"
    viewer.request(user_data, "POST", {"PlaybackPositionTicks": TICKS,
                                      "LastPlayedDate": datetime.now(timezone.utc).isoformat()})

    def readback():
        return {"bookmark": viewer.request(user_data)["PlaybackPositionTicks"],
                "siblingBookmark": viewer.request(f"/UserItems/{movies[SIBLING]['Id']}/UserData")["PlaybackPositionTicks"]}

    assert readback() == {"bookmark": TICKS, "siblingBookmark": 0}
    stock = {"viewer": viewer_id, "version": version, "username": USERNAME, "target": target["Id"],
             "source": target["MediaSources"][0]["Id"], "ticks": TICKS, "synopsis": SYNOPSIS,
             "library": {key: {"id": ids[key], "name": LIBRARIES[key][0]} for key in ids},
             "latestMovies": [item["Id"] for item in latest_movies],
             "latestShows": [item["Id"] for item in latest_shows],
             "movieIDs": [item["Id"] for item in movies.values()], "showID": shows[SERIES]["Id"]}
    return stock, password, readback


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-stock-tv-latest-see-all-") as temporary:
        root = Path(temporary)
        for part in ("media", "config", "cache"):
            (root / part).mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-tv-latest-see-all",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password, readback = build_fixture(root, DVR["Jellyfin"](address), address)
            print("Stock Jellyfin verified two authorized populated libraries, one authorized empty library and one restricted library.", flush=True)
            with ThreadingHTTPServer(("127.0.0.1", 0), LatestRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = stock["viewer"]
                relay.lock = Lock()
                relay.released = Event()
                relay.tokens = set()
                relay.receipt = {"catalog": [], "transport": [], "writes": []}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                prefix = "TEST_RUNNER_MOONFIN_TV_LATEST_SEE_ALL_"
                environment = dict(os.environ, **{
                    prefix + "STOCK": json.dumps(stock), prefix + "PASSWORD": password,
                    prefix + "URL": f"http://127.0.0.1:{relay.server_port}", prefix + "KEY": relay.fixture_key,
                })
                try:
                    status = subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                        "-derivedDataPath", str(args.derived_data.resolve()),
                        "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                        "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", "-only-testing:" + HOST, "-only-testing:" + UI,
                    ], env=environment).returncode
                    final = readback()
                    if status == 0:
                        summary = json.loads(subprocess.check_output([
                            "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
                        ]))
                        assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
                        assert final["bookmark"] > TICKS and final["siblingBookmark"] == 0
                finally:
                    relay.shutdown()
                    thread.join()
                    args.receipt.write_text(json.dumps({"stock": stock, "readback": readback(), **relay.receipt}, indent=2) + "\n")
        finally:
            subprocess.check_output(["docker", "stop", container])
    return status


if __name__ == "__main__":
    raise SystemExit(main())
