#!/usr/bin/env python3
"""Verify a completed native DVR episode adds exactly once to an owned private playlist."""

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
SERIES = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-recording-series.py"))
WATCHED, ACTIVE, DVR = (SERIES[key] for key in ("WATCHED", "ACTIVE", "DVR"))
IPHONE_TEST = WATCHED["TEST_SUITE"] + "testStockJellyfinAddsOnlyTheExactCompletedDVRRecordingToAnOwnedPrivatePlaylist"
TV_TEST = ("MoonfinNativeTVUITests/MoonbaseIncompleteRecordingsUITests/"
           "testAppleTVRemoteAddsOnlyItsExactCompletedDVRRecordingToAnOwnedPrivatePlaylist")


def playlist(client, user, title, seed, public=False):
    item = client.request("/Playlists", "POST", dict(Name=title, Ids=[seed], UserId=user, IsPublic=public))
    metadata = client.request("/Playlists/" + item["Id"])
    assert metadata.get("OpenAccess", metadata.get("IsPublic")) is public
    assert isinstance(client.request("/Playlists/" + item["Id"] + "/Users"), list)
    return item["Id"]


def members(client, user, item):
    query = urlencode(dict(UserId=user, StartIndex=0, Limit=60, EnableTotalRecordCount="true"))
    page = client.request(f"/Playlists/{item}/Items?" + query)
    assert page["StartIndex"] == 0 and page["TotalRecordCount"] == len(page["Items"])
    return [dict(id=row["Id"], type=row["Type"], series=row["SeriesId"], season=row["SeasonId"],
                 entry=row.get("PlaylistItemId")) for row in page["Items"]]


