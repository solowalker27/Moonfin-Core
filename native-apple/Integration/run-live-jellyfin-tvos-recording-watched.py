#!/usr/bin/env python3
"""Verify the two standalone Apple TV recording Watched actions against stock Jellyfin."""

import argparse
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path, PurePosixPath
import re
import runpy
import secrets
import subprocess
from threading import Lock, Thread
from urllib.parse import parse_qs, urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
SERIES = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-recording-series.py"))
WATCHED, ACTIVE, DVR = (SERIES[key] for key in ("WATCHED", "ACTIVE", "DVR"))
GUIDE = WATCHED["GUIDE"]
TEST = ("MoonfinNativeTVUITests/MoonbaseIncompleteRecordingsUITests/"
        "testAppleTVRemoteTogglesOnlyTheExactCompletedRecordingWatchedStatus")
BOOKMARK = 170_000_000


def start_live(admin, admin_id, viewer, user):
    query = "?" + urlencode(dict(UserId=admin_id))
    airing, = [row for row in admin.request("/LiveTv/Programs" + query)["Items"] if row["Name"] == GUIDE["LIVE_TITLE"]]
    defaults = admin.request("/LiveTv/Timers/Defaults?" + urlencode(dict(ProgramId=airing["Id"])))
    defaults.update(PrePaddingSeconds=0, PostPaddingSeconds=0)
    assert defaults["ProgramId"] == airing["Id"]
    admin.request("/LiveTv/Timers", "POST", defaults)

    def recorder():
        listing = viewer.request("/LiveTv/Recordings?" + urlencode(dict(UserId=user, IsInProgress="true")))["Items"]
        ready = [row for row in listing if row["Name"] == GUIDE["LIVE_TITLE"] and row.get("TimerId")]
        if len(ready) != 1:
            return None
        detail = WATCHED["detail"](viewer, user, ready[0]["Id"])
        return detail if detail.get("Status") == "InProgress" and detail.get("Path") else None

    return ACTIVE["wait_for"](recorder, "The separate synthetic DVR airing did not start.")


def user_data(item):
    data = item.get("UserData") or {}
    return dict(watched=data.get("Played"), bookmark=data.get("PlaybackPositionTicks"), favorite=data.get("IsFavorite"))


