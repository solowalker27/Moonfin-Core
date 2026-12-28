#!/usr/bin/env python3
"""Verify the Apple TV Studio row with restricted ordinary stock Jellyfin viewers."""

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
GENRES = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-discovered-genres.py"))
DVR = GENRES["DVR"]
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinStudioRowViewers"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinStudioMasterKeepsTheExactSavedShelf"
SELECTION_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinStudioSelectionSavesOnlyItsConfirmedDraft"
PRIMARY = "Studio Row Viewer"
PEER = "Studio Row Peer"
STUDIOS = {
    "Paging Resume Movie 00": "Cedar Studio",
    "Paging Resume Movie 01": "Willow Studio",
    "Paging Resume Movie 02": "Quarry Studio",
    "Paging Resume Movie 03": "Alpine Studio",
    "Paging Resume Movie 04": "Cedar Studio",
}
TARGET = "Paging Resume Movie 01"
PEER_PRIVATE = "Paging Resume Movie 02"
SERIES_STUDIO = "Summit Television Studio"
BOOKMARK = GENRES["BOOKMARK"]


class StudioRelay(GENRES["MERGED"]["MergedRelay"]):
    def reply(self, status, body=b"", content_type="application/json", headers=None):
        if status == 200 and urlsplit(self.path).path == "/Users/AuthenticateByName":
            login = json.loads(body)
            with self.server.lock:
                self.server.viewer_tokens[login["AccessToken"]] = login["User"]["Id"]
        return super().reply(status, body, content_type, headers)

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if self.command != "GET":
            return
        catalog = (path in {"/Studios", "/Genres"})
        studios = query.get("studios") is not None
        if not (catalog or studios or path == "/Moonfin/Tmdb/StudioLogos" or query.get("genreids")):
            return
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            user = self.server.viewer_tokens.get(token[1]) if token else None
            scope = (query.get("userid") if catalog else user if path == "/Moonfin/Tmdb/StudioLogos"
                     else path.removeprefix("/Users/").removesuffix("/Items"))
            role = "primary" if user == self.server.viewer_id else "peer" if user == self.server.peer_id else "unknown"
            event = ("studioCatalog" if path == "/Studios" else "genreCatalog" if path == "/Genres"
                     else "logos" if path == "/Moonfin/Tmdb/StudioLogos" else "studioMembers" if studios else "genreMembers")
            self.server.receipt["catalog"].append({
                "event": event, "role": role, "authorized": user is not None and scope == user, "status": status,
                "studio": query.get("studios"), "genre": query.get("genreids"), "types": query.get("includeitemtypes"),
                "sort": query.get("sortby"), "direction": query.get("sortorder"), "recursive": query.get("recursive"),
                "limit": int(query.get("limit", "0")), "offset": int(query.get("startindex", "0")),
            })


def make_media(root, selection):
    GENRES["make_media"](root, sorting=True)
    for movie, studio in STUDIOS.items():
        nfo, = root.glob(f"media/*/{movie} (2025)/*.nfo")
        nfo.write_text(nfo.read_text().replace("</movie>", f"<studio>{studio}</studio></movie>"))
    if selection:
        nfo, = root.glob("media/shows/*/tvshow.nfo")
        nfo.write_text(nfo.read_text().replace("</tvshow>", f"<studio>{SERIES_STUDIO}</studio></tvshow>"))


