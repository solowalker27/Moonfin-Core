#!/usr/bin/env python3
"""Verify signed native row removal on a disposable private Jellyfin playlist."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import subprocess
import tempfile
from threading import Event, Lock, Thread
import time
from urllib.parse import urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
BROWSE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
DVR = BROWSE["DVR"]
TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
        "testStockJellyfinPlaylistDetailsRemovesOnlyTheConfirmedEntry")
PERSONAL_DIRECTORY_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
                           "testStockJellyfinPersonalPlaylistsOpenDetailsAndReturnToTheDirectory")
EDIT_PLAYLIST_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
                      "testStockJellyfinEditPlaylistRejectsAmbiguousAndChangedEntries")
TV_EDIT_PLAYLIST_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                         "testAppleTVStockJellyfinEditPlaylistRemovesOnlyTheConfirmedOccurrence")
TV_EDIT_PLAYLIST_SEED = ("MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/"
                         "testSeedAppleTVStockPlaylistRemovalViewerAndRevokeStaleProfile")
USERNAME = "playlist-viewer"
TARGET = "Evening Queue"
OTHER = "Keep This List"
AMBIGUOUS = "Repeated Media Queue"
STALE = "Changed Queue"
REPEATED = "Twice Featured"
SEPARATOR = "Between Features"


def entries(viewer, user, playlist):
    query = urlencode({"UserId": user, "Fields": "Overview,Genres"})
    items = viewer.request(f"/Playlists/{playlist}/Items?{query}")["Items"]
    return [(item["Id"], item["PlaylistItemId"]) for item in items]


def arrange_catalog(root, administrator, viewer, user, edit_playlist=False):
    template = BROWSE["create_template"](root)
    records = {"front cut": REPEATED, "intermission": SEPARATOR, "rear cut": REPEATED}
    for sort, name in records.items():
        directory = root / "media" / "films" / (sort + " (2025)")
        directory.mkdir(parents=True)
        movie = directory / directory.name
        os.link(template, movie.with_suffix(".mp4"))
        movie.with_suffix(".nfo").write_text(
            f"<movie><title>{name}</title><sorttitle>{sort}</sorttitle><year>2025</year></movie>\n")
    administrator.add_library("Playlist Films", "movies", "/media/films")
    administrator.request("/Library/Refresh", "POST")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "Fields": "SortName"})
    for _ in range(55):
        items = viewer.request(f"/Users/{user}/Items?{query}")["Items"]
        films = {(item.get("SortName") or "").casefold(): item for item in items}
        if all(films.get(sort, {}).get("Name") == name for sort, name in records.items()):
            break
        time.sleep(1)
    else:
        raise RuntimeError("The ordinary stock viewer did not see both playlist titles.")

    def create(name, items):
        return viewer.request("/Playlists", "POST", {
            "Name": name, "Ids": items, "UserId": user, "IsPublic": False,
        })["Id"]

    def append(playlist, item):
        viewer.request(f"/Playlists/{playlist}/Items?" + urlencode({"Ids": item}), "POST")

    repeated, separator, selected_media = (films[sort]["Id"] for sort in records)
    target = create(TARGET, [repeated])
    append(target, separator)
    append(target, selected_media)
    initial = entries(viewer, user, target)
    second_list = create(OTHER, [selected_media])
    append(second_list, separator)
    separate = entries(viewer, user, second_list)
    ambiguous = create(AMBIGUOUS, [repeated])
    append(ambiguous, separator)
    append(ambiguous, repeated)
    duplicate = entries(viewer, user, ambiguous)
    if ([item for item, _ in initial] != [repeated, separator, selected_media]
            or len({key for _, key in initial}) != 3 or any(not key for _, key in initial)):
        raise RuntimeError("Stock Jellyfin did not expose the expected unique target entries.")
    if [item for item, _ in separate] != [selected_media, separator]:
        raise RuntimeError("Stock Jellyfin did not expose the untouched private playlist.")
    if [item for item, _ in duplicate] != [repeated, separator, repeated] or duplicate[0][1] != duplicate[2][1]:
        raise RuntimeError("Stock Jellyfin did not expose the expected ambiguous duplicate key.")
    stale = create(STALE, [selected_media]) if edit_playlist else None
    if stale:
        append(stale, separator)
    stale_initial = entries(viewer, user, stale) if stale else []
    if stale and ([item for item, _ in stale_initial] != [selected_media, separator]
                  or len({key for _, key in stale_initial}) != 2):
        raise RuntimeError("Stock Jellyfin did not expose the initially unique race playlist.")
    return target, second_list, ambiguous, selected_media, initial, separate, duplicate, stale, stale_initial


class PlaylistRelay(BROWSE["LibraryRelay"]):
    def catalog_rejection(self, path, query):
        server = self.server
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        if (path == "/Sessions/Playing" or path.startswith("/Sessions/Playing/")
                or path.startswith(("/Videos/", "/Audio/")) and ("stream" in path.lower() or path.endswith(".m3u8"))):
            with server.lock:
                server.receipt["playbackRequests"] += 1
            return 403
        if self.command == "GET" and path.endswith("/Items") and query.get("includeitemtypes") == "Playlist":
            with server.lock:
                if not self.is_viewer(path):
                    server.receipt["wrongViewerReads"] += 1
                    return 403
                server.receipt["directoryReads"] += 1
        elif self.command not in {"GET", "HEAD"} and path.startswith("/Playlists"):
            with server.lock:
                allowed = (self.command == "DELETE" and path == f"/Playlists/{server.target}/Items"
                           and query.get("entryids") == server.expected and token and token[1] in server.tokens
                           and not server.receipt["confirmedEntries"])
                if allowed:
                    server.receipt["confirmedEntries"].append(query["entryids"])
                else:
                    server.receipt["unexpectedWrites"] += 1
                    return 403
        elif self.command == "GET" and path in server.playlist_reads:
            with server.lock:
                if query.get("userid") != server.viewer_id or not token or token[1] not in server.tokens:
                    server.receipt["wrongViewerReads"] += 1
                    return 403
                key = server.playlist_reads[path]
                server.receipt[key] += 1
                holding = path == f"/Playlists/{server.target}/Items" and server.profile_read_armed
                if holding:
                    server.profile_read_armed = False
                    server.receipt["profileReadHeld"] = True
            if holding and not server.profile_read_release.wait(timeout=20):
                return 504
        return None

    def observe_response(self, path, query, body, status):
        if self.command == "DELETE" and path == f"/Playlists/{self.server.target}/Items":
            with self.server.lock:
                self.server.receipt["deleteStatus"] = status

    def do_POST(self):
        server = self.server
        if self.path in {"/fixture/hold-profile-read", "/fixture/release-profile-read"}:
            if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
                return self.reply(404)
            with server.lock:
                if self.path.endswith("/hold-profile-read"):
                    server.profile_read_armed = True
                else:
                    server.profile_read_release.set()
            return self.reply(200, b'{}')
        if self.path != "/fixture/change-playlist":
            return self.exchange()
        if not server.stale_playlist or self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
            return self.reply(404)
        with server.lock:
            if server.receipt["changedStock"]:
                return self.reply(409)
            playlist = server.stale_playlist
            query = urlencode({"Ids": server.selected_media})
            server.viewer.request(f"/Playlists/{playlist}/Items?{query}", "POST")
            actual = entries(server.viewer, server.viewer_id, playlist)
            if actual != server.stale_initial + server.stale_initial[:1]:
                return self.reply(409)
            server.receipt["changedStock"] = True
        return self.reply(200, b'{"changed":true}')

    do_DELETE = BROWSE["LibraryRelay"].exchange
    do_PATCH = BROWSE["LibraryRelay"].exchange
    do_PUT = BROWSE["LibraryRelay"].exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="A dedicated booted Apple simulator identifier.")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--personal-directory", action="store_true", help="Open Playlist Details through the personal directory.")
    modes.add_argument("--edit-playlist", action="store_true", help="Exercise exact entries in the native Edit Playlist sheet.")
    modes.add_argument("--tv-edit-playlist", action="store_true", help="Exercise exact private playlist entries with Apple TV remote.")
    options = parser.parse_args()
    result = options.result_bundle.resolve()
    if result.exists():
        parser.error("--result-bundle must point to a new result.")

    with tempfile.TemporaryDirectory(prefix="moonfin-live-playlist-entry-removal-") as temporary:
        root = Path(temporary)
        for directory in ("media", "config", "cache"):
            (root / directory).mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            port = subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            address = "http://" + port
            administrator = DVR["Jellyfin"](address)
            DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
            password = secrets.token_urlsafe(18)
            administrator.request("/Users/New", "POST", {"Name": USERNAME, "Password": password})
            viewer = DVR["Jellyfin"](address)
            login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": USERNAME, "Pw": password})
            if login["User"]["Policy"]["IsAdministrator"]:
                raise RuntimeError("This fixture requires an ordinary Jellyfin viewer.")
            viewer.authorization += ', Token="' + login["AccessToken"] + '"'
            user = login["User"]["Id"]
            target, other, ambiguous, removed_media, initial, separate, duplicate, stale, stale_initial = arrange_catalog(
                root, administrator, viewer, user, edit_playlist=options.edit_playlist or options.tv_edit_playlist)
            if options.tv_edit_playlist:
                peer, peer_id = BROWSE["ordinary_peer"](address, administrator, user)
                peer_playlist = peer.request("/Playlists", "POST", {
                    "Name": "Keep the Peer Queue", "Ids": [removed_media], "UserId": peer_id, "IsPublic": False,
                })["Id"]
                peer_initial = entries(peer, peer_id, peer_playlist)
                if [item for item, _ in peer_initial] != [removed_media]:
                    raise RuntimeError("Stock Jellyfin did not expose the peer's private playlist.")
                peer_token = re.search(r'\bToken="([^"]+)"', peer.authorization)[1]

            with ThreadingHTTPServer(("127.0.0.1", 0), PlaylistRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.viewer_id = user
                relay.target = target
                relay.ambiguous = ambiguous
                relay.expected = initial[2][1]
                relay.playlist_reads = {f"/Playlists/{target}/Items": "targetReads",
                                        f"/Playlists/{ambiguous}/Items": "ambiguousReads"}
                if stale:
                    relay.playlist_reads[f"/Playlists/{stale}/Items"] = "staleReads"
                relay.stale_playlist = stale
                relay.stale_initial = stale_initial
                relay.selected_media = removed_media
                relay.viewer = viewer
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.lock = Lock()
                relay.released = Event()
                relay.profile_read_armed = False
                relay.profile_read_release = Event()
                relay.tokens = set()
                relay.receipt = dict(directoryReads=0, targetReads=0, ambiguousReads=0, confirmedEntries=[],
                                     unexpectedWrites=0, wrongViewerReads=0, playbackRequests=0,
                                     staleReads=0, changedStock=False, profileReadHeld=False, deleteStatus=None)
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                print("Stock Jellyfin " + administrator.request("/System/Info/Public")["Version"], flush=True)
                print("Stock ordinary viewer proved distinct same-name entries and a repeated item with one ambiguous key.", flush=True)
                environment = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_PLAYLIST_REMOVAL_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_PLAYLIST_REMOVAL_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_PLAYLIST_REMOVAL_USER": USERNAME,
                    "TEST_RUNNER_MOONFIN_PLAYLIST_REMOVAL_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_PLAYLIST_REMOVAL_FIRST": initial[0][1],
                    "TEST_RUNNER_MOONFIN_PLAYLIST_REMOVAL_SECOND": initial[2][1],
                    "TEST_RUNNER_MOONFIN_PLAYLIST_REMOVAL_MIDDLE": initial[1][1],
                    "TEST_RUNNER_MOONFIN_PLAYLIST_REMOVAL_AMBIGUOUS": duplicate[0][1],
                    "TEST_RUNNER_MOONFIN_PLAYLIST_REMOVAL_AMBIGUOUS_MIDDLE": duplicate[1][1],
                })
                scheme, tests = "MoonfinNative", [TEST]
                if options.personal_directory:
                    tests = [PERSONAL_DIRECTORY_TEST]
                elif options.edit_playlist:
                    tests = [EDIT_PLAYLIST_TEST]
                elif options.tv_edit_playlist:
                    scheme, tests = "MoonfinNativeTV", [TV_EDIT_PLAYLIST_SEED, TV_EDIT_PLAYLIST_TEST]
                    environment.update(
                        TEST_RUNNER_MOONFIN_PLAYLIST_REMOVAL_TARGET=target,
                        TEST_RUNNER_MOONFIN_PLAYLIST_REMOVAL_MEDIA=removed_media,
                        TEST_RUNNER_MOONFIN_PLAYLIST_REMOVAL_PEER=peer_id,
                        TEST_RUNNER_MOONFIN_PLAYLIST_REMOVAL_PEER_TOKEN=peer_token,
                    )
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", scheme, "-destination", "id=" + options.device,
                        "-derivedDataPath", str(options.derived_data or root / "DerivedData"),
                        "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                        *("-only-testing:" + test for test in tests),
                        "-resultBundlePath", str(result),
                    ], env=environment, check=True)
                    summary = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result),
                    ]))
                    if (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) != (len(tests), 0, 0):
                        raise RuntimeError("The signed playlist-entry test did not execute and pass.")
                    if entries(viewer, user, target) != initial[:2] or entries(viewer, user, other) != separate:
                        raise RuntimeError("The exact stock playlist readback did not preserve the other entries.")
                    if entries(viewer, user, ambiguous) != duplicate:
                        raise RuntimeError("The ambiguous stock playlist changed.")
                    if (options.edit_playlist or options.tv_edit_playlist) and (
                        not relay.receipt["changedStock"] or entries(viewer, user, stale) != stale_initial + stale_initial[:1]
                    ):
                        raise RuntimeError("The signed app changed the stock playlist with the stale selection.")
                    if options.tv_edit_playlist and (not relay.receipt["profileReadHeld"]
                                                      or entries(peer, peer_id, peer_playlist) != peer_initial):
                        raise RuntimeError("The stale profile test or the peer's stock readback did not match.")
                    if viewer.request(f"/Users/{user}/Items/{removed_media}")["Name"] != REPEATED:
                        raise RuntimeError("The original stock title did not survive playlist entry removal.")
                    print("Stock readback preserved the same-name row, intervening title, other playlists, and original media.",
                          flush=True)
                finally:
                    relay.profile_read_release.set()
                    relay.shutdown()
                    thread.join()
                    print(json.dumps(relay.receipt, sort_keys=True), flush=True)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
