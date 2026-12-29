#!/usr/bin/env python3
"""Verify private ordinary-owner playlist rename against a disposable stock Jellyfin server."""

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
from urllib.parse import urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
FIXTURE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-playlist-entry-removal.py"))
SERIES = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-search-tv-titles.py"))
BROWSE = FIXTURE["BROWSE"]
DVR = FIXTURE["DVR"]
OLD_NAME = "B Rename Queue"
NEW_NAME = "B Verified Queue"
STALE_NAME = "A Changed Rename Queue"
TESTS = {
    "iphone": ("MoonfinNativeUITests/FederatedSearchUITests/testStockJellyfinIPhoneRenamesOnlyTheOwnedPrivatePlaylist",),
    "tvos": (SERIES["TV_SEED"], "MoonfinNativeTVUITests/MoonfinUITests/testStockJellyfinAppleTVRenamesOnlyTheOwnedPrivatePlaylist"),
}


def state(account, viewer, playlist):
    path = f"/Playlists/{playlist}"
    return dict(name=account.request(f"/Users/{viewer}/Items/{playlist}")["Name"],
                metadata=account.request(path), users=account.request(path + "/Users"),
                rows=FIXTURE["entries"](account, viewer, playlist))


def prepare(root, address):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    sign_in = SERIES["sign_in"]
    username = "playlist-rename-owner-" + secrets.token_hex(4)
    owner, viewer, password = sign_in(address, admin, username, "stock-playlist-rename-owner")
    peer, peer_id, _ = sign_in(address, admin, "Playlist Rename Peer", "stock-playlist-rename-peer")
    _, other, _, _, rows, *_ = FIXTURE["arrange_catalog"](root, admin, owner, viewer)

    def create(account, user, name, ids, *, public=False, share=None):
        users = [dict(UserId=share, CanEdit=False)] if share is not None else []
        return account.request("/Playlists", "POST", dict(Name=name, Ids=ids, UserId=user,
            IsPublic=public, OpenAccess=public, Users=users))["Id"]

    first, middle, last = [row[0] for row in rows]
    target = create(owner, viewer, OLD_NAME, [first, middle], share=peer_id)
    owner.request(f"/Playlists/{target}/Items?" + urlencode(dict(Ids=f"{first},{last}")), "POST")
    stale = create(owner, viewer, STALE_NAME, [middle])
    public = create(owner, viewer, "C Public Rename Queue", [last], public=True)
    shared = create(peer, peer_id, "D Peer Rename Queue", [middle], share=viewer)
    before = state(owner, viewer, target)
    assert before["metadata"]["OpenAccess"] is False and before["metadata"]["ItemIds"] == [first, middle, first, last]
    assert before["rows"][0] == before["rows"][2]
    assert any(row["UserId"] == peer_id and not row["CanEdit"] for row in before["users"])

    def snapshot():
        return dict(target=state(owner, viewer, target), stale=state(owner, viewer, stale),
                    public=state(owner, viewer, public), peer=state(peer, peer_id, shared),
                    other=state(owner, viewer, other), sharedRows=FIXTURE["entries"](peer, peer_id, target))

    def make_stale_public():
        existing = state(owner, viewer, stale)
        owner.request(f"/Playlists/{stale}", "POST", dict(Name=existing["name"], Ids=existing["metadata"]["ItemIds"],
                      Users=existing["users"], OpenAccess=True, IsPublic=True))
        assert state(owner, viewer, stale)["metadata"]["OpenAccess"] is True

    return admin, (viewer, username, password), target, stale, snapshot, make_stale_public


