#!/usr/bin/env python3
"""Run local Movie or Episode Search playlist checks against disposable Jellyfin."""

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
BROWSE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
DVR = BROWSE["DVR"]
TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
        "testStockJellyfinIPhoneSearchMovieAddsOnlyToTheConfirmedPrivatePlaylist")
EPISODE_UI = ("MoonfinNativeUITests/PlaybackInformationUITests/"
              "testStockJellyfinIPhoneSearchEpisodeAddsOnlyTheSelectedLeafToThePrivatePlaylist")
TV_UI = ("MoonfinNativeTVUITests/MoonfinUITests/"
         "testStockJellyfinAppleTVSearchMovieAddsOnlyToTheConfirmedPrivatePlaylist")
TV_EPISODE_UI = ("MoonfinNativeTVUITests/MoonfinUITests/"
                 "testStockJellyfinAppleTVSearchEpisodeAddsOnlyTheFocusedLeafToThePrivatePlaylist")
TV_SEED = ("MoonfinNativeTVTests/JellyfinTVSearchFixtureTests/"
           "testSeedStockJellyfinSearchCategoriesViewer")


def arrange_episode_choices(root, administrator, viewer, viewer_id):
    episode_fixture = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-search-tv-titles.py"))
    episode_fixture["create_series_library"](root, administrator)
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Episode"})
    titles = ("Cobalt Playhead", "Cobalt Cold", "Sibling Clock")
    for _ in range(50):
        items = viewer.request(f"/Users/{viewer_id}/Items?{query}")["Items"]
        episodes = {item["Name"]: item for item in items}
        if all(title in episodes for title in titles):
            target, sibling, outside = (episodes[title] for title in titles)
            parent_id = target["SeriesId"]
            parent = viewer.request(f"/Users/{viewer_id}/Items/{parent_id}")
            assert parent["Id"] == parent_id and parent["Type"] == "Series"
            assert all(item["Type"] == "Episode" and item["SeriesId"] == parent_id for item in (target, sibling, outside))
            viewer.request(f"/UserItems/{target['Id']}/UserData", "POST", {"PlaybackPositionTicks": 180_000_000})
            return dict(RESUME=target["Id"], FRESH=sibling["Id"], DECOY=outside["Id"], OWNED="", OTHER="",
                        EPISODE_PARENT=parent_id)
        time.sleep(1)
    raise RuntimeError("Stock Jellyfin did not index the exact searchable playlist Episodes.")


