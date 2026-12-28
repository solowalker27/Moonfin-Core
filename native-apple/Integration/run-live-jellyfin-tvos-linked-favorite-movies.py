#!/usr/bin/env python3
"""Verify Apple TV linked Favorite Movies, Series or Episodes against two stock Jellyfin servers."""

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
MOVIE_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinLinkedFavoriteMoviesPageAndOpenThroughTheirOwner"
SERIES_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinLinkedFavoriteSeriesOpenTheirOwnSeasonAndEpisode"
EPISODE_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinLinkedFavoriteEpisodesOpenTheirOwnDetails"
LABEL = "stock-tv-linked-favorite-movies"
MOVIES = 21
TARGET_INDEX = 6


def favorite_title(role, index, kind):
    number = 2 * index + (role == "linked")
    media = "Film" if kind == "Movie" else kind
    return f"Favorite {media} {number:02}"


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
        hierarchy = re.fullmatch(r"/Shows/([^/]+)/(Seasons|Episodes)", route.path)
        if self.command == "GET" and hierarchy:
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            response = json.loads(body) if status == 200 else {}
            with self.server.lock:
                self.server.receipt["hierarchy"].append({
                    "series": hierarchy[1], "event": hierarchy[2], "season": query.get("seasonid"),
                    "status": status, "authorized": bool(token and token[1] in self.server.tokens
                                                         and query.get("userid") == self.server.viewer_id),
                    "ids": [item["Id"] for item in response.get("Items", [])],
                })
        return super().reply(status, body, content_type, headers)


