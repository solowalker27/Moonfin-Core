#!/usr/bin/env python3
"""Verify Apple TV discovered Genre shelves with restricted stock Jellyfin viewers."""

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
from urllib.parse import parse_qs, urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
PAGING = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-hidden-paging.py"))
MERGED = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-merged-home.py"))
DVR = PAGING["DVR"]
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinGenreShelfViewers"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinDiscoversOnlyItsAuthorizedGenreShelves"
SORT_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinGenreShelfSortPreservesScopeAndExactPlayback"
PAGING_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinGenreShelfContinuesAtTheFocusedTail"
HELD_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinGenreShelfDiscardsHeldPageAfterSortChange"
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
        if self.server.holds_genre_page and status == 200 and self.command == "GET":
            request = urlsplit(self.path)
            query = {name.lower(): values[0] for name, values in parse_qs(request.query).items()}
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            with self.server.lock:
                hold = (
                    not self.server.receipt["held"] and self.is_viewer(request.path) and token
                    and query.get("genreids") == self.server.page_genre and query.get("startindex") == "15"
                    and query.get("limit") == "15" and query.get("sortby") == "SortName"
                    and query.get("includeitemtypes") == "Movie" and not query.get("parentid")
                )
                if hold:
                    self.server.receipt["held"] = True
            if hold:
                return self.send_held_page(body, content_type)
        return super().reply(status, body, content_type, headers)

    def send_held_page(self, body, content_type):
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        expires = time.monotonic() + 90
        step = max(1, min(128, len(body) // 12))
        sent = 0
        # Keep an incomplete genuine response active while Siri Remote navigates the editor.
        try:
            while not self.server.released.is_set() and time.monotonic() < expires and sent + step < len(body):
                self.wfile.write(body[sent:sent + step])
                self.wfile.flush()
                sent += step
                with self.server.lock:
                    self.server.receipt["heldChunks"] += 1
                self.server.released.wait(6)
        except (BrokenPipeError, ConnectionResetError):
            self.server.released.wait(max(0, expires - time.monotonic()))
        with self.server.lock:
            self.server.receipt["released"] = self.server.released.is_set()
        if self.server.released.is_set():
            self.wfile.write(body[sent:])

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        catalog = self.command == "GET" and path == "/Genres"
        members = self.command == "GET" and query.get("genreids") is not None
        if self.command == "GET" and (query.get("includeitemtypes") in {"BoxSet", "Playlist"} or path.startswith("/Playlists/")):
            with self.server.lock:
                self.server.receipt["otherLists"].append({"status": status, "types": query.get("includeitemtypes")})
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


PAGING_MOVIES = tuple(f"Paging Resume Movie {index:02}" for index in range(32))
PAGING_TARGET = PAGING_MOVIES[19]
PAGING_DENIED = "Paging Resume Movie 32"


def make_media(root, sorting=False, paging=False):
    PAGING["make_media"](root, 33 if paging else 5 if sorting else 3, 1, False)
    destinations = {MANUAL: "manual", TARGET: "movies", DENIED: "private"}
    if paging:
        destinations = {title: "movies" for title in PAGING_MOVIES}
        destinations.update({MANUAL: "manual", PAGING_DENIED: "private"})
    elif sorting:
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
    tags = f"<genre>{SUMMIT}</genre>"
    if paging:
        tags += f"<genre>{HARBOR}</genre>"
    nfo.write_text(nfo.read_text().replace("</tvshow>", tags + "</tvshow>"))


def query_items(client, user, **options):
    return client.request(f"/Users/{user}/Items?" + urlencode({"Recursive": "true", **options}))["Items"]


def query_genres(client, user, types):
    return client.request("/Genres?" + urlencode({
        "UserId": user, "Recursive": "true", "SortBy": "SortName", "SortOrder": "Ascending",
        "IncludeItemTypes": types, "StartIndex": 0, "Limit": 250, "Fields": "ItemCounts",
    }))["Items"]


def seed(address, sorting=False, paging=False, hold=False):
    target_title = PAGING_TARGET if paging else TARGET
    denied_title = PAGING_DENIED if paging else DENIED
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
    expected_movies = set(PAGING_MOVIES) if paging else set(SORT_DATES) if sorting else {TARGET, MANUAL}
    expected_peer_genres = {HARBOR, SUMMIT} if sorting else {HARBOR, SUMMIT, PRIVATE}
    admin.request("/Library/Refresh", "POST")
    for _ in range(55):
        by_title = {item["Name"]: item for item in query_items(viewer, user, IncludeItemTypes="Movie,Series,Episode")}
        peer_items = {item["Name"]: item for item in query_items(peer, peer_user, IncludeItemTypes="Movie,Series")}
        active_genres = {item["Name"]: item["Id"] for item in query_genres(viewer, user, "Movie,Series")}
        peer_genres = {item["Name"]: item["Id"] for item in query_genres(peer, peer_user, "Movie,Series")}
        expected_peer_movies = expected_movies if sorting else {denied_title}
        if expected_movies | {"Paging Next Up Episode 00"} <= by_title.keys() \
                and expected_peer_movies <= peer_items.keys() \
                and set(active_genres) == {HARBOR, SUMMIT} and set(peer_genres) == expected_peer_genres:
            break
        time.sleep(1)
    else:
        raise RuntimeError(f"Stock indexing did not match the authored primary and peer genres: {active_genres}, {peer_genres}")
    assert denied_title not in by_title
    assert (denied_title not in peer_items) if sorting else (target_title not in peer_items)
    assert {genre["Name"] for genre in query_genres(viewer, user, "Movie")} == {HARBOR}
    assert {genre["Name"] for genre in query_genres(viewer, user, "Series")} == ({SUMMIT, HARBOR} if paging else {SUMMIT})
    genre = active_genres[HARBOR]
    if paging:
        assert [item["Name"] for item in query_items(viewer, user, GenreIds=genre, IncludeItemTypes="Series")] == ["Paging Next Up Series 00"]
    assert {item["Name"] for item in query_items(
        viewer, user, GenreIds=genre, IncludeItemTypes="Movie" if paging else "Movie,Series"
    )} == expected_movies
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
    target_id = by_title[target_title]["Id"]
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

    if paging:
        for index, title in enumerate(PAGING_MOVIES):
            identifier = by_title[title]["Id"]
            item = admin.request(f"/Items/{identifier}")
            added = (datetime(2021, 1, 1, tzinfo=timezone.utc) + timedelta(days=100 - index)).isoformat()
            item.update(DateCreated=added, LockData=True)
            admin.request(f"/Items/{identifier}", "POST", item)
        name_ids = [by_title[title]["Id"] for title in PAGING_MOVIES]
        date_ids = list(reversed(name_ids))
        for field, expected in (("SortName", name_ids), ("DateCreated,SortName", date_ids)):
            pages = [
                query_items(viewer, user, GenreIds=genre, IncludeItemTypes="Movie", ExcludeItemTypes="Episode",
                            SortBy=field, SortOrder="Ascending", StartIndex=offset, Limit=15)
                for offset in (0, 15, 30, 32)
            ]
            assert list(map(len, pages)) == [15, 15, 2, 0]
            assert [item["Id"] for page in pages for item in page] == expected
        stock["pages"] = {"nameAscending": name_ids, "dateAscending": date_ids}
        stock["series"] = by_title["Paging Next Up Series 00"]["Id"]
        denied, = query_items(peer, peer_user, IncludeItemTypes="Movie")
        stock["deniedItem"] = denied["Id"]

    def verify():
        data = viewer.request(f"/UserItems/{target_id}/UserData")
        manual = viewer.request(f"/UserItems/{stock['manualMovie']}/UserData")
        peer_item = peer_items[TARGET if sorting else denied_title]["Id"]
        other = peer.request(f"/UserItems/{peer_item}/UserData")
        assert not manual["Played"] and manual["PlaybackPositionTicks"] == 0
        assert not other["Played"] and other["PlaybackPositionTicks"] == 0
        if sorting:
            untouched = [viewer.request(f"/UserItems/{by_title[title]['Id']}/UserData")
                         for title in expected_movies - {TARGET}]
            assert all(not entry["Played"] and entry["PlaybackPositionTicks"] == 0 for entry in untouched)
        assert not data["Played"]
        if hold:
            assert data["PlaybackPositionTicks"] == BOOKMARK
        else:
            assert data["PlaybackPositionTicks"] > BOOKMARK
        readback = {"storedTicks": data["PlaybackPositionTicks"], "manualUntouched": True, "peerUntouched": True}
        if hold:
            policy = admin.request(f"/Users/{user}")["Policy"]
            policy["EnabledFolders"].remove(libraries["movies"])
            admin.request(f"/Users/{user}/Policy", "POST", policy)
            assert target_id not in {item["Id"] for item in query_items(viewer, user, GenreIds=genre, IncludeItemTypes="Movie")}
            try:
                viewer.request(f"/Users/{user}/Items/{target_id}")
            except RuntimeError as error:
                status = int(str(error).rsplit(" ", 1)[-1])
                assert status in (403, 404), status
            else:
                raise AssertionError("Revoked ordinary viewer still received the former Movie detail.")
            readback["revokedDetailStatus"] = status
        return readback

    return stock, password, peer_password, verify


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated Apple TV simulator ID.")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--sort", action="store_true", help="Verify Genre Row sorting for two ordinary viewers.")
    modes.add_argument("--paging", action="store_true", help="Verify the focus-triggered 15-item Genre continuation.")
    parser.add_argument("--hold", action="store_true", help="Hold the first stock Genre continuation during an order change.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.hold and not args.paging:
        parser.error("--hold requires --paging.")
    with TemporaryDirectory(prefix="moonfin-stock-tv-discovered-genres-") as temporary:
        root = Path(temporary)
        for part in ("media", "config", "cache"):
            (root / part).mkdir()
        make_media(root, args.sort, args.paging)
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
            stock, password, peer_password, verify = seed(address, args.sort, args.paging, args.hold)
            with ThreadingHTTPServer(("127.0.0.1", 0), GenreRelay) as relay:
                relay.upstream, relay.fixture_key = urlsplit(address), secrets.token_urlsafe(24)
                relay.viewer_id, relay.tokens, relay.viewer_tokens = stock["viewer"], set(), {}
                relay.lock = Lock()
                relay.released = Event()
                relay.holds_genre_page = args.hold
                relay.page_genre = stock["genre"]
                relay.receipt = {kind: [] for kind in ("genres", "transport", "edl", "details", "shelves", "writes", "otherLists")}
                relay.receipt.update(held=False, heldChunks=0, released=False)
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
                        "-only-testing:" + HOST,
                        "-only-testing:" + (HELD_UI if args.hold else PAGING_UI if args.paging else SORT_UI if args.sort else UI),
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
                    relay.released.set()
                    relay.shutdown()
                    thread.join()
        finally:
            subprocess.check_output(["docker", "stop", container])
    return status


if __name__ == "__main__":
    raise SystemExit(main())