class RenameRelay(BROWSE["LibraryRelay"]):
    def authorized(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return bool(token and token[1] in self.server.tokens)

    def catalog_rejection(self, path, query):
        if (path.startswith("/Sessions/Playing") or path.endswith("/PlaybackInfo") or
                path.startswith("/Videos/") and ("stream" in path.lower() or path.endswith(".m3u8"))):
            with self.server.lock:
                self.server.receipt["playbackRequests"] += 1
            return 403
        if self.command == "GET" and path == f"/Users/{self.server.viewer_id}/Items/{self.server.target}" and self.authorized():
            with self.server.lock:
                if self.server.receipt["writes"] and not self.server.receipt["rejectedReadback"]:
                    self.server.receipt["rejectedReadback"] = True
                    return 503
        return None

    def do_POST(self):
        if self.path != "/fixture/make-stale-public":
            return self.exchange()
        server = self.server
        if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
            return self.reply(404)
        with server.lock:
            if server.receipt["stalePublic"]:
                return self.reply(409)
            server.make_stale_public()
            server.receipt["stalePublic"] = True
            body = json.dumps(server.receipt).encode()
        return self.reply(200, body)

    do_DELETE = BROWSE["LibraryRelay"].exchange
    do_PATCH = BROWSE["LibraryRelay"].exchange
    do_PUT = BROWSE["LibraryRelay"].exchange

    def request_rejection(self, path, query, body):
        if self.command in {"POST", "DELETE", "PUT", "PATCH"} and path.startswith(("/Playlists", "/Items")):
            server = self.server
            authorized = self.authorized()
            with server.lock:
                if (self.command != "POST" or path != f"/Playlists/{server.target}" or query or not authorized
                        or json.loads(body or b"{}") != {"Name": NEW_NAME} or server.receipt["writes"]):
                    server.receipt["unexpectedWrites"].append(path)
                    return 403
        return None

    def observe_response(self, path, query, body, status):
        server = self.server
        authorized = self.authorized()
        if self.command == "POST" and path == f"/Playlists/{server.target}":
            with server.lock:
                server.receipt["writes"].append(dict(path=path, name=json.loads(body)["Name"],
                                                      status=status, authorized=authorized))
        if self.command == "GET" and path in server.read_paths:
            with server.lock:
                server.receipt["reads"].append(dict(kind=server.read_paths[path], status=status, authorized=authorized,
                    afterWrite=bool(server.receipt["writes"]), afterStale=server.receipt["stalePublic"]))


def assert_receipt(receipt, target):
    assert receipt["writes"] == [dict(path=f"/Playlists/{target}", name=NEW_NAME, status=204, authorized=True)]
    assert receipt["rejectedReadback"] and receipt["stalePublic"] and not receipt["unexpectedWrites"]
    assert receipt["playbackRequests"] == 0 and all(row["authorized"] and row["status"] == 200 for row in receipt["reads"])
    assert {row["kind"] for row in receipt["reads"] if row["afterWrite"]} >= {"title", "order", "users"}
    assert any(row["kind"] == "stale" and row["afterStale"] for row in receipt["reads"])
    before, after = receipt["before"], receipt["after"]
    assert after["target"] == before["target"] | {"name": NEW_NAME}
    assert all(after[key] == before[key] for key in ("public", "peer", "other", "sharedRows"))
    assert after["stale"] == before["stale"] | {"metadata": before["stale"]["metadata"] | {"OpenAccess": True}}


def run(root, address, args):
    admin, (viewer, username, password), target, stale, snapshot, make_stale_public = prepare(root, address)
    print("Stock Jellyfin " + admin.request("/System/Info/Public")["Version"], flush=True)
    with ThreadingHTTPServer(("127.0.0.1", 0), RenameRelay) as relay:
        relay.upstream = urlsplit(address)
        relay.viewer_id, relay.target = viewer, target
        relay.make_stale_public = make_stale_public
        relay.fixture_key, relay.lock, relay.tokens = secrets.token_urlsafe(24), Lock(), set()
        relay.read_paths = {f"/Playlists/{target}": "order", f"/Playlists/{target}/Users": "users",
            f"/Users/{viewer}/Items/{target}": "title", f"/Playlists/{stale}": "stale"}
        relay.receipt = dict(before=snapshot(), writes=[], reads=[], stalePublic=False, rejectedReadback=False,
                             unexpectedWrites=[], playbackRequests=0)
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, **{"TEST_RUNNER_MOONFIN_PLAYLIST_RENAME_" + key: value for key, value in {
            "URL": url, "KEY": relay.fixture_key, "USER": username, "PASSWORD": password,
        }.items()})
        tv = args.platform == "tvos"
        if tv:
            env.update({
                "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_URL": url,
                "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_USERNAME": username,
                "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_PASSWORD": password,
                "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_VIEWER": viewer,
            })
        selected = TESTS[args.platform]
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV" if tv else "MoonfinNative", "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-jobs", "3", "-parallel-testing-enabled", "NO",
                "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *("-only-testing:" + test for test in selected), "-resultBundlePath", str(args.result_bundle.resolve()),
            ], check=True, env=env)
            summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results",
                "summary", "--path", str(args.result_bundle.resolve())]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(selected), 0, 0)
        finally:
            relay.shutdown()
            thread.join()
            relay.receipt["after"] = snapshot()
            args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
        assert_receipt(relay.receipt, target)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--platform", choices=("iphone", "tvos"), required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a fresh result bundle.")
    with TemporaryDirectory(prefix="stock-playlist-rename-") as temporary:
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
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            run(root, address, args)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
