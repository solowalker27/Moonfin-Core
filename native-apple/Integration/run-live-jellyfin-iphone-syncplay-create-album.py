#!/usr/bin/env python3
"""Verify an iPhone or Apple TV Jellyfin album player's exact SyncPlay creation handoff."""

from contextlib import ExitStack
from pathlib import Path
import argparse
from http.server import ThreadingHTTPServer
import json
import os
import re
import runpy
import secrets
import subprocess
import tempfile
from threading import Event, Lock, Thread
from urllib.parse import urlencode, urlsplit
from urllib.request import Request, urlopen
from urllib.error import HTTPError

NATIVE = Path(__file__).resolve().parents[1]
LEAVE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-syncplay-leave.py"))
QUEUE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-syncplay-queue.py"))
ALBUM = "SyncPlay Identity Album"
MUSIC_LIBRARY = "SyncPlay Music"
ARTIST = "Fixture Artist"
TRACKS = ("Alpha Tone", "Beta Tone", "Gamma Tone")
VIEWER = "album-viewer"
NEIGHBOR = "neighbor-owner"
GUEST = "audience-viewer"
OTHER_GROUP = "Existing Neighbor Group"
NEW_GROUP = "Share This Album"
NEW, SET_QUEUE, LEAVE_GROUP = "/SyncPlay/New", "/SyncPlay/SetNewQueue", "/SyncPlay/Leave"
PHONE_TEST = "MoonfinNativeUITests/SyncPlayAlbumCreationUITests/testStockJellyfinCreatesGroupFromExactPlayingIPhoneAlbum"
TV_TEST = "MoonfinNativeTVUITests/TVSyncPlayAlbumCreationUITests/testAppleTVCreatesSyncPlayFromTheExactPlayingAlbum"
TV_SEED = "MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVJellyfinSyncPlayGuest"


def json_post(client, path, body=None):
    request = Request(client.address + path, data=json.dumps(body).encode() if body is not None else b"",
                      headers={"Authorization": client.authorization, "Content-Type": "application/json"}, method="POST")
    try:
        with urlopen(request, timeout=12) as response:
            return response.status
    except HTTPError as caught:
        return caught.code


def group_rows(client):
    return {row["GroupId"]: {"group": row["GroupId"], "name": row["GroupName"],
                            "participants": row["Participants"], "state": row["State"]}
            for row in client.request("/SyncPlay/List")}


