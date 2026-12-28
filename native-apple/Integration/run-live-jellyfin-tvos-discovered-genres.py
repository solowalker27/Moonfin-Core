#!/usr/bin/env python3
"""Verify Apple TV discovered Genre shelves with restricted stock Jellyfin viewers."""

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
from threading import Lock, Thread
import time
from urllib.parse import urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
PAGING = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-hidden-paging.py"))
MERGED = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-merged-home.py"))
DVR = PAGING["DVR"]
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinGenreShelfViewers"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinDiscoversOnlyItsAuthorizedGenreShelves"
SORT_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinGenreShelfSortPreservesScopeAndExactPlayback"
PRIMARY = "Genre Shelf Viewer"
PEER = "Genre Shelf Peer"
HARBOR = "Harbor Fiction"
SUMMIT = "Summit Fiction"
PRIVATE = "Quarry Fiction"
TARGET = "Paging Resume Movie 01"
MANUAL = "Paging Resume Movie 00"
DENIED = "Paging Resume Movie 02"
BOOKMARK = 320_000_000
LIBRARIES = {"movies": "Genre Movies", "manual": "Genre Manual Movies", "private": "Genre Restricted Movies",
             "shows": "Genre Shows"}


class GenreRelay(MERGED["MergedRelay"]):
    def reply(self, status, body=b"", content_type="application/json", headers=None):
        if status == 200 and urlsplit(self.path).path == "/Users/AuthenticateByName":
            login = json.loads(body)
            with self.server.lock:
                self.server.viewer_tokens[login["AccessToken"]] = login["User"]["Id"]
        return super().reply(status, body, content_type, headers)

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        catalog = self.command == "GET" and path == "/Genres"
        members = self.command == "GET" and query.get("genreids") is not None
        if not (catalog or members):
            return
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            user = self.server.viewer_tokens.get(token[1]) if token else None
            scope = query.get("userid") if catalog else path.removeprefix("/Users/").removesuffix("/Items")
            self.server.receipt["genres"].append({
                "event": "catalog" if catalog else "members", "status": status,
                "authorized": user is not None and scope == user, "primary": user == self.server.viewer_id,
                "genre": query.get("genreids"), "parent": query.get("parentid"),
                "types": query.get("includeitemtypes"), "excluded": query.get("excludeitemtypes"),
                "recursive": query.get("recursive"), "sort": query.get("sortby"), "direction": query.get("sortorder"),
                "fields": query.get("fields"), "limit": int(query.get("limit", "0")),
                "start": int(query.get("startindex", "0")),
            })


SORT_MOVIES = {"Paging Resume Movie 03": "manual", "Paging Resume Movie 04": "movies"}
SORT_DATES = {MANUAL: "2021-02-01T12:00:00Z", TARGET: "2023-02-01T12:00:00Z",
              "Paging Resume Movie 03": "2020-02-01T12:00:00Z", "Paging Resume Movie 04": "2022-02-01T12:00:00Z"}


def make_media(root, sorting=False):
    PAGING["make_media"](root, 5 if sorting else 3, 1, False)
    destinations = {MANUAL: "manual", TARGET: "movies", DENIED: "private"}
    if sorting:
        destinations.update(SORT_MOVIES)
    for title, destination in destinations.items():
        folder = root / "media/movies" / f"{title} (2025)"
        genre_data = f"<genre>{HARBOR}</genre>"
        if destination == "private":
            genre_data += f"<genre>{PRIVATE}</genre>"
        nfo, = folder.glob("*.nfo")
        nfo.write_text(nfo.read_text().replace("</movie>", genre_data + "</movie>"))
        if destination != "movies":
            target_directory = root / "media" / destination
            target_directory.mkdir(exist_ok=True)
            folder.rename(target_directory / folder.name)
    nfo, = (root / "media/shows").glob("*/tvshow.nfo")
    nfo.write_text(nfo.read_text().replace("</tvshow>", f"<genre>{SUMMIT}</genre></tvshow>"))


def query_items(client, user, **options):
    return client.request(f"/Users/{user}/Items?" + urlencode({"Recursive": "true", **options}))["Items"]


def query_genres(client, user, types):
    return client.request("/Genres?" + urlencode({
        "UserId": user, "Recursive": "true", "SortBy": "SortName", "SortOrder": "Ascending",
        "IncludeItemTypes": types, "StartIndex": 0, "Limit": 250, "Fields": "ItemCounts",
    }))["Items"]