def seed(role, address, kind):
    jellyfin = PAGING["DVR"]["Jellyfin"]
    admin = jellyfin(address)
    admin_id = PAGING["DVR"]["initialize_server"](admin, secrets.token_urlsafe(18))
    name = f"{role.title()} Favorites Server"
    username = f"{role.title()} Movie Viewer"
    config = admin.request("/System/Configuration")
    config.update(ServerName=name, MinResumeDurationSeconds=0)
    admin.request("/System/Configuration", "POST", config)
    admin.add_library("Fixture Movies", "movies", "/media/movies")
    if kind != "Movie":
        admin.add_library("Fixture Shows", "tvshows", "/media/shows")
    libraries = admin.request(f"/Users/{admin_id}/Views")["Items"]
    library_ids = [library["Id"] for library in libraries]
    password = secrets.token_urlsafe(18)
    ordinary = admin.request("/Users/New", "POST", {"Name": username, "Password": password})
    policy = ordinary["Policy"]
    policy.update(EnableAllFolders=False, EnabledFolders=library_ids)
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
    titles = {favorite_title(role, index, kind) for index in range(MOVIES + 1)}
    for _ in range(45):
        catalog = list_items(IncludeItemTypes=kind, Limit=80)
        indexed = {entry["Name"]: entry["Id"] for entry in catalog if kind != "Episode" or entry["Name"] in titles}
        if titles == indexed.keys():
            break
        time.sleep(1)
    else:
        raise RuntimeError(f"The disposable ordinary catalog did not index the exact generated {kind} items.")
    favorites = [indexed[favorite_title(role, index, kind)] for index in reversed(range(MOVIES))]
    for item in favorites:
        viewer.request(f"/UserFavoriteItems/{item}", "POST")
    target = indexed[favorite_title(role, TARGET_INDEX, kind)]
    playback_item = target
    synopsis = f"Exact {role} favorite {kind.lower()} at index {TARGET_INDEX}."
    hierarchy = None
    movie_sibling = None
    series_sibling = None
    if kind != "Movie":
        movie, = list_items(IncludeItemTypes="Movie")
        movie_sibling = movie["Id"]
        viewer.request(f"/UserFavoriteItems/{movie_sibling}", "POST")
    if kind == "Series":
        seasons = viewer.request(f"/Shows/{target}/Seasons?" + urlencode({"UserId": viewer_id}))["Items"]
        season, = seasons
        episodes = viewer.request(f"/Shows/{target}/Episodes?" +
                                  urlencode({"UserId": viewer_id, "SeasonId": season["Id"], "Fields": "Overview"}))["Items"]
        assert [episode["IndexNumber"] for episode in episodes] == [1, 2]
        first, selected = episodes
        assert selected["Overview"] == f"Exact {role} episode synopsis at index {TARGET_INDEX}."
        playback_item = selected["Id"]
        hierarchy = {"season": season["Id"], "first": first["Id"], "episode": playback_item,
                     "synopsis": selected["Overview"]}
    if kind == "Episode":
        parent = viewer.request(f"/Users/{viewer_id}/Items/{target}")["SeriesId"]
        series_sibling = next(entry["Id"] for entry in list_items(IncludeItemTypes="Series") if entry["Id"] != parent)
        viewer.request(f"/UserFavoriteItems/{series_sibling}", "POST")
    ticks = 360_000_000 if role == "primary" else 480_000_000
    viewer.request(f"/UserItems/{playback_item}/UserData", "POST", {
        "PlaybackPositionTicks": ticks, "LastPlayedDate": datetime.now(timezone.utc).isoformat(),
    })
    detail = viewer.request(f"/Users/{viewer_id}/Items/{target}")
    playable = viewer.request(f"/Users/{viewer_id}/Items/{playback_item}?Fields=MediaSources")
    source, = playable["MediaSources"]
    assert playable["UserData"]["PlaybackPositionTicks"] == ticks
    assert detail["Overview"] == synopsis
    favorites_data = list_items(IncludeItemTypes=kind, Filters="IsFavorite", SortBy="SortName",
                                SortOrder="Descending", Limit=60)
    assert [entry["Id"] for entry in favorites_data] == favorites
    video, = [stream for stream in source["MediaStreams"] if stream["Type"] == "Video"]
    profile = {
        "server": name, "viewer": viewer_id, "username": username, "version": version["Version"],
        "favorites": [{"id": item["Id"], "name": item["Name"]} for item in favorites_data],
        "ordinaryFavorites": [entry["Id"] for entry in list_items(Filters="IsFavorite", Limit=60)],
        "excluded": indexed[favorite_title(role, MOVIES, kind)], "libraries": library_ids,
        "target": target, "synopsis": detail["Overview"], "ticks": ticks, "source": source["Id"],
        "hierarchy": hierarchy, "movieSibling": movie_sibling, "seriesSibling": series_sibling,
        "episodeSeries": detail.get("SeriesId"), "sourceWidth": video["Width"],
    }

    def readback():
        existing = list_items(IncludeItemTypes=kind, Filters="IsFavorite", SortBy="SortName",
                              SortOrder="Descending", Limit=60)
        assert [entry["Id"] for entry in existing] == favorites
        if movie_sibling is not None:
            movies = list_items(IncludeItemTypes="Movie", Filters="IsFavorite")
            assert [movie["Id"] for movie in movies] == [movie_sibling]
        if series_sibling is not None:
            shows = list_items(IncludeItemTypes="Series", Filters="IsFavorite")
            assert [show["Id"] for show in shows] == [series_sibling]
        data = viewer.request(f"/UserItems/{playback_item}/UserData")
        excluded = viewer.request(f"/UserItems/{profile['excluded']}/UserData")
        assert not data["Played"] and not excluded["IsFavorite"] and excluded["PlaybackPositionTicks"] == 0
        return {"bookmark": data["PlaybackPositionTicks"], "favoritesRetained": True, "excludedUnchanged": True}

    return profile, password, readback