def stock(cleanup, viewer_name=VIEWER, first_track_duration=150, *, remaining_track_duration=150,
          chaptered_first_track=False, encoded_album=False, prepare_media=None, resources=None):
    root = Path(cleanup.enter_context(tempfile.TemporaryDirectory(prefix="moonfin-stock-syncplay-album-")))
    album_folder = root / "media" / ARTIST / ALBUM
    album_folder.mkdir(parents=True)
    (root / "config").mkdir()
    (root / "cache").mkdir()
    chapters = root / "first-track.ffmetadata"
    if chaptered_first_track:
        first_track_end = first_track_duration * 1000
        chapters.write_text(
            ";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=17000\ntitle=Opening Signal\n"
            "[CHAPTER]\nTIMEBASE=1/1000\nSTART=17000\nEND=39000\ntitle=Middle Signal\n"
            f"[CHAPTER]\nTIMEBASE=1/1000\nSTART=39000\nEND={first_track_end}\ntitle=Final Signal\n")
    for number, (title, frequency) in enumerate(zip(TRACKS, (433, 509, 613)), start=1):
        duration = first_track_duration if number == 1 else remaining_track_duration
        chapter_map = ["-f", "ffmetadata", "-i", str(chapters), "-map_chapters", "1"] if chaptered_first_track and number == 1 else []
        media_format = ["-c:a", "libopus", "-b:a", "96k"] if encoded_album else [
            "-c:a", "aac", "-b:a", "96k", "-movflags", "+faststart"]
        extension = "ogg" if encoded_album else "m4a"
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
                        f"sine=frequency={frequency}:duration={duration}", *chapter_map, "-metadata", f"title={title}",
                        "-metadata", f"artist={ARTIST}", "-metadata", f"album_artist={ARTIST}",
                        "-metadata", f"album={ALBUM}", "-metadata", f"track={number}/3", *media_format,
                        str(album_folder / f"{number:02d} - {title}.{extension}")], check=True)
    if prepare_media is not None:
        prepare_media(album_folder)
    docker = LEAVE["docker"]
    container = docker("run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
        "--mount", f"type=bind,source={root / 'config'},target=/config",
        "--mount", f"type=bind,source={root / 'cache'},target=/cache",
        "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
        "ghcr.io/jellyfin/jellyfin:12.4")
    cleanup.callback(docker, "stop", container)
    address = "http://" + docker("port", container, "8096/tcp")
    if resources is not None:
        resources.update(container=container, temporary=str(root), stockPort=urlsplit(address).port)
        print("Owned stock album resources: " + json.dumps(resources), flush=True)
    admin = LEAVE["LIVE"]["Jellyfin"](address)
    LEAVE["DVR"]["initialize_server"](admin, secrets.token_urlsafe(18))
    admin.add_library(MUSIC_LIBRARY, "music", "/media")
    viewer, viewer_id, password = LEAVE["viewer"](admin, address, viewer_name, "CreateAndJoinGroups")
    neighbor, _, _ = LEAVE["viewer"](admin, address, NEIGHBOR, "CreateAndJoinGroups")
    guest, _, _ = LEAVE["viewer"](admin, address, GUEST, "JoinGroups")
    assert 200 <= json_post(neighbor, "/SyncPlay/New", {"GroupName": OTHER_GROUP}) < 300
    other, = group_rows(neighbor)
    admin.request("/Library/Refresh", "POST")
    album_query = urlencode(dict(Recursive="true", IncludeItemTypes="MusicAlbum", SearchTerm=ALBUM))

    def visible_album():
        rows = viewer.request(f"/Users/{viewer_id}/Items?{album_query}")["Items"]
        if len(rows) == 1 and rows[0]["Name"] == ALBUM:
            return rows[0]

    album = QUEUE["wait_for"](visible_album, "Stock did not index the exact synthetic audio album.", timeout=50)
    track_query = urlencode(dict(ParentId=album["Id"], IncludeItemTypes="Audio", SortBy="IndexNumber"))

    def visible_tracks():
        rows = viewer.request(f"/Users/{viewer_id}/Items?{track_query}")["Items"]
        if [row["Name"] for row in rows] == list(TRACKS):
            return rows

    rows = QUEUE["wait_for"](visible_tracks, "Stock did not index the authorized album occurrence order.", timeout=30)
    library = next(entry["Id"] for entry in viewer.request(f"/Users/{viewer_id}/Views")["Items"]
                   if entry["Name"] == MUSIC_LIBRARY)
    return admin, address, viewer, viewer_id, password, guest, other, library, album["Id"], rows


