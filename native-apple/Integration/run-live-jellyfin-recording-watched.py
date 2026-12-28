#!/usr/bin/env python3
"""Verify the ordinary viewer's completed recording Watched action on stock Jellyfin."""

import argparse
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path, PurePosixPath
import runpy
import secrets
import subprocess
from threading import Event, Lock, Thread
from urllib.parse import parse_qs, urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
GUIDE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-guide-watch.py"))
ACTIVE = GUIDE["ACTIVE"]
DVR = GUIDE["DVR"]
TEST = ("MoonfinNativeUITests/MoonbaseIncompleteRecordingsUITests/"
        "testStockJellyfinCompletedRecordingTogglesOnlyTheExactViewersWatchedState")


def detail(viewer, user, item):
    return viewer.request(f"/LiveTv/Recordings/{item}?" + urlencode({"UserId": user}))


class WatchedRelay(GUIDE["WatchRelay"]):
    def exchange(self):
        route = urlsplit(self.path)
        if route.path in ("/fixture/state", "/fixture/revoke-detail"):
            expected = "GET" if route.path == "/fixture/state" else "POST"
            if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key or self.command != expected:
                return self.reply(404)
            if route.path == "/fixture/revoke-detail":
                self.server.revoked.set()
                return self.reply(204)
            viewer, peer = self.server.read_watched()
            with self.server.lock:
                self.server.receipt.update(viewerPlayed=viewer, peerPlayed=peer)
        return super().exchange()

    def catalog_rejection(self, path, query):
        if (self.command == "GET" and self.server.revoked.is_set()
                and path == f"/LiveTv/Recordings/{self.server.receipt['recording']}"):
            return 403
        return super().catalog_rejection(path, query)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        parts = route.path.strip("/").split("/")
        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
        if len(parts) == 2 and parts[0] == "UserPlayedItems" and self.command in ("POST", "DELETE"):
            self.append({"phase": "playedWrite", "item": parts[1], "verb": self.command, "status": status,
                         "authorized": self.authorized(query),
                         "played": json.loads(body).get("Played") if status == 200 else None})
        return super().reply(status, body, content_type, headers)

    do_GET = do_POST = do_HEAD = do_DELETE = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--mode", choices=("accept", "revoked"), default="accept")
    parser.add_argument("--derived-data", required=True, type=Path)
    parser.add_argument("--result-bundle", required=True, type=Path)
    options = parser.parse_args()
    if options.result_bundle.exists():
        parser.error("--result-bundle must be a new path.")

    with ExitStack() as cleanup:
        root, tuner, address = ACTIVE["stock_dvr_server"](cleanup, lambda media: GUIDE["prepare_media"](media, archive_seconds=50))
        administrator = DVR["Jellyfin"](address)
        admin_id = DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
        viewer, user, password, token = ACTIVE["authorize_viewer"](administrator, address)
        peer, peer_id, _, _ = ACTIVE["authorize_viewer"](administrator, address, name="dvr-peer")
        recording, channel = GUIDE["completed_recording"](administrator, admin_id, viewer, user)
        item = recording["Id"]
        source_ids = [source["Id"] for source in recording.get("MediaSources", [])]
        file = root / "config" / PurePosixPath(recording["Path"]).relative_to("/config")
        if (recording.get("PlayAccess") != "Full" or recording.get("Status") not in (None, "Completed")
                or recording.get("TimerId") or source_ids != [item] or not file.is_file() or not file.stat().st_size):
            raise RuntimeError("The ordinary viewer must receive one exact completed playable recording file.")

        def read_watched():
            return tuple(detail(client, identity, item)["UserData"]["Played"]
                         for client, identity in ((viewer, user), (peer, peer_id)))

        if read_watched() != (False, False):
            raise RuntimeError("The two fixture viewers must start unwatched.")
        peer.request(f"/UserPlayedItems/{item}", "POST")
        if read_watched() != (False, True):
            raise RuntimeError("The exact recording's Watched state must be private to each viewer.")

        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), WatchedRelay))
        relay.upstream = urlsplit(address)
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.lock = Lock()
        relay.released = Event()
        relay.revoked = Event()
        relay.tokens = {token}
        relay.viewer_id = user
        relay.playback_info = True
        relay.refuse = False
        relay.growing = None
        relay.iphone = True
        relay.tuner_container = tuner
        relay.read_watched = read_watched
        opens = ACTIVE["docker"]("logs", tuner).count("Opened tuner channel")
        version = administrator.request("/System/Info/Public")["Version"]
        relay.receipt = {
            "version": version, "channel": channel, "recording": item, "title": recording["Name"],
            "fileSource": source_ids[0], "bytes": file.stat().st_size, "runtime": recording["RunTimeTicks"],
            "initialTunerOpens": opens, "tunerOpens": opens, "initialViewerPlayed": False,
            "initialPeerPlayed": True, "viewerPlayed": False, "peerPlayed": True, "events": [],
            "recordingWrites": 0, "sources": [], "requests": [], "windowSeconds": 0, "sawShortWindow": False,
        }
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(GUIDE["REWIND"]["stop_relay"], relay, thread)
        environment = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_DVR_WATCHED_URL": f"http://127.0.0.1:{relay.server_port}",
            "TEST_RUNNER_MOONFIN_DVR_WATCHED_PASSWORD": password,
            "TEST_RUNNER_MOONFIN_DVR_WATCHED_KEY": relay.fixture_key,
            "TEST_RUNNER_MOONFIN_DVR_WATCHED_MODE": options.mode,
        })
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNative",
                "-destination", f"id={options.device}", "-derivedDataPath", str(options.derived_data),
                "-resultBundlePath", str(options.result_bundle), "-jobs", "3", "-parallel-testing-enabled", "NO",
                "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", "-only-testing:" + TEST,
            ], env=environment, check=True)
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(options.result_bundle),
            ]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (1, 0, 0)
        finally:
            viewer_played, peer_played = read_watched()
            with relay.lock:
                relay.receipt.update(viewerPlayed=viewer_played, peerPlayed=peer_played)
                print(json.dumps(relay.receipt, sort_keys=True), flush=True)


if __name__ == "__main__":
    main()