class WatchedRelay(SERIES["LIBRARY"]["LibraryRelay"]):
    def exchange(self):
        path = urlsplit(self.path).path
        server = self.server
        if path in {"/fixture/state", "/fixture/deny-recording", "/fixture/allow-recording"}:
            expected = "GET" if path.endswith("/state") else "POST"
            if self.command != expected or self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
                return self.reply(404)
            if path.endswith("/deny-recording"):
                server.denied = True
            elif path.endswith("/allow-recording"):
                server.denied = False
            snapshot = server.stock_snapshot()
            with server.lock:
                return self.reply(200, json.dumps(dict(**server.receipt, **snapshot)).encode())
        return super().exchange()

    def catalog_rejection(self, path, query):
        server = self.server
        if path == server.recording_path and self.command == "GET" and server.denied:
            self.observe_response(path, query, None, 403)
            return 403
        return None

    def request_rejection(self, path, query, body):
        if path.startswith("/UserPlayedItems/") and self.command in {"POST", "DELETE"}:
            if path == self.server.watched_path and self.authorized():
                return None
            self.observe_response(path, query, body, 403)
            return 403
        return None

    def authorized(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return bool(token and token[1] in self.server.tokens)

    def observe_response(self, path, query, body, status):
        server = self.server
        with server.lock:
            if path.startswith(("/Sessions/Playing", "/LiveStreams/", "/Videos/")) or path.endswith(("/PlaybackInfo", ".m3u8")):
                server.receipt["playback"].append(path)
            if self.command in {"POST", "DELETE", "PUT", "PATCH"} and path.startswith((
                "/LiveTv/Recordings", "/LiveTv/Timers", "/LiveTv/SeriesTimers", "/UserFavoriteItems", "/UserItems",
            )):
                server.receipt["otherWrites"].append(path)
            if path.startswith("/UserPlayedItems/") and self.command in {"POST", "DELETE"}:
                server.receipt["events"].append(dict(action=self.command, item=path.rsplit("/", 1)[-1], status=status,
                    viewer=server.viewer_id if self.authorized() else "", authorized=self.authorized(), watched=None))
            if path == server.recording_path and self.command == "GET" and status != 200:
                server.receipt["events"].append(dict(action="GET", item=path.rsplit("/", 1)[-1], status=status,
                    viewer=query.get("userid", ""), authorized=self.authorized(), watched=None))

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        if self.command == "GET" and route.path == self.server.recording_path and status == 200:
            user = parse_qs(route.query).get("UserId", [""])[0]
            recording = json.loads(body)
            with self.server.lock:
                self.server.receipt["events"].append(dict(action="GET", item=recording.get("Id"), status=status,
                    viewer=user, authorized=self.authorized(), watched=user_data(recording)["watched"]))
        return super().reply(status, body, content_type, headers)

    do_GET = do_POST = do_HEAD = do_DELETE = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Dedicated Apple TV simulator.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with ExitStack() as cleanup:
        root, tuner, address = ACTIVE["stock_dvr_server"](cleanup, WATCHED["prepare_episode"])
        admin = DVR["Jellyfin"](address)
        admin_id = DVR["initialize_server"](admin, secrets.token_urlsafe(18))
        viewer, user, _, token = ACTIVE["authorize_viewer"](admin, address)
        peer, peer_id, _, _ = ACTIVE["authorize_viewer"](admin, address, name="dvr-peer")
        selected, _ = GUIDE["completed_recording"](admin, admin_id, viewer, user, programme_title=WATCHED["SERIES"],
                                                 episode_title=WATCHED["EPISODE"])
        neighbor = SERIES["sibling_episode"](root, admin, viewer, user, selected)
        assert selected["Type"] == neighbor["Type"] == "Episode" and selected["Id"] != neighbor["Id"]
        target = selected["Id"]
        user_data_route = f"/UserItems/{target}/UserData"
        assert (selected.get("RunTimeTicks") or 0) > BOOKMARK
        viewer.request(user_data_route, "POST", {"PlaybackPositionTicks": BOOKMARK})
        viewer.request(f"/UserItems/{neighbor['Id']}/UserData", "POST", {"PlaybackPositionTicks": 70_000_000})
        peer.request(user_data_route, "POST", {"PlaybackPositionTicks": 110_000_000})
        peer.request(f"/UserPlayedItems/{target}", "POST")
        peer.request(f"/UserPlayedItems/{neighbor['Id']}", "POST")

        live = start_live(admin, admin_id, viewer, user)
        live_path = root / "config" / PurePosixPath(live["Path"]).relative_to("/config")
        file = root / "config" / PurePosixPath(selected["Path"]).relative_to("/config")
        assert live_path.is_file() and file.is_file() and selected.get("TimerId") is None

        def snapshot():
            active = WATCHED["detail"](viewer, user, live["Id"])
            timer = admin.request("/LiveTv/Timers/" + live["TimerId"])
            assert active["TimerId"] == timer["Id"] == live["TimerId"]
            return dict(owner=user_data(WATCHED["detail"](viewer, user, target)),
                peer=user_data(WATCHED["detail"](peer, peer_id, target)),
                neighborOwner=user_data(WATCHED["detail"](viewer, user, neighbor["Id"])),
                neighborPeer=user_data(WATCHED["detail"](peer, peer_id, neighbor["Id"])),
                live=user_data(active), liveTimer=timer["Id"], liveStatus=timer["Status"], liveBytes=live_path.stat().st_size,
                tunerOpens=ACTIVE["docker"]("logs", tuner).count("Opened tuner channel"))

        before = snapshot()
        assert before["owner"]["watched"] is False and before["owner"]["bookmark"] == BOOKMARK
        assert before["peer"]["watched"] is True and before["peer"]["bookmark"] == 0
        assert before["liveStatus"] == "InProgress" and before["tunerOpens"] == 2

        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), WatchedRelay))
        relay.upstream = urlsplit(address)
        relay.lock = Lock()
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.viewer_id = user
        relay.tokens = {token}
        relay.denied = False
        relay.recording_path = "/LiveTv/Recordings/" + target
        relay.watched_path = "/UserPlayedItems/" + target
        relay.stock_snapshot = snapshot
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], viewer=user, recording=target,
            title=selected["Name"], neighbor=neighbor["Id"], liveTitle=live["Name"], events=[], playback=[], otherWrites=[])
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, TEST_RUNNER_MOONFIN_TV_DVR_WATCHED_URL=url,
            TEST_RUNNER_MOONFIN_TV_DVR_WATCHED_KEY=relay.fixture_key, TEST_RUNNER_MOONFIN_ACTIVE_DVR_URL=url,
            TEST_RUNNER_MOONFIN_ACTIVE_DVR_USER_ID=user, TEST_RUNNER_MOONFIN_ACTIVE_DVR_TOKEN=token)
        tests = (ACTIVE["TV_SEED"], TEST)
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNativeTV",
                "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data.resolve()),
                "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", *("-only-testing:" + test for test in tests),
            ], env=env).returncode
        finally:
            after = snapshot()
            with relay.lock:
                args.receipt.write_text(json.dumps(dict(**relay.receipt, before=before, after=after), indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
            ]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
            assert not relay.receipt["playback"] and not relay.receipt["otherWrites"]
            assert after["owner"]["watched"] is False and after["owner"]["bookmark"] == 0
            assert after["liveBytes"] > before["liveBytes"]
            for key in ("peer", "neighborOwner", "neighborPeer", "live", "liveTimer", "liveStatus", "tunerOpens"):
                assert after[key] == before[key]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
