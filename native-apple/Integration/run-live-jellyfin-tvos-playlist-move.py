#!/usr/bin/env python3
"""Verify exact ordinary Jellyfin playlist moves with disposable stock."""

import argparse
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
FIXTURE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-playlist-entry-removal.py"))
SERIES = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-search-tv-titles.py"))
BROWSE = FIXTURE["BROWSE"]
DVR = FIXTURE["DVR"]
RESTRICTED = "Restricted Queue"
BLOCKED = "Hidden Playlist Feature"
TESTS = (SERIES["TV_SEED"], "MoonfinNativeTVUITests/MoonfinUITests/testStockJellyfinAppleTVMovesOnlyTheExactOwnedPlaylistOccurrence")
IPHONE_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
               "testStockJellyfinIPhoneMovesOnlyTheExactOwnedPlaylistOccurrence")
IPHONE_DRAG_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
                    "testStockJellyfinIPhoneDragsOnlyTheExactOwnedPlaylistOccurrence")


def arrange_restricted(root, admin, owner, viewer, before):
    films = root / "media" / "films"
    directory = films / (BLOCKED + " (2025)")
    directory.mkdir()
    movie = directory / directory.name
    os.link(films / "front cut (2025)" / "front cut (2025).mp4", movie.with_suffix(".mp4"))
    movie.with_suffix(".nfo").write_text(
        f"<movie><title>{BLOCKED}</title><tag>{BLOCKED}</tag><year>2025</year></movie>\n")
    admin.request("/Library/Refresh", "POST")
    query = urlencode(dict(Recursive="true", IncludeItemTypes="Movie", SearchTerm=BLOCKED, Fields="Tags"))
    for _ in range(55):
        items = owner.request(f"/Users/{viewer}/Items?{query}")["Items"]
        if len(items) == 1 and BLOCKED in items[0].get("Tags", []):
            blocked, = items
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock did not index the restricted playlist fixture title.")
    ids = [before[0][0], blocked["Id"], before[2][0]]
    restricted = owner.request("/Playlists", "POST",
        dict(Name=RESTRICTED, Ids=ids, UserId=viewer, IsPublic=False))["Id"]
    full = FIXTURE["entries"](owner, viewer, restricted)
    assert [row[0] for row in full] == ids
    policy = admin.request(f"/Users/{viewer}")["Policy"]
    admin.request(f"/Users/{viewer}/Policy", "POST", policy | {"BlockedTags": [BLOCKED]})
    visible = FIXTURE["entries"](owner, viewer, restricted)
    assert visible == [full[0], full[2]]
    assert owner.request(f"/Playlists/{restricted}")["ItemIds"] == ids
    return restricted, visible, ids


