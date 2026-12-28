#!/usr/bin/env python3
"""Verify iPhone Details when the exact stock recording finishes during playback."""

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
WATCHED = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-recording-watched.py"))
ACTIVE = WATCHED["ACTIVE"]
DVR = WATCHED["DVR"]
GUIDE = WATCHED["GUIDE"]
TEST = WATCHED["TEST_SUITE"] + "testStockJellyfinReturnsFromGrowingPlaybackToTheSameCompletedEpisode"


class FinishRelay(WATCHED["WatchedRelay"]):
    def exchange(self):
        if (self.command == "GET" and urlsplit(self.path).path == "/fixture/state"
                and self.headers.get("X-Moonfin-Fixture-Key") == self.server.fixture_key):
            state = self.server.recording_state()
            with self.server.lock:
                self.server.receipt["current"] = state
        return super().exchange()

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        endpoint = urlsplit(self.path)
        path = endpoint.path.lower()
        query = {key.lower(): values[0] for key, values in parse_qs(endpoint.query).items()}
        if self.command == "GET" and status == 200:
            recording = self.server.receipt["recording"]
            timer = self.server.receipt["initial"]["timer"]
            if path == f"/livetv/recordings/{recording.lower()}":
                fields = json.loads(body)
                self.append({"phase": "detailState", "item": fields["Id"], "viewer": query.get("userid"),
                             "authorized": self.authorized(query), "title": fields["Name"],
                             "type": fields.get("Type"), "timer": fields.get("TimerId"), "status": status})
            elif path == f"/livetv/timers/{timer.lower()}":
                fields = json.loads(body)
                self.append({"phase": "timer", "timer": fields["Id"], "viewer": query.get("userid"),
                             "authorized": self.authorized(query), "recordingStatus": fields.get("Status"), "status": status})
        return super().reply(status, body, content_type, headers)

    do_GET = do_POST = do_HEAD = do_DELETE = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--xctestrun", type=Path, required=True, help="Signed MoonfinNative build-for-testing result.")
    parser.add_argument("--result-bundle", type=Path, required=True)
    options = parser.parse_args()
    if options.result_bundle.exists():
        parser.error("--result-bundle must be a new path.")

    with ExitStack() as cleanup:
        root, tuner, address = ACTIVE["stock_dvr_server"](
            cleanup, lambda media: WATCHED["prepare_episode"](media, archive_seconds=118))
        administrator = DVR["Jellyfin"](address)
        admin = DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
        viewer, user, password, token = ACTIVE["authorize_viewer"](administrator, address)
        peer, peer_id, _, _ = ACTIVE["authorize_viewer"](administrator, address, name="dvr-peer")
        active = ACTIVE["start_recording"](administrator, admin, title=WATCHED["SERIES"])
        item = active["Id"]
        timer = viewer.request(f"/LiveTv/Timers/{active['TimerId']}?" + urlencode({"UserId": user}))
        if timer["Status"] != "InProgress" or timer["Id"] != active["TimerId"]:
            raise RuntimeError("The ordinary viewer did not see the exact authored timer in progress.")
        opens = ACTIVE["docker"]("logs", tuner).count("Opened tuner channel")

        def read_details(client=viewer, viewer_id=user):
            return WATCHED["detail"](client, viewer_id, item)

        def watched():
            return tuple(read_details(client, identifier)["UserData"]["Played"]
                         for client, identifier in ((viewer, user), (peer, peer_id)))

        peer_update = Lock()
        peer_marked = False

        def state():
            nonlocal peer_marked
            current = read_details()
            sources = [source["Id"] for source in current["MediaSources"]]
            file = root / "config" / PurePosixPath(current["Path"]).relative_to("/config")
            if current["Type"] == "Episode" and not current.get("TimerId"):
                # Seed the separate ordinary viewer after stock makes the file a completed Episode.
                with peer_update:
                    if not peer_marked:
                        peer.request(f"/UserPlayedItems/{item}", "POST")
                        peer_marked = True
            peer_detail = read_details(peer, peer_id)
            if (current["Id"], current["PlayAccess"], sources, peer_detail["Id"]) != (item, "Full", [item], item):
                raise RuntimeError("Stock Details stopped advertising the exact authorized viewer, recording or file.")
            return {"id": current["Id"], "title": current["Name"], "timer": current.get("TimerId"),
                    "type": current["Type"], "recordingStatus": current.get("Status"), "fileSource": sources[0],
                    "fileBytes": file.stat().st_size, "runtime": current.get("RunTimeTicks"),
                    "episodeTitle": current.get("EpisodeTitle"), "series": current.get("SeriesName"),
                    "season": current.get("ParentIndexNumber"), "episode": current.get("IndexNumber"),
                    "bookmark": current["UserData"].get("PlaybackPositionTicks"),
                    "viewerFavorite": current["UserData"]["IsFavorite"]}

        initial = state()
        if (initial["type"], initial["recordingStatus"], initial["title"], initial["episodeTitle"],
                initial["timer"], initial["viewerFavorite"], opens) != (
                "Recording", "InProgress", WATCHED["SERIES"], WATCHED["EPISODE"], timer["Id"], False, 1):
            raise RuntimeError(f"Unexpected exact growing recording/ordinary viewer state: {initial}, tuner opens={opens}")

        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), FinishRelay))
        relay.upstream = urlsplit(address)
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.lock = Lock()
        relay.released = Event()
        relay.revoked = Event()
        relay.tokens = {token}
        relay.viewer_id = user
        relay.playback_info = relay.iphone = True
        relay.refuse = False
        relay.growing = None
        relay.tuner_container = tuner
        relay.recording_state = state
        relay.read_watched = watched
        relay.receipt = {
            "version": administrator.request("/System/Info/Public")["Version"], "channel": timer["ChannelId"],
            "recording": item, "viewer": user, "initial": initial, "current": initial, "initialTunerOpens": opens,
            "tunerOpens": opens, "viewerPlayed": False, "peerPlayed": False, "events": [], "recordingWrites": 0,
            "sources": [], "requests": [], "windowSeconds": 0, "sawShortWindow": False,
        }
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(GUIDE["REWIND"]["stop_relay"], relay, thread)
        environment = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_DVR_FINISH_URL": f"http://127.0.0.1:{relay.server_port}",
            "TEST_RUNNER_MOONFIN_DVR_FINISH_PASSWORD": password,
            "TEST_RUNNER_MOONFIN_DVR_FINISH_KEY": relay.fixture_key,
        })
        try:
            subprocess.run([
                "xcodebuild", "test-without-building", "-xctestrun", str(options.xctestrun.resolve()),
                "-destination", f"id={options.device}", "-resultBundlePath", str(options.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-only-testing:" + TEST,
            ], env=environment, check=True)
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(options.result_bundle),
            ]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (1, 0, 0)
        finally:
            current = state()
            viewer_played, peer_played = watched()
            with relay.lock:
                relay.receipt.update(current=current, viewerPlayed=viewer_played, peerPlayed=peer_played,
                                     tunerOpens=ACTIVE["docker"]("logs", tuner).count("Opened tuner channel"))
                print(json.dumps(relay.receipt, sort_keys=True), flush=True)


if __name__ == "__main__":
    main()
