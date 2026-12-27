#!/usr/bin/env python3
"""Verify native rewind and playback information for a retained stock Jellyfin tuner."""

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
import tempfile
from threading import Event, Lock, Thread
from urllib.parse import parse_qs, urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
FIXTURE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-active-recording.py"))
DVR = FIXTURE["DVR"]
docker = FIXTURE["docker"]
TEST = "MoonfinNativeTests/LiveHLSRewindTests/testStockJellyfinGrowsASeekWindowOnTheSameTunerAndReturnsToLiveFromPause"

TV_SEED = "MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVJellyfinLiveRewindAccount"
TV_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
           "testSiriRemoteRewindsTheRetainedStockJellyfinChannelAndReturnsToLive")
TV_INFO_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
                "testSiriRemoteOpensStockJellyfinLivePlaybackInformationWithoutRetuning")
TV_INFO_SOURCE_TEST = ("MoonfinNativeTVTests/PlaybackInformationTests/"
                       "testStockJellyfinLiveSourceShowsUnindexedAudioAndVideoAsSourceMetadata")
LIBRARY = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))


class RewindRelay(LIBRARY["LibraryRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        if self.server.playback_info and status == 200 and route.path.endswith("/PlaybackInfo"):
            for source in json.loads(body).get("MediaSources", []):
                streams = [{key: stream.get(key) for key in ("Type", "Index", "Codec", "Width", "Height", "Channels")}
                           for stream in source.get("MediaStreams", [])]
                metadata = {"id": source.get("Id"), "tuner": source.get("LiveStreamId"),
                            "container": source.get("Container"), "infinite": source.get("IsInfiniteStream"),
                            "streams": streams}
                with self.server.lock:
                    if metadata not in self.server.receipt["sources"]:
                        self.server.receipt["sources"].append(metadata)
        if status == 200 and route.path.endswith(".m3u8"):
            lines = body.decode().splitlines()
            duration = sum(float(line.split(":", 1)[1].split(",", 1)[0])
                           for line in lines if line.startswith("#EXTINF:"))
            with self.server.lock:
                if self.server.playback_info and route.path.endswith("/master.m3u8"):
                    query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
                    fields = {"videocodec", "audiocodec", "allowvideostreamcopy", "allowaudiostreamcopy",
                              "mediasourceid", "playsessionid"}
                    request = {key: value for key, value in query.items() if key in fields}
                    if request not in self.server.receipt["requests"]:
                        self.server.receipt["requests"].append(request)
                if duration > 0 and "#EXT-X-ENDLIST" not in lines:
                    self.server.receipt["sawShortWindow"] |= duration < 60
                    self.server.receipt["windowSeconds"] = max(duration, self.server.receipt["windowSeconds"])
        return super().reply(status, body, content_type, headers)

    def observe_response(self, path, query, body, status):
        if (self.server.playback_info and self.command in {"POST", "DELETE"}
                and path.lower().startswith(("/livetv/timers", "/livetv/seriestimers"))):
            with self.server.lock:
                self.server.receipt["recordingWrites"] += 1
        phases = {"/Sessions/Playing": "start", "/Sessions/Playing/Progress": "progress",
                  "/Sessions/Playing/Stopped": "stop", "/LiveStreams/Close": "close"}
        phase = phases.get(path)
        if phase is None:
            return
        report = json.loads(body) if body else {}
        authorization = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            self.server.receipt["events"].append({
                "phase": phase, "status": status, "item": report.get("ItemId"),
                "session": report.get("PlaySessionId"), "source": report.get("MediaSourceId"),
                "canSeek": report.get("CanSeek"), "method": report.get("PlayMethod"),
                "tuner": report.get("LiveStreamId", query.get("livestreamid")),
                "ticks": report.get("PositionTicks"), "paused": report.get("IsPaused"),
                "authorized": authorization is not None and authorization[1] in self.server.tokens,
            })

    do_DELETE = LIBRARY["LibraryRelay"].exchange


def stop_relay(server, thread):
    server.shutdown()
    thread.join()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="The dedicated simulator identifier.")
    parser.add_argument("--result-bundle", required=True, type=Path)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--appletv", action="store_true", help="Verify the Apple TV Siri Remote transport.")
    parser.add_argument("--playback-info", action="store_true", help="Verify the Apple TV live playback information action.")
    options = parser.parse_args()
    if options.playback_info and not options.appletv:
        parser.error("--playback-info requires --appletv.")
    result = options.result_bundle.resolve()
    if result.exists():
        parser.error("--result-bundle must point to a new .xcresult path.")

    network = "moonfin-live-rewind-" + secrets.token_hex(6)
    with ExitStack() as cleanup:
        root = Path(cleanup.enter_context(tempfile.TemporaryDirectory(prefix="moonfin-live-rewind-")))
        for folder in ("media", "config", "cache"):
            (root / folder).mkdir()
        FIXTURE["prepare_media"](root / "media")
        docker("network", "create", network)
        cleanup.callback(docker, "network", "rm", network)
        tuner = docker("run", "--detach", "--rm", "--network", network, "--network-alias", "tuner",
                       "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                       "python:3.11-slim", "python", "-c", FIXTURE["TUNER"])
        cleanup.callback(docker, "stop", tuner)
        jellyfin = docker("run", "--detach", "--rm", "--network", network, "--publish", "127.0.0.1::8096",
                          "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                          "--mount", f"type=bind,source={root / 'config'},target=/config",
                          "--mount", f"type=bind,source={root / 'cache'},target=/cache",
                          "ghcr.io/jellyfin/jellyfin:12.4")
        cleanup.callback(docker, "stop", jellyfin)
        address = "http://" + docker("port", jellyfin, "8096/tcp")
        administrator = DVR["Jellyfin"](address)
        DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
        print("Stock Jellyfin " + administrator.request("/System/Info/Public")["Version"], flush=True)
        if options.playback_info:
            FIXTURE["configure_guide"](administrator)
        else:
            administrator.request("/LiveTv/TunerHosts", "POST", {
                "Type": "m3u", "Url": "/media/tuner.m3u", "FriendlyName": "Synthetic tuner", "TunerCount": 1,
            })
        viewer, user, password, _ = FIXTURE["authorize_viewer"](administrator, address, can_manage=options.playback_info)
        query = urlencode({"UserId": user})
        channel = FIXTURE["wait_for"](
            lambda: next(iter(viewer.request("/LiveTv/Channels?" + query)["Items"]), None),
            "Stock Jellyfin did not offer the synthetic Live TV channel.",
        )
        if options.playback_info:
            FIXTURE["wait_for"](
                lambda: next((program for program in viewer.request("/LiveTv/Programs?" + query)["Items"]
                              if program["Name"] == FIXTURE["TITLE"] and program.get("ChannelId") == channel["Id"]), None),
                "Stock Jellyfin did not offer the exact channel's current synthetic program.",
            )
        native = DVR["Jellyfin"](address)
        device = "Apple TV" if options.appletv else "iPhone Simulator"
        identity = "moonfin-stock-rewind-tv" if options.appletv else "moonfin-stock-rewind-iphone"
        native.authorization = f'MediaBrowser Client="Moonfin", Device="{device}", DeviceId="{identity}", Version="1"'
        login = native.request("/Users/AuthenticateByName", "POST", {"Username": "dvr-viewer", "Pw": password})
        if login["User"]["Id"] != user:
            raise RuntimeError("The native playback credentials did not belong to the exact viewer.")
        if options.playback_info:
            tests = [TV_SEED, TV_INFO_SOURCE_TEST, TV_INFO_TEST]
        else:
            tests = [TV_SEED, TV_TEST] if options.appletv else [TEST]
        relay = None
        if options.appletv:
            relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), RewindRelay))
            relay.upstream = urlsplit(address)
            relay.fixture_key = secrets.token_urlsafe(24)
            relay.lock = Lock()
            relay.released = Event()
            relay.tokens = {login["AccessToken"]}
            relay.playback_info = options.playback_info
            relay.receipt = {"windowSeconds": 0, "sawShortWindow": False, "events": []}
            if options.playback_info:
                relay.receipt.update(sources=[], requests=[], recordingWrites=0)
            thread = Thread(target=relay.serve_forever, daemon=True)
            thread.start()
            cleanup.callback(stop_relay, relay, thread)
            address = f"http://127.0.0.1:{relay.server_port}"
        environment = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_REWIND_URL": address,
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_REWIND_ITEM": channel["Id"],
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_REWIND_USER": user,
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_REWIND_TOKEN": login["AccessToken"],
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_REWIND_KEY": relay.fixture_key if relay else "",
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_INFO_PROGRAM": FIXTURE["TITLE"] if options.playback_info else "",
        })
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV" if options.appletv else "MoonfinNative",
                "-destination", "id=" + options.device, "-derivedDataPath", str(options.derived_data or root / "DerivedData"),
                "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *("-only-testing:" + test for test in tests), "-resultBundlePath", str(result),
            ], env=environment, check=True)
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result),
            ]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
            if relay and docker("logs", tuner).splitlines().count("Opened tuner channel") != 1:
                raise RuntimeError("The stock tuner must be opened exactly once.")
        finally:
            if relay:
                with relay.lock:
                    print(json.dumps(relay.receipt, sort_keys=True), flush=True)
                print(json.dumps({"tunerOpens": docker("logs", tuner).splitlines().count("Opened tuner channel")}), flush=True)
    print(f"Stock Jellyfin {'live Playback Info' if options.playback_info else 'rewind'} test result: {result}")


if __name__ == "__main__":
    main()
