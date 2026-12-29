#!/usr/bin/env python3
"""Exercise an exact Series addition into one owned private stock Jellyfin playlist."""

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
SERIES = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-search-tv-titles.py"))
BROWSE = SERIES["BROWSE"]
DVR = SERIES["DVR"]
TESTS = (SERIES["TV_SEED"], "MoonfinNativeTVUITests/MoonfinUITests/"
         "testStockJellyfinAppleTVLibrarySeriesAddsOnlyExactEpisodesToOwnedPrivatePlaylist")
LIBRARY_NAME = "Series Playlist Archive"
TARGET_NAME = "Quill Expansion"
PEER_NAME = "Quill Neighbor"
TARGET_GENRES = ("Action", "Drama")
BLOCKED_TAG = "Fixture Unavailable Leaf"
COUNTS = (2, 33, 33)


def arrange_media(root, admin):
    template = BROWSE["create_playback_template"](root)
    for title, counts, genres in ((TARGET_NAME, COUNTS, TARGET_GENRES), (PEER_NAME, (0, 2), ("Family",))):
        folder = root / "media" / title
        folder.mkdir()
        labels = "".join(f"<genre>{genre}</genre>" for genre in genres)
        (folder / "tvshow.nfo").write_text(f"<tvshow><title>{title}</title>{labels}</tvshow>\n")
        for season, count in enumerate(counts):
            for number in range(1, count + 1):
                directory = folder / f"Season {season:02}"
                directory.mkdir(exist_ok=True)
                base = directory / f"{title} S{season:02}E{number:02}"
                os.link(template, base.with_suffix(".mp4"))
                tags = f"<tag>{BLOCKED_TAG}</tag>" if title == TARGET_NAME and (season, number) == (2, 2) else ""
                base.with_suffix(".nfo").write_text(f"<episodedetails><title>Reverse {99 - number:02} in {season}</title>"
                    f"<season>{season}</season><episode>{number}</episode>{tags}</episodedetails>\n")
    admin.add_library(LIBRARY_NAME, "tvshows", "/media")
    admin.request("/Library/Refresh", "POST")


