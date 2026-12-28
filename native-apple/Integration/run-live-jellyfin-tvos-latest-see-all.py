#!/usr/bin/env python3
"""Verify Apple TV's default Latest See All against ordinary stock Jellyfin libraries."""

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
BROWSE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
DVR = BROWSE["DVR"]
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinLatestSeeAllViewer"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinLatestSeeAllOpensTheExactLibrary"
CONTEXT_PLAY_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinLatestMovieContextPlaysOnlyTheExactOriginal"
REMOVE_FAVORITE_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinLatestMovieRemovesOnlyTheExactFavorite"
FAVORITE_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinLatestMovieAddsOnlyTheExactFavorite"
MERGED_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinMergedLatestKeepsFavoriteActionsLocal"
PEER_NAME = "Latest Peer Viewer"
PEER_TICKS = 140_000_000
NEIGHBOR_TICKS = 260_000_000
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
    do_DELETE = BROWSE["LibraryRelay"].exchange

    def catalog_rejection(self, path, query):
        return None

    def request_rejection(self, path, query, body):
        if self.command == self.server.favorite_method and path == self.server.favorite_path:
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            with self.server.lock:
                if self.server.refuse_first and token and token[1] in self.server.tokens:
                    self.server.refuse_first = False
                    return 403
        return super().request_rejection(path, query, body)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
        parent = query.get("parentid")
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        authorized = bool(token and token[1] in self.server.tokens)
        if self.command == "GET" and self.server.context_ids:
            detail = re.fullmatch(r"/Users/([^/]+)/Items/([^/]+)", route.path)
            if detail and detail[2] in self.server.context_ids:
                with self.server.lock:
                    self.server.receipt["contextDetails"].append(dict(
                        item=detail[2], status=status, authorized=authorized and detail[1] == self.server.viewer_id,
                    ))
        target = self.server.favorite_item
        if target:
            detail = self.command == "GET" and route.path.endswith(f"/Items/{target}")
            change = self.command == self.server.favorite_method and route.path == self.server.favorite_path
            if detail or change:
                read_path = f"/Users/{self.server.viewer_id}/Items/{target}"
                event = dict(method=self.command, item=target, status=status,
                             authorized=authorized and (change or route.path == read_path))
                if detail and status == 200:
                    item = json.loads(body)
                    assert item["Id"] == target and item["Type"] == "Movie"
                    user_data = item["UserData"]
                    event.update(favorite=user_data["IsFavorite"], position=user_data["PlaybackPositionTicks"],
                                 played=user_data["Played"])
                with self.server.lock:
                    self.server.receipt["favoriteFlow"].append(event)
            if self.command == "GET" and not parent and route.path.endswith("/Items") and (
                query.get("isfavorite", "").lower() == "true" or "IsFavorite" in query.get("filters", "").split(",")
            ):
                response = json.loads(body) if status == 200 else {}
                match = route.path == f"/Users/{self.server.viewer_id}/Items"
                with self.server.lock:
                    self.server.receipt["favoriteLists"].append(dict(
                        authorized=authorized and match, status=status, ids=[item["Id"] for item in response.get("Items", [])],
                    ))
        if self.command == "GET" and parent and route.path.endswith(("/Items", "/Items/Latest")):
            result = json.loads(body) if status == 200 else []
            items = result if isinstance(result, list) else result["Items"]
            kind = "latest" if route.path.endswith("/Latest") else "browse"
            suffix = "/Items/Latest" if kind == "latest" else "/Items"
            own_catalog = route.path == f"/Users/{self.server.viewer_id}{suffix}"
            entry = dict(event=kind, library=parent, authorized=authorized and own_catalog, status=status,
                         types=query.get("includeitemtypes"), limit=int(query.get("limit", "0")),
                         ids=[item["Id"] for item in items])
            with self.server.lock:
                self.server.receipt["catalog"].append(entry)
        if self.command in {"POST", "DELETE"} and (route.path.startswith(("/UserFavoriteItems", "/UserPlayedItems"))
                                                  or route.path.endswith("/UserData")):
            with self.server.lock:
                self.server.receipt["writes"].append(dict(method=self.command, status=status, authorized=authorized,
                                                          item=route.path.rstrip("/").rsplit("/", 1)[-1]))
        return super().reply(status, body, content_type, headers)