class MoveRelay(BROWSE["LibraryRelay"]):
    def authorized(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return bool(token and token[1] in self.server.tokens)

    def catalog_rejection(self, path, query):
        return None

    def do_POST(self):
        if self.path != "/fixture/change-order":
            return self.exchange()
        server = self.server
        if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
            return self.reply(404)
        with server.lock:
            if server.receipt["staleChanged"]:
                return self.reply(409)
            server.owner.request(f"/Playlists/{server.stale}/Items/{server.stale_initial[1][1]}/Move/0", "POST")
            order = FIXTURE["entries"](server.owner, server.viewer_id, server.stale)
            assert order == list(reversed(server.stale_initial))
            server.receipt["staleChanged"] = True
            body = json.dumps(server.receipt).encode()
        return self.reply(200, body)

    do_DELETE = BROWSE["LibraryRelay"].exchange

    def request_rejection(self, path, query, body):
        server = self.server
        if (path.startswith("/Sessions/Playing") or path.endswith("/PlaybackInfo") or
                path.startswith("/Videos/") and ("stream" in path.lower() or path.endswith(".m3u8"))):
            with server.lock:
                server.receipt["playbackRequests"] += 1
            return 403
        if self.command in {"POST", "DELETE"} and path.startswith("/Playlists"):
            authorized = self.authorized()
            with server.lock:
                received = len(server.receipt["moves"])
                if (self.command != "POST" or received >= len(server.steps) or not authorized or query or
                        path != f"/Playlists/{server.target}/Items/{server.expected}/Move/{server.steps[received][0]}"):
                    server.receipt["unexpectedWrites"].append(path)
                    return 403
        return None

    def observe_response(self, path, query, body, status):
        server = self.server
        authorized = self.authorized()
        if self.command == "POST" and path.startswith(f"/Playlists/{server.target}/Items/{server.expected}/Move/"):
            order = FIXTURE["entries"](server.owner, server.viewer_id, server.target)
            with server.lock:
                server.receipt["moves"].append(dict(index=int(path.rsplit("/", 1)[-1]), entry=server.expected,
                                                    status=status, authorized=authorized, order=order))
        if self.command == "GET" and path in server.read_paths:
            with server.lock:
                server.receipt["reads"].append(dict(kind=server.read_paths[path], status=status, authorized=authorized,
                    viewerMatches=query.get("userid", server.viewer_id) == server.viewer_id,
                    afterMoves=len(server.receipt["moves"]), afterStaleChange=server.receipt["staleChanged"]))


def assert_receipt(receipt, entry, steps, final, restricted, ambiguous, stale, peer):
    assert not receipt["unexpectedWrites"] and not receipt["playbackRequests"]
    assert receipt["staleChanged"]
    assert len(receipt["moves"]) == len(steps)
    for count, (move, (index, order)) in enumerate(zip(receipt["moves"], steps), start=1):
        assert move["entry"] == entry and move["index"] == index and move["status"] == 204 and move["authorized"]
        assert move["order"] == order
        verified = [read for read in receipt["reads"] if read["afterMoves"] == count and read["kind"] in ("order", "members", "owner")]
        assert {read["kind"] for read in verified} == {"order", "members", "owner"}
    assert all(read["authorized"] and read["viewerMatches"] and read["status"] == 200 for read in receipt["reads"])
    assert any(read["kind"] == "stale-members" and read["afterStaleChange"] for read in receipt["reads"])
    assert any(read["kind"] == "restricted-order" for read in receipt["reads"])
    expected = steps[-1][1]
    assert final["target"] == expected and final["restricted"] == restricted and final["ambiguous"] == ambiguous
    assert final["stale"] == list(reversed(stale)) and final["peer"] == peer
    assert [row[0] for row in expected] == final["rawTarget"]


def run(root, address, args):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    username = "playlist-move-owner-" + secrets.token_hex(4)
    owner, viewer, password = SERIES["sign_in"](address, admin, username, "apple-tv-stock-playlist-move")
    peer, peer_id = BROWSE["ordinary_peer"](address, admin, viewer)
    target, other, repeated, media, initial, other_initial, duplicate, stale, stale_initial = FIXTURE["arrange_catalog"](
        root, admin, owner, viewer, edit_playlist=True)
    peer_playlist = peer.request("/Playlists", "POST", dict(Name="Peer Saved Queue", Ids=[media],
                                                           UserId=peer_id, IsPublic=False))["Id"]
    entries = FIXTURE["entries"]
    peer_initial = entries(peer, peer_id, peer_playlist)
    restricted, restricted_initial, restricted_ids = arrange_restricted(root, admin, owner, viewer, initial)
    print("Stock Jellyfin " + admin.request("/System/Info/Public")["Version"], flush=True)

    with ThreadingHTTPServer(("127.0.0.1", 0), MoveRelay) as relay:
        relay.upstream = urlsplit(address)
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.owner, relay.viewer_id = owner, viewer
        relay.target = target
        relay.expected = initial[0 if args.iphone_drag else 2][1]
        relay.steps = [(len(initial) - 1, initial[1:] + initial[:1])] if args.iphone_drag else [
            (1, [initial[0], initial[2], initial[1]]), (2, initial),
        ]
        relay.stale, relay.stale_initial = stale, stale_initial
        relay.lock, relay.tokens = Lock(), set()
        relay.read_paths = {
            f"/Playlists/{target}": "order", f"/Playlists/{target}/Items": "members", f"/Playlists/{target}/Users": "owner",
            f"/Playlists/{stale}/Items": "stale-members", f"/Playlists/{restricted}": "restricted-order",
        }
        relay.receipt = dict(moves=[], reads=[], staleChanged=False, unexpectedWrites=[], playbackRequests=0)
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_URL": url,
            "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_USERNAME": username,
            "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_PASSWORD": password,
            "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_VIEWER": viewer,
            "TEST_RUNNER_MOONFIN_TV_PLAYLIST_MOVE_URL": url,
            "TEST_RUNNER_MOONFIN_TV_PLAYLIST_MOVE_KEY": relay.fixture_key,
            "TEST_RUNNER_MOONFIN_TV_PLAYLIST_MOVE_STOCK": json.dumps(
                dict(target=[row[1] for row in initial], stale=[row[1] for row in stale_initial],
                     repeated=[row[1] for row in duplicate], restricted=[row[1] for row in restricted_initial])),
        })
        scheme, tests = "MoonfinNativeTV", TESTS
        if args.iphone or args.iphone_drag:
            scheme, tests = "MoonfinNative", (IPHONE_DRAG_TEST if args.iphone_drag else IPHONE_TEST,)
            env.update({
                "TEST_RUNNER_MOONFIN_IPHONE_PLAYLIST_MOVE_URL": url,
                "TEST_RUNNER_MOONFIN_IPHONE_PLAYLIST_MOVE_USER": username,
                "TEST_RUNNER_MOONFIN_IPHONE_PLAYLIST_MOVE_PASSWORD": password,
                "TEST_RUNNER_MOONFIN_IPHONE_PLAYLIST_MOVE_KEY": relay.fixture_key,
                "TEST_RUNNER_MOONFIN_IPHONE_PLAYLIST_MOVE_STOCK": env["TEST_RUNNER_MOONFIN_TV_PLAYLIST_MOVE_STOCK"],
            })
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data.resolve()), "-jobs", "3",
                "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *("-only-testing:" + test for test in tests), "-resultBundlePath", str(args.result_bundle.resolve()),
            ], check=True, env=env)
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
            ]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
        finally:
            relay.shutdown()
            thread.join()
            relay.receipt["final"] = dict(target=entries(owner, viewer, target), restricted=entries(owner, viewer, restricted),
                ambiguous=entries(owner, viewer, repeated), stale=entries(owner, viewer, stale), peer=entries(peer, peer_id, peer_playlist),
                rawTarget=owner.request(f"/Playlists/{target}")["ItemIds"])
            args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
        assert_receipt(relay.receipt, relay.expected, relay.steps, relay.receipt["final"],
                       restricted_initial, duplicate, stale_initial, peer_initial)
        assert entries(owner, viewer, other) == other_initial and owner.request(f"/Playlists/{restricted}")["ItemIds"] == restricted_ids


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    platform = parser.add_mutually_exclusive_group()
    platform.add_argument("--iphone", action="store_true", help="Verify iPhone adjacent Details and Edit moves.")
    platform.add_argument("--iphone-drag", action="store_true", help="Verify one native iPhone List drag and stale rollback.")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a fresh result bundle.")
    with TemporaryDirectory(prefix="stock-playlist-move-") as temporary:
        root = Path(temporary)
        for name in ("media", "config", "cache"):
            (root / name).mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        print("Dedicated stock playlist move container " + container, flush=True)
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            run(root, address, args)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
