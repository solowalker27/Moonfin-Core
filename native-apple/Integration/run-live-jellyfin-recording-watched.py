#!/usr/bin/env python3
"""Verify ordinary completed recording Details on stock Jellyfin."""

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
import xml.etree.ElementTree as ET

NATIVE = Path(__file__).resolve().parents[1]
GUIDE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-guide-watch.py"))
ACTIVE = GUIDE["ACTIVE"]
DVR = GUIDE["DVR"]
TEST_SUITE = "MoonfinNativeUITests/MoonbaseIncompleteRecordingsUITests/"
WATCHED_TEST = TEST_SUITE + "testStockJellyfinCompletedRecordingTogglesOnlyTheExactViewersWatchedState"
EPISODE_TEST = TEST_SUITE + "testStockJellyfinCompletedEpisodeShowsItsOwnSeriesAndNumber"
SERIES = "Harbor Workshop"
EPISODE = "A Compass in Winter"


def prepare_episode(media, archive_seconds=53):
    GUIDE["prepare_media"](media, archive_seconds=archive_seconds)
    path = media / "guide.xml"
    listing = ET.parse(path)
    programme = listing.find("programme")
    programme.find("title").text = SERIES
    ET.SubElement(programme, "sub-title").text = EPISODE
    ET.SubElement(programme, "desc").text = "A synthetic workshop learns to read its compass."
    ET.SubElement(programme, "category").text = "Series"
    ET.SubElement(programme, "episode-num", system="xmltv_ns").text = "2.6."
    ET.SubElement(programme, "episode-num", system="dd_progid").text = "EP90712345.0026"
    ET.SubElement(programme, "date").text = "20180203"
    ET.SubElement(programme, "previously-shown", start="20180203000000 +0000")
    listing.write(path, encoding="utf-8", xml_declaration=True)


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
    parser.add_argument("--episode-metadata", action="store_true", help="Verify the exact completed episode identity.")
    parser.add_argument("--derived-data", required=True, type=Path)
    parser.add_argument("--result-bundle", required=True, type=Path)
    options = parser.parse_args()
    if options.result_bundle.exists():
        parser.error("--result-bundle must be a new path.")

    if options.episode_metadata and options.mode != "accept":
        parser.error("--episode-metadata uses its own completed playback scenario.")
    with ExitStack() as cleanup:
        prepare = prepare_episode if options.episode_metadata else lambda media: GUIDE["prepare_media"](media, archive_seconds=50)
        root, tuner, address = ACTIVE["stock_dvr_server"](cleanup, prepare)
        administrator = DVR["Jellyfin"](address)
        admin_id = DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
        viewer, user, password, token = ACTIVE["authorize_viewer"](administrator, address)
        peer, peer_id, _, _ = ACTIVE["authorize_viewer"](administrator, address, name="dvr-peer")
        episode_details = {}
        if options.episode_metadata:
            recording, channel = GUIDE["completed_recording"](administrator, admin_id, viewer, user,
                                                              programme_title=SERIES, episode_title=EPISODE)
            identity = (recording.get("Type"), recording.get("Name"), recording.get("SeriesName"),
                        recording.get("ParentIndexNumber"), recording.get("IndexNumber"))
            if identity != ("Episode", EPISODE, SERIES, 3, 7):
                raise RuntimeError("The completed tuner file must publish its own exact series and episode identity.")
            generic = viewer.request(f"/Items/{recording['Id']}?" + urlencode({"UserId": user}))
            if any(generic.get(key) != recording.get(key)
                   for key in ("Id", "Name", "SeriesName", "ParentIndexNumber", "IndexNumber", "Type")):
                raise RuntimeError("Generic Details and Recording Details disagree on the exact completed episode.")
            episode_details = {"series": identity[2], "season": identity[3], "episode": identity[4]}
        else:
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
            "episodeIdentity": episode_details or None,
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
                "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", "-only-testing:" + (EPISODE_TEST if options.episode_metadata else WATCHED_TEST),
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