def build_fixture(root, admin, base_url, favorite_mode, context_play=None, merged_peer_favorite=False):
    clip = root / "source.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=24:d=80",
        "-f", "lavfi", "-i", "anullsrc=channel_layout=stereo:sample_rate=48000", "-shortest", "-threads", "2",
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", str(clip),
    ], check=True)
    for key in LIBRARIES:
        (root / "media" / key).mkdir()
    peer_titles = (HIDDEN, TARGET) if favorite_mode else (HIDDEN,)
    for key, titles in (("movies", (TARGET, SIBLING)), ("private", peer_titles)):
        for title in titles:
            folder = root / "media" / key / (title + " (2025)")
            folder.mkdir()
            stem = folder / folder.name
            os.link(clip, stem.with_suffix(".mp4"))
            plot = SYNOPSIS if key == "movies" and title == TARGET else f"{key} {title}"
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
    def create_viewer(username, allowed):
        password = secrets.token_urlsafe(18)
        ordinary = admin.request("/Users/New", "POST", {"Name": username, "Password": password})
        policy = ordinary["Policy"]
        policy.update(EnableAllFolders=False, EnabledFolders=[ids[key] for key in allowed])
        admin.request(f"/Users/{ordinary['Id']}/Policy", "POST", policy)
        client = DVR["Jellyfin"](base_url)
        client.authorization = client.authorization.replace('DeviceId="moonfin-fixture"', f'DeviceId="latest-proof-{username}"')
        login = client.request("/Users/AuthenticateByName", "POST", {"Username": username, "Pw": password})
        user = login["User"]["Id"]
        assert user == ordinary["Id"] and not login["User"]["Policy"]["IsAdministrator"]
        client.authorization += ', Token="' + login["AccessToken"] + '"'
        return client, user, password

    viewer, viewer_id, password = create_viewer(USERNAME, ("movies", "shows", "empty"))
    peer, peer_id, peer_password = create_viewer(PEER_NAME, ("private",)) if favorite_mode else (None, None, None)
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
    bookmark = 0 if context_play == "play" else TICKS
    if bookmark:
        viewer.request(user_data, "POST", {"PlaybackPositionTicks": bookmark,
                                         "LastPlayedDate": datetime.now(timezone.utc).isoformat()})

    stock = {"viewer": viewer_id, "version": version, "username": USERNAME, "target": target["Id"],
             "source": target["MediaSources"][0]["Id"], "ticks": bookmark, "synopsis": SYNOPSIS,
             "library": {key: {"id": ids[key], "name": LIBRARIES[key][0]} for key in ids},
             "latestMovies": [item["Id"] for item in latest_movies],
             "latestShows": [item["Id"] for item in latest_shows],
             "movieIDs": [item["Id"] for item in movies.values()], "showID": shows[SERIES]["Id"]}
    if context_play:
        stock["contextPlay"] = context_play
    sibling_id = movies[SIBLING]["Id"]
    sibling_data = f"/UserItems/{sibling_id}/UserData"
    removes_favorite = favorite_mode in {"remove", "remove-refused"}
    if removes_favorite:
        for item in (target["Id"], sibling_id):
            viewer.request(f"/UserFavoriteItems/{item}", "POST")
        viewer.request(sibling_data, "POST", {"PlaybackPositionTicks": NEIGHBOR_TICKS})
    peer_favorite = favorite_mode != "merged" or merged_peer_favorite
    if favorite_mode:
        for _ in range(35):
            private = {item["Name"]: item for item in peer.request(f"/Users/{peer_id}/Items?" + urlencode({
                "ParentId": ids["private"], "IncludeItemTypes": "Movie", "Recursive": "true",
            }))["Items"]}
            if private.keys() == {TARGET, HIDDEN}:
                break
            time.sleep(1)
        else:
            raise RuntimeError("Stock Jellyfin did not index the independently authorized same-name peer movie.")
        peer_item = private[TARGET]["Id"]
        assert peer_item not in stock["movieIDs"]
        assert {view["Id"] for view in peer.request(f"/Users/{peer_id}/Views")["Items"]} == {ids["private"]}
        peer_data = f"/UserItems/{peer_item}/UserData"
        peer.request(peer_data, "POST", {"PlaybackPositionTicks": PEER_TICKS,
                                         "LastPlayedDate": datetime.now(timezone.utc).isoformat()})
        if peer_favorite:
            peer.request(f"/UserFavoriteItems/{peer_item}", "POST")
        stock["favorite"] = {"mode": favorite_mode, "peerViewer": peer_id, "peerUsername": PEER_NAME,
                             "peerItem": peer_item, "deniedItem": private[HIDDEN]["Id"]}

    def readback():
        actor = viewer.request(user_data)
        sibling = viewer.request(sibling_data)
        state = {"bookmark": actor["PlaybackPositionTicks"], "siblingBookmark": sibling["PlaybackPositionTicks"]}
        if favorite_mode:
            other = peer.request(peer_data)
            state.update(favorite=actor["IsFavorite"], watched=actor["Played"],
                         siblingFavorite=sibling["IsFavorite"], siblingWatched=sibling["Played"], peerBookmark=other["PlaybackPositionTicks"],
                         peerFavorite=other["IsFavorite"], peerWatched=other["Played"])
        return state

    before = readback()
    assert before["bookmark"] == bookmark and before["siblingBookmark"] == (NEIGHBOR_TICKS if removes_favorite else 0)
    if favorite_mode:
        assert before["favorite"] == before["siblingFavorite"] == removes_favorite
        assert not before["watched"] and not before["siblingWatched"]
        assert before["peerFavorite"] == peer_favorite
        assert before["peerBookmark"] == PEER_TICKS and not before["peerWatched"]
    return stock, password, peer_password, readback