class PlaylistRelay(SERIES["LIBRARY"]["LibraryRelay"]):
    def exchange(self):
        route = urlsplit(self.path)
        server = self.server
        if route.path in {"/fixture/state", "/fixture/allow", "/fixture/deny-recording", "/fixture/stale-private",
                          "/fixture/verify-after-add"}:
            action = route.path.rsplit("/", 1)[-1]
            if (self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key
                    or self.command != ("GET" if action == "state" else "POST")):
                return self.reply(404)
            if action != "state":
                server.mode = action
            stock = server.read_state()
            with server.lock:
                result = json.dumps(dict(**server.receipt, **stock)).encode()
            return self.reply(200, result)
        if self.command == "GET" and route.path == server.playlist_path and server.mode == "stale-private":
            query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
            self.record(route.path, query, 200, stale_visibility=True)
            return self.reply(200, b'{"OpenAccess":true,"IsPublic":true}')
        if self.command == "GET" and route.path == server.playlist_path + "/Items":
            with server.lock:
                withhold = server.mode == "verify-after-add" and server.add_accepted and not server.readback_withheld
                if withhold:
                    server.readback_withheld = True
            if withhold:
                query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
                self.record(route.path, query, 503)
                return self.reply(503)
        return super().exchange()

    def catalog_rejection(self, path, query):
        if self.command == "GET" and path == self.server.episode_path and self.server.mode == "deny-recording":
            self.record(path, query, 403)
            return 403
        return None

    def request_rejection(self, path, query, body):
        if self.command == "POST" and path.startswith("/Playlists"):
            if not (path == self.server.playlist_path + "/Items" and self.authorized()
                    and query.get("ids") == self.server.receipt["recording"]):
                self.record(path, query, 403)
                return 403
        return None

    def authorized(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return bool(token and token[1] in self.server.tokens)

    def record(self, path, query, status, stale_visibility=False):
        with self.server.lock:
            self.server.receipt["events"].append(dict(method=self.command, path=path, status=status,
                authorized=self.authorized(), viewer=(self.server.viewer_id if path.startswith(
                    f"/Users/{self.server.viewer_id}/Items/") else query.get("userid")), item=query.get("ids"),
                ordered=query.get("startindex") == "0" and query.get("enabletotalrecordcount") == "true",
                staleVisibility=stale_visibility))

    def observe_response(self, path, query, body, status):
        server = self.server
        if (self.command == "GET" and (path in server.seed_paths or path.startswith("/Playlists/"))) or (
                self.command == "POST" and path.startswith("/Playlists")):
            self.record(path, query, status)
        with server.lock:
            if self.command == "POST" and path == server.playlist_path + "/Items" and 200 <= status < 300:
                server.add_accepted = True
            if path.startswith(("/Sessions/Playing", "/LiveStreams/", "/Videos/")) or path.endswith(("/PlaybackInfo", ".m3u8")):
                server.receipt["playback"].append(path)
            if self.command in {"POST", "DELETE", "PUT", "PATCH"} and (
                    path.startswith(("/UserItems/", "/UserPlayedItems", "/UserFavoriteItems", "/LiveTv/Timers",
                                     "/LiveTv/Recordings", "/LiveTv/SeriesTimers"))
                    or (path.startswith("/Playlists") and path != server.playlist_path + "/Items")):
                server.receipt["otherWrites"].append(path)

    do_GET = do_POST = do_HEAD = do_DELETE = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Dedicated iPhone or Apple TV simulator.")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with ExitStack() as cleanup:
        root, tuner, address = ACTIVE["stock_dvr_server"](cleanup, WATCHED["prepare_episode"])
        admin = DVR["Jellyfin"](address)
        admin_id = DVR["initialize_server"](admin, secrets.token_urlsafe(18))
        viewer, user, password, token = ACTIVE["authorize_viewer"](admin, address)
        peer, peer_id, _, _ = ACTIVE["authorize_viewer"](admin, address, name="dvr-peer")
        recording, _ = WATCHED["GUIDE"]["completed_recording"](
            admin, admin_id, viewer, user, programme_title=WATCHED["SERIES"], episode_title=WATCHED["EPISODE"],
        )
        sibling = SERIES["sibling_episode"](root, admin, viewer, user, recording)
        owned = playlist(viewer, user, "Private DVR Watchlist", sibling["Id"])
        public = playlist(viewer, user, "Public DVR Watchlist", sibling["Id"], public=True)
        peer_list = playlist(peer, peer_id, "Peer DVR Watchlist", sibling["Id"])
        initial = members(viewer, user, owned)
        assert len(initial) == 1 and initial[0]["id"] == sibling["Id"]
        outside = members(viewer, user, public), members(peer, peer_id, peer_list)
        assert recording["Type"] == "Episode" and recording["SeriesId"] == sibling["SeriesId"] and recording["SeasonId"] == sibling["SeasonId"]
        assert recording.get("Status") in (None, "Completed") and not recording.get("TimerId")
        tests = (IPHONE_TEST,)
        scheme = "MoonfinNative"
        live = None
        if args.platform == "tvos":
            tv = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-recording-watched.py"))
            live = tv["start_live"](admin, admin_id, viewer, user)
            tests = (ACTIVE["TV_SEED"], TV_TEST)
            scheme = "MoonfinNativeTV"
        initial_opens = ACTIVE["docker"]("logs", tuner).count("Opened tuner channel")

        def read_state():
            result = dict(members=members(viewer, user, owned),
                          tunerOpens=ACTIVE["docker"]("logs", tuner).count("Opened tuner channel"))
            if live:
                exact = WATCHED["detail"](viewer, user, live["Id"])
                assert exact["Id"] == live["Id"] and exact["TimerId"] == live["TimerId"]
                result.update(liveTitle=exact["Name"], liveStatus=exact["Status"], liveTimer=exact["TimerId"])
            return result

        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), PlaylistRelay))
        relay.upstream = urlsplit(address)
        relay.lock = Lock()
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.viewer_id = user
        relay.tokens = {token}
        relay.mode = "allow"
        relay.add_accepted = False
        relay.readback_withheld = False
        relay.episode_path = "/LiveTv/Recordings/" + recording["Id"]
        relay.playlist_path = "/Playlists/" + owned
        viewer_items = f"/Users/{user}/Items/"
        relay.seed_paths = {relay.episode_path, *(viewer_items + recording[key] for key in ("Id", "SeriesId", "SeasonId"))}
        relay.read_state = read_state
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], viewer=user,
            recording=recording["Id"], title=recording["Name"], series=recording["SeriesId"], season=recording["SeasonId"],
            playlist=owned, publicPlaylist=public, peerPlaylist=peer_list, initial=initial, events=[], playback=[], otherWrites=[])
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, TEST_RUNNER_MOONFIN_DVR_PLAYLIST_URL=url,
                   TEST_RUNNER_MOONFIN_DVR_PLAYLIST_PASSWORD=password, TEST_RUNNER_MOONFIN_DVR_PLAYLIST_KEY=relay.fixture_key)
        if live:
            env.update(TEST_RUNNER_MOONFIN_ACTIVE_DVR_URL=url,
                       TEST_RUNNER_MOONFIN_ACTIVE_DVR_USER_ID=user, TEST_RUNNER_MOONFIN_ACTIVE_DVR_TOKEN=token)
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data.resolve()),
                "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", *("-only-testing:" + test for test in tests),
            ], env=env).returncode
        finally:
            final = read_state()
            preserved = outside == (members(viewer, user, public), members(peer, peer_id, peer_list))
            with relay.lock:
                args.receipt.write_text(json.dumps(dict(**relay.receipt, **final, outsidePreserved=preserved,
                                                        initialTunerOpens=initial_opens), indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
            ]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
            assert preserved and initial_opens == final["tunerOpens"] == (2 if live else 1)
            if live:
                assert final["liveStatus"] == "InProgress" and relay.readback_withheld
            assert not relay.receipt["playback"] and not relay.receipt["otherWrites"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