def prepare(root, address):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    username = "quill-owner-" + secrets.token_hex(4)
    owner, owner_id, password = SERIES["sign_in"](address, admin, username, "quill-stock-series-playlist-owner")
    peer, peer_id, _ = SERIES["sign_in"](address, admin, "quill-peer-" + secrets.token_hex(4), "quill-stock-series-playlist-peer")
    arrange_media(root, admin)

    def episodes(series_id):
        return owner.request(f"/Shows/{series_id}/Episodes?" + urlencode(dict(UserId=owner_id, Fields="Tags")))["Items"]

    for _ in range(55):
        libraries = {item["Name"]: item["Id"] for item in owner.request(f"/Users/{owner_id}/Views")["Items"]}
        items = owner.request(f"/Users/{owner_id}/Items?Recursive=true&IncludeItemTypes=Series")["Items"]
        shows = {item["Name"]: item["Id"] for item in items}
        if LIBRARY_NAME in libraries and set(shows) == {TARGET_NAME, PEER_NAME}:
            target, neighbor = shows[TARGET_NAME], shows[PEER_NAME]
            complete, outside = episodes(target), episodes(neighbor)
            if len(complete) == sum(COUNTS) and len(outside) == 2:
                break
        time.sleep(1)
    else:
        raise RuntimeError("Stock did not index the two exact Series and the cross-season Episodes.")

    blocked, = [item["Id"] for item in complete if BLOCKED_TAG in item["Tags"]]
    policy = admin.request(f"/Users/{owner_id}")["Policy"]
    admin.request(f"/Users/{owner_id}/Policy", "POST", policy | {"BlockedTags": [BLOCKED_TAG]})
    expected = [item["Id"] for item in episodes(target)]
    assert expected == [item["Id"] for item in complete if item["Id"] != blocked]
    assert all(item["Type"] == "Episode" and item["SeriesId"] == target for item in episodes(target))
    assert len(expected) == 67

    def create(account, viewer_id, name, ids, public=False):
        return account.request("/Playlists", "POST", dict(Name=name, Ids=ids, UserId=viewer_id,
                                                         IsPublic=public, OpenAccess=public))["Id"]

    seed = outside[0]["Id"]
    selected = create(owner, owner_id, "Quill Owned Playlist", [seed, expected[0]])
    alternate = create(owner, owner_id, "Quill Stale Playlist", [seed])
    public = create(owner, owner_id, "Quill Public Playlist", [seed], public=True)
    peer_list = create(peer, peer_id, "Quill Private Peer Playlist", [seed])
    prefix = [seed, expected[0]] + ([expected[0], expected[-1], seed] * 20)
    owner.request(f"/Playlists/{selected}/Items?" + urlencode(dict(Ids=",".join(prefix[2:]))), "POST")

    def playlist_rows(account, viewer_id, playlist):
        path = f"/Playlists/{playlist}/Items?" + urlencode(dict(UserId=viewer_id))
        return [[item["Id"], item["Type"], item.get("SeriesId"), item.get("PlaylistItemId")]
                for item in account.request(path)["Items"]]

    def status_snapshot():
        return dict(selected=playlist_rows(owner, owner_id, selected), stale=playlist_rows(owner, owner_id, alternate),
                    public=playlist_rows(owner, owner_id, public), peer=playlist_rows(peer, peer_id, peer_list))

    def make_stale_public():
        path = f"/Playlists/{alternate}"
        users = owner.request(path + "/Users")
        owner.request(path, "POST", dict(Name="Quill Stale Playlist", Ids=[seed], Users=users, OpenAccess=True, IsPublic=True))
        metadata = owner.request(path)
        assert metadata.get("OpenAccess", metadata.get("IsPublic")) is True

    initial = status_snapshot()
    assert [item[0] for item in initial["selected"]] == prefix
    assert len(initial["selected"]) == 62 and prefix.count(expected[0]) == 21
    stock = dict(library=libraries[LIBRARY_NAME], target=target, neighbor=neighbor, playlist=selected, stale=alternate,
                 public=public, peer=peer_list, expectedEpisodes=expected, blocked=blocked)
    return admin, (owner_id, username, password), stock, initial, status_snapshot, make_stale_public


class Relay(BROWSE["SearchMoviePlaybackRelay"]):
    def do_POST(self):
        if self.path != "/fixture/unprivate":
            return self.exchange()
        server = self.server
        if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
            return self.reply(404)
        server.make_stale_public()
        with server.lock:
            server.receipt["madeStalePublic"] = True
        return self.reply(200, b"{}")

    def request_rejection(self, path, query, body):
        server = self.server
        if self.command == "POST" and path.startswith("/Playlists"):
            if path != f"/Playlists/{server.playlist}/Items" or query != {"ids": server.target} or not self.authorized():
                with server.lock:
                    server.receipt["unexpectedWrites"].append(path)
                return 403
        exact_destination = path == f"/Playlists/{server.playlist}/Items" and query.get("userid") == server.viewer_id
        if self.command == "GET" and exact_destination:
            authorized = self.authorized()
            with server.lock:
                if authorized and server.receipt["writes"] and not server.receipt["rejectedReadback"]:
                    server.receipt["rejectedReadback"] = True
                    return 503
        return super().request_rejection(path, query, body)

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        server = self.server
        authorized = self.authorized()
        if self.command == "GET" and (path == f"/Shows/{server.target}/Episodes" or path == f"/Playlists/{server.playlist}/Items"):
            page = dict(kind="series" if path.startswith("/Shows/") else "playlist", status=status,
                        offset=int(query.get("startindex", "0")), limit=int(query.get("limit", "0")),
                        authorized=authorized and query.get("userid") == server.viewer_id,
                        afterWrite=bool(server.receipt["writes"]))
            with server.lock:
                server.receipt["reads"].append(page)
        if self.command == "POST" and path == f"/Playlists/{server.playlist}/Items":
            with server.lock:
                server.receipt["writes"].append(dict(item=query.get("ids"), status=status, authorized=authorized, path=path))