@contextmanager
def latest_relay(address, viewer, target, refuses=False, context_ids=(), favorite_method="POST"):
    with ThreadingHTTPServer(("127.0.0.1", 0), LatestRelay) as relay:
        relay.upstream = urlsplit(address)
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.viewer_id = viewer
        relay.lock = Lock()
        relay.released = Event()
        relay.tokens = set()
        relay.favorite_item = target
        relay.favorite_path = f"/UserFavoriteItems/{target}" if target else None
        relay.refuse_first = refuses
        relay.favorite_method = favorite_method
        relay.context_ids = set(context_ids)
        relay.receipt = {key: [] for key in ("catalog", "transport", "writes", "favoriteFlow", "favoriteLists", "contextDetails")}
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        try:
            yield relay
        finally:
            relay.shutdown()
            thread.join()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--favorite", choices=("accept", "refused", "remove", "remove-refused", "merged"),
                      help="Verify exact local Favorite changes or their owning-source boundary.")
    parser.add_argument("--merged-peer-favorite", action="store_true",
                        help="Keep the linked peer's same-name Movie favorite in the merged boundary fixture.")
    mode.add_argument("--context-play", choices=("resume", "play"),
                      help="Verify the explicit native Latest Movie playback action on this exact local movie.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.merged_peer_favorite and args.favorite != "merged":
        parser.error("--merged-peer-favorite requires --favorite merged.")
    removes_favorite = args.favorite in {"remove", "remove-refused"}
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
            favorite_mode = args.favorite or ("context-play" if args.context_play else None)
            stock, password, peer_password, readback = build_fixture(
                root, DVR["Jellyfin"](address), address, favorite_mode, context_play=args.context_play,
                merged_peer_favorite=args.merged_peer_favorite,
            )
            print("Stock Jellyfin verified the authorized Latest libraries and the restricted library.", flush=True)
            with ExitStack() as stack:
                actor_target = stock["target"] if args.favorite else None
                tracked_ids = ([*stock["movieIDs"], stock["favorite"]["peerItem"], stock["favorite"]["deniedItem"]]
                               if args.context_play or removes_favorite else [])
                relay = stack.enter_context(latest_relay(address, stock["viewer"], actor_target,
                                                         args.favorite in {"refused", "remove-refused"}, context_ids=tracked_ids,
                                                         favorite_method="DELETE" if removes_favorite else "POST"))
                peer = (stack.enter_context(latest_relay(address, stock["favorite"]["peerViewer"], stock["favorite"]["peerItem"],
                                                        context_ids=tracked_ids)) if favorite_mode else None)
                prefix = "TEST_RUNNER_MOONFIN_TV_LATEST_SEE_ALL_"
                environment = dict(os.environ, **{
                    prefix + "STOCK": json.dumps(stock), prefix + "PASSWORD": password,
                    prefix + "URL": f"http://127.0.0.1:{relay.server_port}", prefix + "KEY": relay.fixture_key,
                })
                if peer:
                    environment.update({prefix + "PEER_PASSWORD": peer_password, prefix + "PEER_KEY": peer.fixture_key,
                                        prefix + "PEER_URL": f"http://127.0.0.1:{peer.server_port}"})
                ui = (CONTEXT_PLAY_UI if args.context_play else MERGED_UI if args.favorite == "merged"
                      else REMOVE_FAVORITE_UI if removes_favorite else FAVORITE_UI if args.favorite else UI)
                try:
                    status = subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                        "-derivedDataPath", str(args.derived_data.resolve()),
                        "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                        "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", "-only-testing:" + HOST, "-only-testing:" + ui,
                    ], env=environment).returncode
                    final = readback()
                    if status == 0:
                        summary = json.loads(subprocess.check_output([
                            "xcrun", "xcresulttool", "get", "test-results", "summary",
                            "--path", str(args.result_bundle.resolve()),
                        ]))
                        assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
                        assert final["siblingBookmark"] == (NEIGHBOR_TICKS if removes_favorite else 0)
                        if args.favorite == "merged":
                            assert final["bookmark"] == TICKS and not final["favorite"]
                            assert final["peerFavorite"] == args.merged_peer_favorite
                            assert not relay.receipt["writes"] and not relay.receipt["transport"]
                        else:
                            assert final["bookmark"] > stock["ticks"]
                            if args.context_play:
                                assert not final["favorite"] and not final["watched"] and final["peerFavorite"]
                                assert not relay.receipt["writes"] and not peer.receipt["contextDetails"]
                            if args.favorite:
                                assert final["favorite"] != removes_favorite and final["peerFavorite"] and not final["watched"]
                        if peer:
                            assert final["siblingFavorite"] == removes_favorite and not final["siblingWatched"]
                            assert final["peerBookmark"] == PEER_TICKS and not final["peerWatched"]
                            assert not peer.receipt["writes"] and not peer.receipt["transport"]
                finally:
                    output = {"stock": stock, "readback": readback(), **relay.receipt}
                    if peer:
                        output["peer"] = peer.receipt
                    args.receipt.write_text(json.dumps(output, indent=2) + "\n")
        finally:
            subprocess.check_output(["docker", "stop", container])
    return status


if __name__ == "__main__":
    raise SystemExit(main())