@contextmanager
def fixture(root, role, key, kind):
    for part in ("media", "config", "cache"):
        (root / part).mkdir(parents=True)
    if kind != "Movie":
        PAGING["make_media"](root, 1, MOVIES + 1, False)
        for index in range(MOVIES + 1):
            directory = root / "media" / "shows" / f"Paging Next Up Series {index:02} (2025)"
            (directory / "tvshow.nfo").write_text(f"<tvshow><title>{favorite_title(role, index, 'Series')}</title>"
                                                  f"<year>2025</year><plot>Exact {role} favorite series at index {index}.</plot></tvshow>\n")
            episode, = directory.glob("Season 01/*S01E02.nfo")
            title = favorite_title(role, index, kind) if kind == "Episode" else f"{role.title()} Episode {index:02}"
            synopsis = (f"Exact {role} favorite episode at index {index}." if kind == "Episode"
                        else f"Exact {role} episode synopsis at index {index}.")
            episode.write_text(f"<episodedetails><title>{title}</title><season>1</season>"
                               f"<episode>2</episode><aired>2025-01-02</aired><plot>{synopsis}</plot></episodedetails>\n")
            if kind == "Episode" and role == "linked" and index == TARGET_INDEX:
                original = episode.with_suffix(".mp4")
                original.unlink()
                subprocess.run([
                    "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
                    "color=c=royalblue:s=192x108:r=12:d=90", "-f", "lavfi", "-i",
                    "anullsrc=channel_layout=stereo:sample_rate=48000", "-shortest", "-threads", "2",
                    "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", str(original),
                ], check=True)
    else:
        PAGING["make_media"](root, MOVIES + 1, 0, False)
        for index in range(MOVIES + 1):
            directory = root / "media" / "movies" / f"Paging Resume Movie {index:02} (2025)"
            nfo, = directory.glob("*.nfo")
            nfo.write_text(f"<movie><title>{favorite_title(role, index, kind)}</title><year>2025</year>"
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
        profile, password, readback = seed(role, upstream, kind)
        with ThreadingHTTPServer(("127.0.0.1", 0), FavoritesRelay) as relay:
            relay.upstream = urlsplit(upstream)
            relay.fixture_key = key
            relay.viewer_id = profile["viewer"]
            relay.tokens = set()
            relay.lock = Lock()
            relay.receipt = {kind: [] for kind in ("favorites", "transport", "edl", "details", "hierarchy", "shelves", "writes")}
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
    parser.add_argument("--kind", choices=("movie", "series", "episode"), default="movie")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    kind, test = {"movie": ("Movie", MOVIE_UI), "series": ("Series", SERIES_UI),
                  "episode": ("Episode", EPISODE_UI)}[args.kind]
    with TemporaryDirectory(prefix="moonfin-stock-tv-linked-favorites-") as temporary, ExitStack() as stack:
        key = secrets.token_urlsafe(24)
        roles = {role: stack.enter_context(fixture(Path(temporary) / role, role, key, kind)) for role in ("primary", "linked")}
        stock = {role: values[1] for role, values in roles.items()}
        assert stock["primary"]["viewer"] != stock["linked"]["viewer"]
        assert stock["primary"]["target"] == stock["linked"]["target"]
        assert [item["id"] for item in stock["primary"]["favorites"]] == [item["id"] for item in stock["linked"]["favorites"]]
        if kind == "Series":
            assert stock["primary"]["hierarchy"]["season"] == stock["linked"]["hierarchy"]["season"]
            assert stock["primary"]["hierarchy"]["episode"] == stock["linked"]["hierarchy"]["episode"]
        if kind == "Episode":
            assert stock["primary"]["sourceWidth"] == 160 and stock["linked"]["sourceWidth"] == 192
            assert stock["primary"]["episodeSeries"] == stock["linked"]["episodeSeries"]
            assert all(len(profile["ordinaryFavorites"]) == MOVIES + 2 for profile in stock.values())
        environment = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_TV_LINKED_FAVORITES_CASE": args.case,
            "TEST_RUNNER_MOONFIN_TV_LINKED_FAVORITES_KIND": kind,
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
                "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", "-only-testing:" + HOST, "-only-testing:" + test,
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