def seed(address, selection, *, music_videos=False, music_artists=False, private_shows=False):
    admin = DVR["Jellyfin"](address)
    administrator = DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    assert version.startswith("12.4"), version
    config = admin.request("/System/Configuration")
    config["MinResumeDurationSeconds"] = 0
    admin.request("/System/Configuration", "POST", config)
    names = dict(GENRES["LIBRARIES"])
    if music_videos:
        names.update(musicvideos="Primary Synthetic Music Videos", private_musicvideos="Peer Synthetic Music Videos")
    if music_artists:
        names.update(music="Primary Synthetic Audio", private_music="Peer Synthetic Audio")
    if private_shows:
        names["private_shows"] = "Peer Synthetic Shows"
    kinds = {"shows": "tvshows", "private_shows": "tvshows",
             "musicvideos": "musicvideos", "private_musicvideos": "musicvideos",
             "music": "music", "private_music": "music"}
    for directory, name in names.items():
        kind = kinds.get(directory, "movies")
        if kind == "music":
            query = urlencode({"name": name, "collectionType": kind, "refreshLibrary": "false"})
            admin.request(f"/Library/VirtualFolders?{query}", "POST", {"LibraryOptions": {
                "PathInfos": [{"Path": f"/media/{directory}"}],
                "EnableInternetProviders": False, "EnableRealtimeMonitor": False,
                "TypeOptions": [
                    {"Type": media_type, "MetadataFetchers": [], "ImageFetchers": []}
                    for media_type in ("MusicArtist", "MusicAlbum", "Audio")
                ],
            }})
        else:
            admin.add_library(name, kind, f"/media/{directory}")
    views = {item["Name"]: item["Id"] for item in admin.request(f"/Users/{administrator}/Views")["Items"]}
    libraries = {folder: views[name] for folder, name in names.items()}

    def sign_in(name, directories):
        password = secrets.token_urlsafe(18)
        profile = admin.request("/Users/New", "POST", {"Name": name, "Password": password})
        policy = profile["Policy"]
        policy.update(EnableAllFolders=False, EnabledFolders=[libraries[folder] for folder in directories])
        admin.request(f"/Users/{profile['Id']}/Policy", "POST", policy)
        client = DVR["Jellyfin"](address)
        login = client.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
        assert not login["User"]["Policy"]["IsAdministrator"]
        client.authorization += ', Token="' + login["AccessToken"] + '"'
        return client, profile["Id"], password

    primary_folders = ("movies", "manual", "shows")
    peer_folders = ("private", "manual", "private_shows" if private_shows else "shows")
    if music_videos:
        primary_folders += ("musicvideos",)
        peer_folders += ("private_musicvideos",)
    if music_artists:
        primary_folders += ("music",)
        peer_folders += ("private_music",)
    viewer, user, password = sign_in(PRIMARY, primary_folders)
    peer, peer_user, peer_password = sign_in(PEER, peer_folders)
    admin.request("/Library/Refresh", "POST")
    query_items = GENRES["query_items"]

    def studio_list(client, owner, sort_order="Ascending", **extra):
        return client.request("/Studios?" + urlencode({
            "UserId": owner, "Recursive": "true", "SortBy": "SortName", "SortOrder": sort_order,
            "StartIndex": 0, "Limit": 200, "Fields": "ItemCounts,PrimaryImageAspectRatio", **extra,
        }))["Items"]

    wanted = set(STUDIOS) - {PEER_PRIVATE}
    series_studios = {SERIES_STUDIO} if selection else set()
    primary_movie_studios = {"Cedar Studio", "Willow Studio", "Alpine Studio"}
    peer_movie_studios = {"Cedar Studio", "Quarry Studio", "Alpine Studio"}
    for _ in range(55):
        primary_items = {item["Name"]: item for item in query_items(viewer, user, IncludeItemTypes="Movie,Series,Episode")}
        peer_items = {item["Name"]: item for item in query_items(peer, peer_user, IncludeItemTypes="Movie,Series")}
        primary_studios = {item["Name"]: item["Id"] for item in studio_list(viewer, user)}
        peer_studios = {item["Name"]: item["Id"] for item in studio_list(peer, peer_user)}
        if wanted | {"Paging Next Up Episode 00"} <= primary_items.keys() and PEER_PRIVATE in peer_items \
                and primary_movie_studios | series_studios <= primary_studios.keys() \
                and peer_movie_studios | series_studios <= peer_studios.keys():
            break
        time.sleep(1)
    else:
        raise RuntimeError(f"Stock Studio indexing did not settle for the ordinary viewers: {primary_studios}, {peer_studios}")
    assert PEER_PRIVATE not in primary_items and TARGET not in peer_items
    assert set(primary_studios) == primary_movie_studios | series_studios, primary_studios
    assert set(peer_studios) == peer_movie_studios | series_studios, peer_studios
    assert {item["Name"] for item in studio_list(viewer, user, IncludeItemTypes="Movie,Series")} == set(primary_studios)
    chosen_names = {"Willow Studio", "Cedar Studio"}
    ascending_names = [item["Name"] for item in studio_list(viewer, user)]
    descending_names = [item["Name"] for item in studio_list(viewer, user, "Descending")]
    saved_names = [name for name in descending_names if name in chosen_names]
    assert set(saved_names) == chosen_names
    target_id = primary_items[TARGET]["Id"]
    assert [item["Id"] for item in query_items(viewer, user, Studios="Willow Studio", IncludeItemTypes="Movie,Series")] == [target_id]
    viewer.request(f"/UserItems/{target_id}/UserData", "POST", {
        "PlaybackPositionTicks": BOOKMARK, "LastPlayedDate": datetime.now(timezone.utc).isoformat(),
    })
    item = viewer.request(f"/Users/{user}/Items/{target_id}")
    source, = item["MediaSources"]
    genre = next(entry["Id"] for entry in GENRES["query_genres"](viewer, user, "Movie")
                 if entry["Name"] == GENRES["HARBOR"])
    peer_genre = next(entry["Id"] for entry in GENRES["query_genres"](peer, peer_user, "Movie")
                      if entry["Name"] == GENRES["PRIVATE"])
    stock = {
        "version": version, "viewer": user, "peer": peer_user, "username": PRIMARY, "peerName": PEER,
        "genre": genre, "peerGenre": peer_genre,
        "selected": [{"name": name, "id": primary_studios[name]} for name in saved_names],
        "ascendingNames": ascending_names, "descendingNames": descending_names,
        "unselected": "Alpine Studio", "denied": "Quarry Studio", "deniedItem": peer_items[PEER_PRIVATE]["Id"],
        "anchorID": primary_items["Paging Resume Movie 00"]["Id"], "target": target_id,
        "synopsis": item["Overview"], "source": source["Id"], "ticks": BOOKMARK,
        "hiddenLibraries": list(libraries.values()),
    }

    if selection:
        for client, owner, movie_studios in ((viewer, user, primary_movie_studios), (peer, peer_user, peer_movie_studios)):
            assert {item["Name"] for item in studio_list(client, owner, IncludeItemTypes="Movie")} == movie_studios
            assert {item["Name"] for item in studio_list(client, owner, IncludeItemTypes="Series")} == series_studios
        stock["authorizedStudios"] = [{"name": name, "id": primary_studios[name]} for name in descending_names]
        stock["seriesStudio"] = SERIES_STUDIO

    def readback():
        target = viewer.request(f"/UserItems/{target_id}/UserData")
        sibling = viewer.request(f"/UserItems/{primary_items['Paging Resume Movie 00']['Id']}/UserData")
        unrelated = peer.request(f"/UserItems/{stock['deniedItem']}/UserData")
        assert not target["Played"] and target["PlaybackPositionTicks"] > BOOKMARK
        assert not sibling["Played"] and sibling["PlaybackPositionTicks"] == 0
        assert not unrelated["Played"] and unrelated["PlaybackPositionTicks"] == 0
        return {"storedTicks": target["PlaybackPositionTicks"], "siblingUntouched": True, "peerUntouched": True}

    return stock, password, peer_password, readback


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated Apple TV simulator ID.")
    parser.add_argument("--selection", action="store_true", help="Verify the Studio picker’s draft actions.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-stock-jellyfin-studios-") as temporary:
        root = Path(temporary)
        for part in ("media", "config", "cache"):
            (root / part).mkdir()
        make_media(root, args.selection)
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-tv-studio-row",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password, peer_password, verify = seed(address, args.selection)
            with ThreadingHTTPServer(("127.0.0.1", 0), StudioRelay) as relay:
                relay.upstream, relay.fixture_key = urlsplit(address), secrets.token_urlsafe(24)
                relay.viewer_id, relay.peer_id = stock["viewer"], stock["peer"]
                relay.tokens, relay.viewer_tokens = set(), {}
                relay.lock = Lock()
                relay.receipt = {key: [] for key in ("catalog", "transport", "edl", "details", "shelves", "writes")}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                values = {
                    "URL": f"http://127.0.0.1:{relay.server_port}", "KEY": relay.fixture_key,
                    "PASSWORD": password, "PEER_PASSWORD": peer_password, "STOCK": json.dumps(stock),
                }
                environment = dict(os.environ, **{f"TEST_RUNNER_MOONFIN_TV_STUDIO_ROW_{key}": value for key, value in values.items()})
                readback = {}
                try:
                    status = subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNativeTV",
                        "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data.resolve()),
                        "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO",
                        "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                        "-only-testing:" + HOST, "-only-testing:" + (SELECTION_UI if args.selection else UI),
                    ], env=environment).returncode
                    if status == 0:
                        report = json.loads(subprocess.check_output([
                            "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
                        ]))
                        assert (report["passedTests"], report["failedTests"], report["skippedTests"]) == (2, 0, 0)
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