def assert_receipt(receipt, stock):
    expected = stock["expectedEpisodes"]
    assert receipt["wrongViewer"] == receipt["outsidePages"] == receipt["serverSearches"] == 0
    assert receipt["madeStalePublic"] and receipt["rejectedReadback"]
    assert not receipt["transport"] and not receipt["unexpectedWrites"]
    assert receipt["writes"] == [dict(item=stock["target"], status=204, authorized=True,
                                       path=f"/Playlists/{stock['playlist']}/Items")]
    initial, final = receipt["initial"], receipt["final"]
    prefix = initial["selected"]
    assert final["selected"][:len(prefix)] == prefix
    tail = final["selected"][len(prefix):]
    assert [item[0] for item in tail] == expected
    assert all(item[1:3] == ["Episode", stock["target"]] for item in tail)
    assert all(row[0] != stock["blocked"] for row in final["selected"])
    assert all(initial[key] == final[key] for key in ("stale", "public", "peer"))
    assert all(read["status"] == 200 and read["authorized"] and read["limit"] == 60 for read in receipt["reads"])
    assert [read["offset"] for read in receipt["reads"] if read["kind"] == "series"] == [0, 60]
    assert [read["offset"] for read in receipt["reads"] if read["kind"] == "playlist" and not read["afterWrite"]] == [0, 60]
    assert [read["offset"] for read in receipt["reads"] if read["kind"] == "playlist" and read["afterWrite"]] == [0, 60, 120]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a fresh result bundle.")
    with TemporaryDirectory(prefix="moonfin-live-tvos-series-library-playlist-") as temporary:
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
            admin, (viewer, username, password), stock, initial, status_snapshot, make_stale_public = prepare(root, address)
            print("Stock Jellyfin " + admin.request("/System/Info/Public")["Version"], flush=True)
            print("Verified 62 existing entries including duplicates and 67 authorized cross-season Series Episodes.", flush=True)
            with ThreadingHTTPServer(("127.0.0.1", 0), Relay) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = viewer
                relay.owned, relay.other = stock["library"], ""
                relay.target, relay.playlist = stock["target"], stock["playlist"]
                relay.lock, relay.released = Lock(), Event()
                relay.released.set()
                relay.tokens, relay.movie_ids = set(), {stock["target"]}
                relay.make_stale_public = make_stale_public
                relay.receipt = dict(pages=[], heldPages=0, outsidePages=0, serverSearches=0, wrongViewer=0,
                                     details=[], transport=[], initial=initial, reads=[], writes=[], unexpectedWrites=[],
                                     madeStalePublic=False, rejectedReadback=False)
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                relay_url = f"http://127.0.0.1:{relay.server_port}"
                env = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_URL": relay_url,
                    "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_USERNAME": username,
                    "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_VIEWER": viewer,
                    "TEST_RUNNER_MOONFIN_TV_LIBRARY_SERIES_PLAYLIST_URL": relay_url,
                    "TEST_RUNNER_MOONFIN_TV_LIBRARY_SERIES_PLAYLIST_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_LIBRARY_SERIES_PLAYLIST_STOCK": json.dumps(stock),
                })
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNativeTV",
                        "-derivedDataPath", str(args.derived_data.resolve()), "-jobs", "3", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", "-destination", "id=" + args.device, "-parallel-testing-enabled", "NO",
                        *("-only-testing:" + test for test in TESTS), "-resultBundlePath", str(args.result_bundle.resolve()),
                    ], check=True, env=env)
                    summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                                  "--path", str(args.result_bundle.resolve())]))
                    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(TESTS), 0, 0)
                finally:
                    relay.shutdown()
                    thread.join()
                    relay.receipt["final"] = status_snapshot()
                    args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
                assert_receipt(relay.receipt, stock)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