class AlbumCreationRelay(QUEUE["QueueRelay"]):
    def exchange(self):
        fixture = self.server
        path = urlsplit(self.path).path
        if path.startswith("/fixture/"):
            action = path.rsplit("/", 1)[1]
            if (self.headers.get("X-Moonfin-Fixture-Key") != fixture.fixture_key
                    or self.command != ("GET" if action == "state" else "POST")):
                return self.reply(404)
            if action in {"deny-new", "deny-queue", "hold-queue"}:
                with fixture.lock:
                    assert fixture.group_id is None
                    fixture.phase = action
                    fixture.did_request_new = False
                    fixture.did_request_queue = False
                    if action == "hold-queue":
                        fixture.hold_match = {"reason": "NewPlaylist"}
            elif action == "release":
                fixture.release_queue.set()
            elif action not in {"state", "finish"}:
                return self.reply(404)
            snapshot = fixture.snapshot()
            if action == "finish":
                with fixture.lock:
                    fixture.receipt["stockAtFinish"] = snapshot["stock"]
            return self.reply(200, json.dumps(snapshot).encode())
        return super().exchange()

    def request_rejection(self, path, query, payload):
        fixture = self.server
        if self.command == "POST" and path in {NEW, SET_QUEUE, LEAVE_GROUP}:
            body = json.loads(payload or b"{}")
            with fixture.lock:
                authorized = self.authorized()
                if path == NEW:
                    allowed = (authorized and not fixture.did_request_new and fixture.group_id is None
                               and fixture.phase in {"deny-queue", "hold-queue"} and body == {"GroupName": NEW_GROUP})
                    fixture.did_request_new = True
                elif path == SET_QUEUE:
                    allowed = (authorized and fixture.group_id is not None and not fixture.did_request_queue
                               and fixture.phase == "hold-queue" and body.get("PlayingQueue") == fixture.track_ids
                               and body.get("PlayingItemPosition") == 1
                               and 100_000_000 <= body.get("StartPositionTicks", -1) <= 650_000_000
                               and set(body) == {"PlayingQueue", "PlayingItemPosition", "StartPositionTicks"})
                    fixture.did_request_queue = True
                else:
                    allowed = authorized and fixture.phase == "deny-queue" and fixture.group_id is not None and not body
            if not allowed:
                self.record(path, body, 403)
                return 403
        return super().request_rejection(path, query, payload)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        path = urlsplit(self.path).path
        fixture = self.server
        if self.command == "POST" and path == NEW and 200 <= status < 300:
            created = json.loads(body)
            assert created["GroupName"] == NEW_GROUP and created["Participants"] == [fixture.receipt["viewer"]]
            with fixture.lock:
                fixture.group_id = created["GroupId"]
                fixture.receipt["created"].append({"group": fixture.group_id, "phase": fixture.phase})
        return super().reply(status, body, content_type, headers)

    def observe_response(self, path, query, body, status):
        # Keep the existing stock websocket bridge, while only counting this handoff's requests.
        LEAVE["SyncPlayRelay"].observe_response(self, path, query, body, status)
        if self.command == "POST" and path == LEAVE_GROUP and 200 <= status < 300:
            with self.server.lock:
                self.server.group_id = None
        if self.command in {"POST", "PUT", "DELETE", "PATCH"} and not path.endswith("/PlaybackInfo") and path not in {
            NEW, SET_QUEUE, LEAVE_GROUP, "/Users/AuthenticateByName", "/Sessions/Capabilities", "/Sessions/Capabilities/Full",
            "/SyncPlay/Ready", "/SyncPlay/Buffering", "/SyncPlay/Ping",
            "/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped",
        }:
            with self.server.lock:
                self.server.receipt["otherWrites"].append(path)

    def record(self, path, payload, status):
        fixture = self.server
        with fixture.lock:
            fixture.receipt["events"].append(dict(path=path, status=status, authorized=self.authorized(),
                phase=fixture.phase, group=fixture.group_id, item=payload.get("ItemId"), ticks=payload.get("PositionTicks"),
                session=payload.get("PlaySessionId"), paused=payload.get("IsPaused"), occurrence=payload.get("PlaylistItemId"),
                items=payload.get("PlayingQueue"), index=payload.get("PlayingItemPosition"), position=payload.get("StartPositionTicks")))

    do_GET = do_POST = do_HEAD = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()

    apple_tv = args.platform == "tvos"
    viewer_name = "sync-guest" if apple_tv else VIEWER
    with ExitStack() as cleanup:
        fixture = stock(cleanup, viewer_name, first_track_duration=4 if apple_tv else 150)
        admin, address, viewer, viewer_id, password, _, other, library, album, tracks = fixture
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), AlbumCreationRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = viewer_id
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens = set()
        relay.lock = Lock()
        relay.release_queue = Event()
        relay.hold_match = {}
        relay.feature = "album"
        relay.refuse_leave = False
        relay.group_id = None
        relay.phase = "idle"
        relay.did_request_new = False
        relay.did_request_queue = False
        relay.track_ids = [row["Id"] for row in tracks]
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"],
                             viewer=viewer_name, other=other, album=album, albumTitle=ALBUM,
                             library=library, libraryTitle=MUSIC_LIBRARY, artist=ARTIST,
                             tracks=[{"id": row["Id"], "title": row["Name"]} for row in tracks],
                             newGroup=NEW_GROUP, created=[], events=[], otherWrites=[])

        def snapshot():
            current = group_rows(viewer)
            with relay.lock:
                return dict(**relay.receipt, stock=current)

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        cleanup.callback(relay.release_queue.set)
        relay_url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, TEST_RUNNER_MOONFIN_SYNCPLAY_ALBUM_URL=relay_url,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_ALBUM_PASSWORD=password,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_ALBUM_KEY=relay.fixture_key)
        scheme = "MoonfinNative"
        selectors = (PHONE_TEST,)
        if apple_tv:
            scheme = "MoonfinNativeTV"
            selectors = (TV_SEED, TV_TEST)
            token = re.search(r'\bToken="([^"]+)"', viewer.authorization)[1]
            relay.tokens.add(token)
            env.update(TEST_RUNNER_MOONFIN_SYNCPLAY_ALBUM_USER=viewer_id,
                       TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_URL=relay_url,
                       TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_USER=viewer_id,
                       TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_TOKEN=token)
        try:
            status = subprocess.run(["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", scheme, "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *("-only-testing:" + selector for selector in selectors),
            ], env=env).returncode
        finally:
            args.receipt.write_text(json.dumps(snapshot(), indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                         "--path", str(args.result_bundle.resolve())]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(selectors), 0, 0)
            assert not relay.receipt["otherWrites"] and relay.receipt["heldQueue"]["items"] == relay.track_ids
        return status


if __name__ == "__main__":
    raise SystemExit(main())
