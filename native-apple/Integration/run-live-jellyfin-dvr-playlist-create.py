#!/usr/bin/env python3
"""Verify one scoped native playlist creation using a completed stock Jellyfin DVR episode."""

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
from urllib.parse import parse_qs, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
EXISTING = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-dvr-playlist.py"))
SERIES, WATCHED, ACTIVE, DVR = (EXISTING[key] for key in ("SERIES", "WATCHED", "ACTIVE", "DVR"))
TEST = "MoonbaseIncompleteRecordingsUITests/testStockJellyfinCreatesOnePrivatePlaylistWithItsExactCompletedDVRRecording"
NAME = "Private DVR Episode Queue"


class CreateRelay(SERIES["LIBRARY"]["LibraryRelay"]):
    def exchange(self):
        route = urlsplit(self.path)
        server = self.server
        if route.path in {"/fixture/state", "/fixture/deny-recording", "/fixture/withhold-receipt"}:
            action = route.path.rsplit("/", 1)[1]
            if (self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key
                    or self.command != ("GET" if action == "state" else "POST")):
                return self.reply(404)
            if action != "state":
                with server.lock:
                    server.mode = action
            snapshot = server.stock_snapshot()
            with server.lock:
                response = json.dumps(dict(**server.receipt, **snapshot)).encode()
            return self.reply(200, response)
        return super().exchange()

    def is_authorized(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return bool(token and token[1] in self.server.tokens)

    def record(self, path, query, status, payload=None):
        payload = payload or {}
        server = self.server
        viewer = server.viewer_id if path.startswith(server.viewer_items) else (query.get("userid") or payload.get("UserId"))
        with server.lock:
            server.receipt["events"].append(dict(
                method=self.command, path=path, status=status, authorized=self.is_authorized(),
                viewer=viewer, ordered=query.get("startindex") == "0" and query.get("enabletotalrecordcount") == "true",
                name=payload.get("Name"), ids=payload.get("Ids"), isPublic=payload.get("IsPublic"),
            ))

    def catalog_rejection(self, path, query):
        server = self.server
        if self.command != "GET":
            return None
        if path == server.recording_path and server.mode == "deny-recording":
            self.record(path, query, 403)
            return 403
        with server.lock:
            withhold = (server.mode == "withhold-receipt" and server.created_id
                        and path == f"/Playlists/{server.created_id}/Items" and not server.readback_withheld)
            if withhold:
                server.readback_withheld = True
        if withhold:
            self.record(path, query, 503)
            return 503
        return None

    def request_rejection(self, path, query, body):
        server = self.server
        if self.command == "POST" and path == "/Playlists":
            payload = json.loads(body or b"{}")
            expected = dict(Name=NAME, UserId=server.viewer_id, IsPublic=False, Ids=[server.receipt["recording"]])
            if self.is_authorized() and payload == expected and server.mode == "withhold-receipt" and not server.created_id:
                return None
            self.record(path, query, 403, payload)
            return 403
        return None

    def observe_response(self, path, query, body, status):
        server = self.server
        creates = self.command == "POST" and path == "/Playlists"
        if creates or (self.command == "GET" and (path in server.seed_paths or path.startswith("/Playlists/")
                                                 or path == server.viewer_items + str(server.created_id))):
            self.record(path, query, status, json.loads(body) if creates else None)
        with server.lock:
            if path.startswith(("/Sessions/Playing", "/LiveStreams/", "/Videos/")) or path.endswith(("/PlaybackInfo", ".m3u8")):
                server.receipt["playback"].append(path)
            if self.command in {"POST", "DELETE", "PUT", "PATCH"} and not creates and path.startswith(
                ("/UserItems/", "/UserPlayedItems", "/UserFavoriteItems", "/LiveTv/Timers",
                 "/LiveTv/SeriesTimers", "/LiveTv/Recordings", "/Playlists", "/Collections")
            ):
                server.receipt["otherWrites"].append(path)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        if self.command == "POST" and urlsplit(self.path).path == "/Playlists" and 200 <= status < 300:
            with self.server.lock:
                self.server.created_id = json.loads(body)["Id"]
        return super().reply(status, body, content_type, headers)

    do_GET = do_POST = do_HEAD = do_DELETE = exchange


def peer_status(peer, route):
    try:
        peer.request(route)
    except RuntimeError as failure:
        status = re.search(r" returned HTTP (\d+)$", str(failure))
        if not status:
            raise
        return int(status[1])
    return 200


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Dedicated iPhone or Apple TV simulator.")
    parser.add_argument("--platform", choices=("iphone", "tvos"), required=True)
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
        saved, _ = WATCHED["GUIDE"]["completed_recording"](
            admin, admin_id, viewer, user, programme_title=WATCHED["SERIES"], episode_title=WATCHED["EPISODE"],
        )
        sibling = SERIES["sibling_episode"](root, admin, viewer, user, saved)
        assert saved["Type"] == "Episode" and saved.get("Status") in (None, "Completed") and not saved.get("TimerId")
        playlist, memberships = (EXISTING[key] for key in ("playlist", "members"))
        existing = playlist(viewer, user, "Existing Private DVR", sibling["Id"])
        public_list = playlist(viewer, user, "Existing Public DVR", sibling["Id"], public=True)
        peer_list = playlist(peer, peer_id, "Existing Peer DVR", sibling["Id"])
        watched_runner = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-recording-watched.py"))
        live = watched_runner["start_live"](admin, admin_id, viewer, user)
        original = (memberships(viewer, user, existing), memberships(viewer, user, public_list),
                    memberships(peer, peer_id, peer_list))
        initial_opens = ACTIVE["docker"]("logs", tuner).count("Opened tuner channel")
        assert initial_opens == 2 and all(len(rows) == 1 and rows[0]["id"] == sibling["Id"] for rows in original)

        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), CreateRelay))
        relay.upstream = urlsplit(address)
        relay.lock = Lock()
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.viewer_id = user
        relay.tokens = {token}
        relay.mode = "allow"
        relay.created_id = None
        relay.readback_withheld = False
        relay.viewer_items = f"/Users/{user}/Items/"
        relay.recording_path = "/LiveTv/Recordings/" + saved["Id"]
        relay.seed_paths = {relay.recording_path, *(relay.viewer_items + saved[key] for key in ("Id", "SeriesId", "SeasonId"))}
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], viewer=user, recording=saved["Id"],
            title=saved["Name"], series=saved["SeriesId"], season=saved["SeasonId"], existing=existing, publicList=public_list,
            peerList=peer_list, events=[], playback=[], otherWrites=[])

        def snapshot():
            with relay.lock:
                destination = relay.created_id
            created = None
            if destination:
                path = f"/Playlists/{destination}"
                item = viewer.request(relay.viewer_items + destination)
                metadata = viewer.request(path)
                owners = viewer.request(path + "/Users")
                created = dict(id=item["Id"], name=item["Name"], isPublic=metadata.get("OpenAccess", metadata.get("IsPublic")),
                    ownerAuthorized=isinstance(owners, list), peerStatus=peer_status(peer, path + "/Users"),
                    members=memberships(viewer, user, destination))
            exact_live = WATCHED["detail"](viewer, user, live["Id"])
            assert exact_live["Id"] == live["Id"] and exact_live["TimerId"] == live["TimerId"]
            outside = (memberships(viewer, user, existing), memberships(viewer, user, public_list),
                       memberships(peer, peer_id, peer_list))
            return dict(created=created, existingPreserved=outside == original, liveTitle=exact_live["Name"],
                        liveStatus=exact_live["Status"], liveTimer=exact_live["TimerId"],
                        tunerOpens=ACTIVE["docker"]("logs", tuner).count("Opened tuner channel"))

        relay.stock_snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, TEST_RUNNER_MOONFIN_DVR_CREATE_URL=url, TEST_RUNNER_MOONFIN_DVR_CREATE_PASSWORD=password,
                   TEST_RUNNER_MOONFIN_DVR_CREATE_KEY=relay.fixture_key, TEST_RUNNER_MOONFIN_DVR_CREATE_NAME=NAME)
        if args.platform == "tvos":
            tests = (ACTIVE["TV_SEED"], "MoonfinNativeTVUITests/" + TEST)
            scheme = "MoonfinNativeTV"
            env.update(TEST_RUNNER_MOONFIN_ACTIVE_DVR_URL=url,
                       TEST_RUNNER_MOONFIN_ACTIVE_DVR_USER_ID=user, TEST_RUNNER_MOONFIN_ACTIVE_DVR_TOKEN=token)
        else:
            tests = ("MoonfinNativeUITests/" + TEST,)
            scheme = "MoonfinNative"
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data.resolve()),
                "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", *("-only-testing:" + test for test in tests),
            ], env=env).returncode
        finally:
            final = snapshot()
            args.receipt.write_text(json.dumps(dict(**relay.receipt, **final, initialTunerOpens=initial_opens), indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
            ]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
            assert relay.readback_withheld and final["existingPreserved"] and final["liveStatus"] == "InProgress"
            assert initial_opens == final["tunerOpens"] and not relay.receipt["playback"] and not relay.receipt["otherWrites"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
