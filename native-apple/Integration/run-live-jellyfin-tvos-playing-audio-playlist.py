#!/usr/bin/env python3
"""Verify adding only the active Apple TV Audio item to an owned music playlist."""

import argparse
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import subprocess
from threading import Lock, Thread
from urllib.parse import parse_qs, urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
PLAYLIST = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-music-playlist.py"))
ALBUM = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-album-browsing.py"))
SEED = ALBUM["SEED"]
TEST = ("MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/"
        "testAppleTVAddsOnlyTheExactPlayingJellyfinAudioToOwnedPrivateMusicPlaylist")


def make_playlist(client, user, title, tracks, public=False):
    item_ids = [track["Id"] for track in tracks]
    identity = client.request("/Playlists", "POST", dict(Name=title, Ids=item_ids[:1], UserId=user, IsPublic=public))["Id"]
    path = "/Playlists/" + identity
    for track in item_ids[1:]:
        client.request(path + "/Items?" + urlencode(dict(Ids=track)), "POST")
    metadata = client.request(path)
    assert metadata.get("OpenAccess", metadata.get("IsPublic")) is public
    assert metadata["ItemIds"] == item_ids
    assert isinstance(client.request(path + "/Users"), list)
    return dict(id=identity, title=title)


def members(client, user, playlist):
    parameters = dict(UserId=user, StartIndex=0, Limit=60, EnableTotalRecordCount="true")
    page = client.request(f"/Playlists/{playlist['id']}/Items?" + urlencode(parameters))
    assert page["StartIndex"] == 0 and page["TotalRecordCount"] == len(page["Items"])
    return [dict(id=row["Id"], type=row["Type"], entry=row["PlaylistItemId"]) for row in page["Items"]]


class PlayingAudioRelay(PLAYLIST["PlaylistRelay"]):
    def exchange(self):
        if self.path in {"/fixture/stale-private", "/fixture/deny-readback", "/fixture/lists"}:
            if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            if self.path == "/fixture/lists":
                if self.command != "GET":
                    return self.reply(404)
                return self.reply(200, json.dumps(self.server.lists()).encode())
            if self.command != "POST":
                return self.reply(404)
            if self.path == "/fixture/stale-private":
                self.server.open_stale()
            else:
                self.server.deny_readback = True
            return self.reply(200, json.dumps(self.server.snapshot()).encode())
        return super().exchange()

    def request_rejection(self, path, query, body):
        fixture = self.server
        if (self.command == "GET" and path == fixture.destination_members and fixture.deny_readback
                and fixture.receipt["writes"] and self.authorized()):
            fixture.deny_readback = False
            self.observe_response(path, query, body, 403)
            return 403
        if self.command == "POST" and path == fixture.destination_members and self.authorized():
            return None
        return super().request_rejection(path, query, body)

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if self.command == "POST" and path.startswith("/Playlists/"):
            parameters = parse_qs(urlsplit(self.path).query)
            with self.server.lock:
                self.server.receipt["writes"].append(dict(path=path, items=parameters.get("Ids", []),
                                                          authorized=self.authorized(), status=status))

    def record(self, path, payload, status):
        ALBUM["BrowsingRelay"].record(self, path, payload, status)

    do_GET = do_POST = do_HEAD = do_PUT = do_DELETE = do_PATCH = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--resources", type=Path, required=True)
    args = parser.parse_args()
    os.environ["MOONFIN_TEST_STOCK_CONTAINER_IDS"] = str(args.resources)

    with ExitStack() as cleanup:
        admin, address, viewer, user, _, album, tracks, movie = PLAYLIST["stock_catalog"](
            cleanup, ALBUM["VIEWER"], track_durations=(210, 90, 90)
        )
        docker = PLAYLIST["STOCK"]["LEAVE"]["docker"]
        stock = args.resources.read_text().strip()
        mounts = json.loads(docker("inspect", stock))[0]["Mounts"]
        checkout, = [Path(mount["Source"]).parent for mount in mounts if mount["Destination"] == "/config"]

        first, second, third = tracks
        destination = make_playlist(viewer, user, "Evening Music", [second, third, second])
        stale = make_playlist(viewer, user, "Recently Private Music", [third])
        mixed = make_playlist(viewer, user, "Mixed Audio and Video", [second, movie])
        public = make_playlist(viewer, user, "Public Music", [second], public=True)
        companion, companion_id, _ = PLAYLIST["STOCK"]["LEAVE"]["viewer"](
            admin, address, "playing-audio-playlist-peer", "JoinGroups"
        )
        peer = make_playlist(companion, companion_id, "Evening Music", [third, second])
        peers_and_owner = [(role, viewer, user, value) for role, value in (
            ("destination", destination), ("stale", stale), ("mixed", mixed), ("public", public)
        )] + [("peer", companion, companion_id, peer)]

        def membership():
            return {role: members(client, owner, value) for role, client, owner, value in peers_and_owner}

        initial = membership()

        def open_stale():
            path = "/Playlists/" + stale["id"]
            owners = viewer.request(path + "/Users")
            viewer.request(path, "POST", dict(Name=stale["title"], Ids=[third["Id"]], Users=owners, OpenAccess=True,
                                              IsPublic=True))
            metadata = viewer.request(path)
            assert metadata.get("OpenAccess", metadata.get("IsPublic")) is True
            assert members(viewer, user, stale) == initial["stale"]

        access_token = re.search(r'\bToken="([^"]+)"', viewer.authorization)[1]
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), PlayingAudioRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = user
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens, relay.lock = {access_token}, Lock()
        relay.deny_readback = False
        relay.destination_members = "/Playlists/" + destination["id"] + "/Items"
        relay.open_stale = open_stale
        relay.lists = membership
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], viewerID=user, album=album,
                             active=first["Id"], destination=destination, stale=stale, mixed=mixed, public=public, peer=peer,
                             initial=initial, writes=[], events=[], unexpectedWrites=[], playlistReads=[], artwork=[],
                             signedIn=[], stockContainer=stock, stockRoot=str(checkout), stockPort=urlsplit(address).port,
                             relayPort=relay.server_port)
        relay.receipt["signedIn"].append(ALBUM["VIEWER"])
        print(f"Stock Jellyfin {relay.receipt['version']} {stock}, ports {relay.receipt['stockPort']}/{relay.server_port}",
              flush=True)

        def snapshot():
            with relay.lock:
                return json.loads(json.dumps(relay.receipt))

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        endpoint = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, TEST_RUNNER_MOONFIN_PLAYING_AUDIO_PLAYLIST_URL=endpoint,
                   TEST_RUNNER_MOONFIN_PLAYING_AUDIO_PLAYLIST_KEY=relay.fixture_key,
                   TEST_RUNNER_MOONFIN_PLAYING_AUDIO_PLAYLIST_USER_ID=user,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_URL=endpoint, TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_USER=user,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_TOKEN=access_token)
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + SEED, "-only-testing:" + TEST,
            ], env=env, check=True)
        finally:
            args.receipt.write_text(json.dumps(dict(**snapshot(), final=membership()), indent=2) + "\n")

    summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                 "--path", str(args.result_bundle.resolve())]))
    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)


if __name__ == "__main__":
    main()