def seed(address, sorting=False):
    admin = DVR["Jellyfin"](address)
    administrator = DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    assert version.startswith("12.4"), version
    config = admin.request("/System/Configuration")
    config["MinResumeDurationSeconds"] = 0
    admin.request("/System/Configuration", "POST", config)
    for folder, name in LIBRARIES.items():
        admin.add_library(name, "tvshows" if folder == "shows" else "movies", f"/media/{folder}")
    names = {item["Name"]: item["Id"] for item in admin.request(f"/Users/{administrator}/Views")["Items"]}
    libraries = {folder: names[name] for folder, name in LIBRARIES.items()}

    def sign_in(name, folders):
        password = secrets.token_urlsafe(18)
        profile = admin.request("/Users/New", "POST", {"Name": name, "Password": password})
        policy = profile["Policy"]
        policy.update(EnableAllFolders=False, EnabledFolders=[libraries[folder] for folder in folders])
        admin.request(f"/Users/{profile['Id']}/Policy", "POST", policy)
        client = DVR["Jellyfin"](address)
        login = client.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
        assert not login["User"]["Policy"]["IsAdministrator"]
        client.authorization += ', Token="' + login["AccessToken"] + '"'
        return client, profile["Id"], password

    viewer, user, password = sign_in(PRIMARY, ("movies", "manual", "shows"))
    peer_folders = ("movies", "manual", "shows") if sorting else ("private", "shows")
    peer, peer_user, peer_password = sign_in(PEER, peer_folders)
    expected_movies = set(SORT_DATES) if sorting else {TARGET, MANUAL}
    expected_peer_genres = {HARBOR, SUMMIT} if sorting else {HARBOR, SUMMIT, PRIVATE}
    admin.request("/Library/Refresh", "POST")
    for _ in range(55):
        by_title = {item["Name"]: item for item in query_items(viewer, user, IncludeItemTypes="Movie,Series,Episode")}
        peer_items = {item["Name"]: item for item in query_items(peer, peer_user, IncludeItemTypes="Movie,Series")}
        active_genres = {item["Name"]: item["Id"] for item in query_genres(viewer, user, "Movie,Series")}
        peer_genres = {item["Name"]: item["Id"] for item in query_genres(peer, peer_user, "Movie,Series")}
        expected_peer_movies = expected_movies if sorting else {DENIED}
        if expected_movies | {"Paging Next Up Episode 00"} <= by_title.keys() \
                and expected_peer_movies <= peer_items.keys() \
                and set(active_genres) == {HARBOR, SUMMIT} and set(peer_genres) == expected_peer_genres:
            break
        time.sleep(1)
    else:
        raise RuntimeError(f"Stock indexing did not match the authored primary and peer genres: {active_genres}, {peer_genres}")
    assert DENIED not in by_title
    assert (DENIED not in peer_items) if sorting else (TARGET not in peer_items)
    assert {genre["Name"] for genre in query_genres(viewer, user, "Movie")} == {HARBOR}
    assert {genre["Name"] for genre in query_genres(viewer, user, "Series")} == {SUMMIT}
    genre = active_genres[HARBOR]
    assert {item["Name"] for item in query_items(viewer, user, GenreIds=genre, IncludeItemTypes="Movie,Series")} == expected_movies
    manual_titles = [MANUAL, "Paging Resume Movie 03"] if sorting else [MANUAL]
    assert [item["Name"] for item in query_items(viewer, user, GenreIds=genre, ParentId=libraries["manual"],
                                               IncludeItemTypes="Movie", SortBy="SortName")] == manual_titles
    if sorting:
        for title, date in SORT_DATES.items():
            identifier = by_title[title]["Id"]
            metadata = admin.request(f"/Items/{identifier}")
            metadata.update(DateCreated=date, LockData=True)
            admin.request(f"/Items/{identifier}", "POST", metadata)
        for client, viewer_id in ((viewer, user), (peer, peer_user)):
            assert {item["Name"] for item in query_items(
                client, viewer_id, GenreIds=genre, IncludeItemTypes="Movie,Series", ExcludeItemTypes="Episode"
            )} == expected_movies
    target_id = by_title[TARGET]["Id"]
    viewer.request(f"/UserItems/{target_id}/UserData", "POST", {
        "PlaybackPositionTicks": BOOKMARK, "LastPlayedDate": datetime.now(timezone.utc).isoformat(),
    })
    detail = viewer.request(f"/Users/{user}/Items/{target_id}")
    source, = detail["MediaSources"]
    stock = {
        "version": version, "viewer": user, "peer": peer_user, "username": PRIMARY, "peerName": PEER,
        "genre": genre, "name": HARBOR, "seriesGenre": SUMMIT, "restrictedGenre": PRIVATE,
        "manualLibrary": libraries["manual"], "manualMovie": by_title[MANUAL]["Id"], "movie": target_id,
        "synopsis": detail["Overview"], "source": source["Id"], "ticks": BOOKMARK,
        "anchorID": by_title["Paging Next Up Series 00"]["Id"], "shows": libraries["shows"],
        "hiddenLibraries": [library for folder, library in libraries.items() if folder != "shows"],
    }

    if sorting:
        expected = {
            "nameAscending": sorted(expected_movies),
            "addedAscending": sorted(SORT_DATES, key=SORT_DATES.get),
            "addedDescending": sorted(SORT_DATES, key=SORT_DATES.get, reverse=True),
        }
        choices = {"nameAscending": ("SortName", "Ascending"),
                   "addedAscending": ("DateCreated,SortName", "Ascending"),
                   "addedDescending": ("DateCreated,SortName", "Descending")}
        for key, (field, direction) in choices.items():
            for client, viewer_id in ((viewer, user), (peer, peer_user)):
                names = [item["Name"] for item in query_items(
                    client, viewer_id, GenreIds=genre, IncludeItemTypes="Movie,Series", ExcludeItemTypes="Episode",
                    SortBy=field, SortOrder=direction, StartIndex=0, Limit=15,
                )]
                assert names == expected[key], (field, direction, names, expected[key])
        stock["orders"] = {key: [by_title[title]["Id"] for title in titles] for key, titles in expected.items()}
        stock["manualOrder"] = [by_title[title]["Id"] for title in manual_titles]
        stock["deniedItem"] = admin.request(f"/Users/{administrator}/Items?" + urlencode({
            "ParentId": libraries["private"], "IncludeItemTypes": "Movie", "Recursive": "true",
        }))["Items"][0]["Id"]

    def verify():
        data = viewer.request(f"/UserItems/{target_id}/UserData")
        manual = viewer.request(f"/UserItems/{stock['manualMovie']}/UserData")
        peer_item = peer_items[TARGET if sorting else DENIED]["Id"]
        other = peer.request(f"/UserItems/{peer_item}/UserData")
        assert not manual["Played"] and manual["PlaybackPositionTicks"] == 0
        assert not other["Played"] and other["PlaybackPositionTicks"] == 0
        if sorting:
            untouched = [viewer.request(f"/UserItems/{by_title[title]['Id']}/UserData")
                         for title in expected_movies - {TARGET}]
            assert all(not entry["Played"] and entry["PlaybackPositionTicks"] == 0 for entry in untouched)
        assert data["PlaybackPositionTicks"] > BOOKMARK and not data["Played"]
        return {"storedTicks": data["PlaybackPositionTicks"], "manualUntouched": True, "peerUntouched": True}

    return stock, password, peer_password, verify


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated Apple TV simulator ID.")
    parser.add_argument("--sort", action="store_true", help="Verify Genre Row sorting for two ordinary viewers.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-stock-tv-discovered-genres-") as temporary:
        root = Path(temporary)
        for part in ("media", "config", "cache"):
            (root / part).mkdir()
        make_media(root, args.sort)
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-tv-discovered-genres",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password, peer_password, verify = seed(address, args.sort)
            with ThreadingHTTPServer(("127.0.0.1", 0), GenreRelay) as relay:
                relay.upstream, relay.fixture_key = urlsplit(address), secrets.token_urlsafe(24)
                relay.viewer_id, relay.tokens, relay.viewer_tokens = stock["viewer"], set(), {}
                relay.lock = Lock()
                relay.receipt = {kind: [] for kind in ("genres", "transport", "edl", "details", "shelves", "writes")}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                values = {
                    "URL": f"http://127.0.0.1:{relay.server_port}", "KEY": relay.fixture_key,
                    "PASSWORD": password, "PEER_PASSWORD": peer_password, "STOCK": json.dumps(stock),
                }
                environment = dict(os.environ, **{"TEST_RUNNER_MOONFIN_TV_GENRE_SHELF_" + key: value
                                                  for key, value in values.items()})
                readback = {}
                try:
                    status = subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNativeTV",
                        "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data.resolve()),
                        "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO",
                        "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                        "-only-testing:" + HOST, "-only-testing:" + (SORT_UI if args.sort else UI),
                    ], env=environment).returncode
                    if status == 0:
                        result = json.loads(subprocess.check_output([
                            "xcrun", "xcresulttool", "get", "test-results", "summary",
                            "--path", str(args.result_bundle.resolve()),
                        ]))
                        assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (2, 0, 0)
                        readback = verify()
                finally:
                    with relay.lock:
                        args.receipt.write_text(json.dumps({"stock": stock, "readback": readback, **relay.receipt}, indent=2) + "\n")
                    relay.shutdown()
                    thread.join()
        finally:
            subprocess.check_output(["docker", "stop", container])
    return status


if __name__ == "__main__":
    raise SystemExit(main())