def prepare(root, address, *, search_person, episode):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    configuration = admin.request("/System/Configuration")
    configuration["MinResumeDurationSeconds"] = 0
    admin.request("/System/Configuration", "POST", configuration)

    username = "movie-playlist-viewer-" + secrets.token_hex(4)
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": username, "Password": password})
    viewer = DVR["Jellyfin"](address)
    viewer.authorization = viewer.authorization.replace('DeviceId="moonfin-fixture"', 'DeviceId="stock-search-playlist-viewer"')
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": username, "Pw": password})
    assert not login["User"]["Policy"]["IsAdministrator"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    viewer_id = login["User"]["Id"]

    movies = (arrange_episode_choices(root, admin, viewer, viewer_id) if episode
              else BROWSE["arrange_library_card_play"](root, admin, viewer, viewer_id, search_person=search_person))
    lists, initial, snapshot = BROWSE["arrange_library_card_playlists"](address, admin, viewer, viewer_id, movies)
    changing = "/Playlists/" + lists["OTHER_PLAYLIST"]

    def set_visibility(open_access):
        owners = viewer.request(changing + "/Users")
        viewer.request(changing, "POST", {
            "Name": "Afternoon Features", "Ids": initial["other"], "Users": owners,
            "OpenAccess": open_access, "IsPublic": open_access,
        })
        updated = viewer.request(changing)
        assert updated.get("OpenAccess", updated.get("IsPublic")) is open_access
        assert snapshot()["other"] == initial["other"]

    # Verify the fixture can revoke private eligibility on stock before the application opens the picker.
    set_visibility(True)
    set_visibility(False)
    return admin, (viewer_id, username, password), movies, lists, initial, snapshot, set_visibility


class SearchPlaylistRelay(BROWSE["SearchMoviePlaybackRelay"], BROWSE["TVLibraryCardPlaylistRelay"]):
    def do_POST(self):
        if self.path != "/fixture/change-playlist":
            return self.exchange()
        server = self.server
        if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
            return self.reply(404)
        with server.lock:
            if server.receipt["changedStock"]:
                return self.reply(409)
            server.set_visibility(True)
            server.receipt["changedStock"] = True
            body = json.dumps(server.receipt).encode()
        return self.reply(200, body)


def verify(receipt, movies, lists):
    assert receipt["changedStock"] and not receipt["transport"] and receipt["wrongViewer"] == 0
    initial = receipt["initialMembership"]
    expected = {**initial, "selected": [*initial["selected"], movies["RESUME"]]}
    assert receipt["finalMembership"] == expected
    (write,) = receipt["writes"]
    path = "/Playlists/" + lists["PLAYLIST"] + "/Items"
    assert write["method"] == "POST" and write["path"] == path
    assert write["item"] == movies["RESUME"] and write["authorized"] and 200 <= write["status"] < 300
    assert write["readback"] == expected
    assert [read["authorized"] and read["status"] == 200
            for read in receipt["playlistReads"] if read["path"] == path] == [True, True]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Dedicated simulator identifier.")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--episode", action="store_true", help="Only verify the Episode playlist workflow.")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a fresh result bundle.")
    title_type = "episode" if args.episode else "movie"
    with TemporaryDirectory(prefix=f"moonfin-live-{args.platform}-search-{title_type}-playlist-",
                            dir=args.receipt.resolve().parent) as temporary:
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
            admin, (owner, user, password), movies, lists, initial, snapshot, set_visibility = prepare(
                root, address, search_person=args.platform == "tvos", episode=args.episode)
            print("Stock Jellyfin " + admin.request("/System/Info/Public")["Version"], flush=True)
            with ThreadingHTTPServer(("127.0.0.1", 0), SearchPlaylistRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = owner
                relay.owned, relay.other = movies["OWNED"], movies["OTHER"]
                relay.lock = Lock()
                relay.released = Event()
                relay.released.set()
                relay.tokens = set()
                relay.movie_ids = {movies[key] for key in ("FRESH", "RESUME", "DECOY")}
                if args.episode:
                    relay.movie_ids.add(movies["EPISODE_PARENT"])
                relay.playlist_readback = snapshot
                relay.set_visibility = set_visibility
                relay.receipt = dict(initialMembership=initial, pages=[], heldPages=0, outsidePages=0, serverSearches=0,
                                     wrongViewer=0, details=[], lists=[], playlistReads=[], writes=[], transport=[],
                                     changedStock=False)
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                prefix = "TEST_RUNNER_MOONFIN_SEARCH_MOVIE_PLAYLIST_"
                values = {"URL": f"http://127.0.0.1:{relay.server_port}", "KEY": relay.fixture_key, "USER": user,
                          "PASSWORD": password, "TARGET": movies["RESUME"], "ADJACENT": movies["FRESH"], **lists}
                env = dict(os.environ, **{prefix + key: value for key, value in values.items()})
                if args.episode:
                    env.update({prefix + "MODE": "episode",
                                "TEST_RUNNER_MOONFIN_SEARCH_PLAYLIST_EPISODE_PARENT": movies["EPISODE_PARENT"]})
                if args.platform == "tvos":
                    scheme, tests = "MoonfinNativeTV", (TV_SEED, TV_EPISODE_UI if args.episode else TV_UI)
                    env.update({
                        prefix + "OUTSIDE": movies["DECOY"],
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_URL": values["URL"],
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_USERNAME": user,
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_PASSWORD": password,
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_VIEWER": owner,
                    })
                else:
                    scheme, tests = "MoonfinNative", (EPISODE_UI if args.episode else TEST,)
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                        "-derivedDataPath", str(args.derived_data.resolve()), "-jobs", "3", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", "-destination", "id=" + args.device, "-parallel-testing-enabled", "NO",
                        *("-only-testing:" + test for test in tests), "-resultBundlePath", str(args.result_bundle.resolve()),
                    ], check=True, env=env)
                    summary = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
                    ]))
                    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
                finally:
                    relay.shutdown()
                    thread.join()
                    relay.receipt["finalMembership"] = snapshot()
                    args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
                verify(relay.receipt, movies, lists)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
