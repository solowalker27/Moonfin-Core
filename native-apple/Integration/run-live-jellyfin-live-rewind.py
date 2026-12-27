#!/usr/bin/env python3
"""Verify native rewind, playback information and quality for a stock Jellyfin tuner."""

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
TV_QUALITY_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
                   "testSiriRemoteChangesStockJellyfinLiveQualityWithoutLosingTheChannel")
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


class QualityRelay(RewindRelay):
    @property
    def playback_path(self):
        return f"/Items/{self.server.channel_id}/PlaybackInfo"

    def authorized(self):
        authorization = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return authorization is not None and authorization[1] in self.server.tokens

    def catalog_rejection(self, path, query):
        parts = path.lower().split("/")
        if (self.server.quality == "refused" and self.command in {"GET", "HEAD"}
                and len(parts) == 4 and parts[1] == "videos" and parts[-1] == "master.m3u8"
                and parts[2].replace("-", "") == self.server.channel_id.lower().replace("-", "")
                and (self.authorized() or query.get("api_key") in self.server.tokens)):
            scope = (query.get("playsessionid"), query.get("mediasourceid"), query.get("livestreamid"))
            with self.server.lock:
                if self.server.capped_scope is not None and scope == self.server.capped_scope:
                    return 409
        return None

    def request_rejection(self, path, query, body):
        if (self.server.quality not in {"stop-refused", "stop-held-close", "stop-held-refused-close"}
                or path != "/Sessions/Playing/Stopped" or self.command != "POST"
                or not self.authorized() or not body):
            return None
        report = json.loads(body)
        with self.server.lock:
            original = next((row for row in self.server.receipt["events"] if row["phase"] == "start"), None)
            candidate = self.server.capped_scope
            if (self.server.stop_intercepted or not original or not candidate
                    or not any(row["session"] == candidate[0] and row["status"] == 200
                               for row in self.server.receipt["qualityManifests"])
                    or report.get("ItemId") != self.server.channel_id or report.get("PlaySessionId") != original["session"]
                    or report.get("MediaSourceId") != original["source"] or report.get("LiveStreamId") is not None):
                return None
            self.server.stop_intercepted = True
            self.server.receipt["events"].append(dict(original, phase="stopPending", ticks=report.get("PositionTicks"),
                                                      paused=report.get("IsPaused")))
        if self.server.quality.startswith("stop-held"):
            if not self.server.released.wait(timeout=45):
                self.observe_response(path, query, body, 504)
                return 504
            if self.server.quality == "stop-held-close":
                return None
        self.observe_response(path, query, body, 409)
        return 409

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if path == self.playback_path and self.command == "POST":
            plan = json.loads(body)
            event = {"phase": "prepare", "item": self.server.channel_id, "viewer": plan.get("UserId"),
                     "cap": plan.get("MaxStreamingBitrate"), "queryCap": query.get("maxstreamingbitrate"),
                     "profileCap": plan.get("DeviceProfile", {}).get("MaxStreamingBitrate"),
                     "videoCopy": plan.get("AllowVideoStreamCopy"), "openTuner": plan.get("AutoOpenLiveStream"),
                     "status": status, "authorized": self.authorized()}
        elif path == "/Videos/ActiveEncodings" and self.command == "DELETE":
            event = {"phase": "encoderStop", "session": query.get("playsessionid"),
                     "device": query.get("deviceid"), "status": status, "authorized": self.authorized()}
        else:
            return
        with self.server.lock:
            self.server.receipt["events"].append(event)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
        if route.path == self.playback_path and self.command == "POST":
            result = json.loads(body) if body and "json" in content_type else {}
            sources = [{"source": row.get("Id"), "tuner": row.get("LiveStreamId")}
                       for row in result.get("MediaSources", [])]
            with self.server.lock:
                if (status == 200 and query.get("maxstreamingbitrate") == "2000000" and self.authorized()
                        and len(sources) == 1 and all(sources[0].values()) and result.get("PlaySessionId")):
                    self.server.capped_scope = (result["PlaySessionId"], sources[0]["source"], sources[0]["tuner"])
                self.server.receipt["events"].append({
                    "phase": "candidate", "status": status, "item": self.server.channel_id,
                    "session": result.get("PlaySessionId"), "queryCap": query.get("maxstreamingbitrate"),
                    "error": result.get("ErrorCode"), "sources": sources, "authorized": self.authorized(),
                })
        if route.path.endswith("/master.m3u8"):
            variants = [line for line in body.decode().splitlines() if line.startswith("#EXT-X-STREAM-INF:")]
            output = {"session": query.get("playsessionid"), "source": query.get("mediasourceid"),
                      "tuner": query.get("livestreamid"), "videoBitrate": query.get("videobitrate"),
                      "allowVideoCopy": query.get("allowvideostreamcopy"), "status": status, "variants": variants,
                      "endpoint": route.path}
            with self.server.lock:
                if output not in self.server.receipt["qualityManifests"]:
                    self.server.receipt["qualityManifests"].append(output)
                    self.server.receipt["events"].append({
                        "phase": "manifest", "status": status, "session": output["session"], "source": output["source"],
                        "tuner": output["tuner"], "authorized": self.authorized() or query.get("api_key") in self.server.tokens,
                    })
        return super().reply(status, body, content_type, headers)


def high_bitrate_tuner_media(media):
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc2=s=640x360:r=25",
        "-f", "lavfi", "-i", "sine=frequency=400:sample_rate=48000", "-t", "180",
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-b:v", "3500k", "-minrate", "3500k",
        "-maxrate", "3500k", "-bufsize", "7000k", "-x264-params", "nal-hrd=cbr", "-g", "50",
        "-c:a", "aac", "-b:a", "64k", "-muxrate", "3800k", "-f", "mpegts", str(media / "channel.ts"),
    ], check=True)


def measured_media(path):
    return json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-show_entries", "stream=codec_type,codec_name,width,height:format=bit_rate,duration",
        "-of", "json", str(path),
    ]))


def rendered_video_codecs(config):
    codecs = []
    for path in sorted((config / "log").glob("FFmpeg*.log"), key=lambda log: log.stat().st_mtime):
        log = path.read_text(errors="replace")
        codec = re.search(r"-codec:v:0 ([A-Za-z_0-9]+)", log)
        if codec and re.search(r"frame=\s*[1-9]\d*", log):
            codecs.append(codec[1])
    return codecs


def stop_relay(server, thread):
    server.shutdown()
    thread.join()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="The dedicated simulator identifier.")
    parser.add_argument("--result-bundle", required=True, type=Path)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--appletv", action="store_true", help="Verify the Apple TV Siri Remote transport.")
    scenario = parser.add_mutually_exclusive_group()
    scenario.add_argument("--playback-info", action="store_true", help="Verify the Apple TV live playback information action.")
    scenario.add_argument("--live-quality", choices=("accepted", "refused", "stop-refused", "stop-held-close",
                                                     "stop-held-refused-close"),
                          help="Verify Apple TV live quality with a stock manifest and controlled request outcomes.")
    options = parser.parse_args()
    if (options.playback_info or options.live_quality) and not options.appletv:
        parser.error("Apple TV playback information and quality scenarios require --appletv.")
    result = options.result_bundle.resolve()
    if result.exists():
        parser.error("--result-bundle must point to a new .xcresult path.")

    network = "moonfin-live-rewind-" + secrets.token_hex(6)
    with ExitStack() as cleanup:
        root = Path(cleanup.enter_context(tempfile.TemporaryDirectory(prefix="moonfin-live-rewind-")))
        for folder in ("media", "config", "cache"):
            (root / folder).mkdir()
        FIXTURE["prepare_media"](root / "media")
        tuner_source = FIXTURE["TUNER"]
        if options.live_quality:
            high_bitrate_tuner_media(root / "media")
            source_media = measured_media(root / "media/channel.ts")
            if int(source_media["format"]["bit_rate"]) <= 2_000_000:
                raise RuntimeError("The synthetic channel must start above the user-selected bitrate cap.")
            tuner_source = tuner_source.replace("430_000", "3_800_000")
        docker("network", "create", network)
        cleanup.callback(docker, "network", "rm", network)
        tuner = docker("run", "--detach", "--rm", "--network", network, "--network-alias", "tuner",
                       "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                       "python:3.11-slim", "python", "-c", tuner_source)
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
        elif options.live_quality:
            tests = [TV_SEED, TV_QUALITY_TEST]
        else:
            tests = [TV_SEED, TV_TEST] if options.appletv else [TEST]
        relay = None
        if options.appletv:
            handler = QualityRelay if options.live_quality else RewindRelay
            relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), handler))
            relay.upstream = urlsplit(address)
            relay.fixture_key = secrets.token_urlsafe(24)
            relay.lock = Lock()
            relay.released = Event()
            relay.tokens = {login["AccessToken"]}
            relay.viewer_id = user
            relay.playback_info = options.playback_info or options.live_quality is not None
            relay.receipt = {"windowSeconds": 0, "sawShortWindow": False, "events": []}
            if relay.playback_info:
                relay.receipt.update(sources=[], requests=[], recordingWrites=0)
            if options.live_quality:
                relay.quality = options.live_quality
                relay.channel_id = channel["Id"]
                relay.capped_scope = None
                relay.stop_intercepted = False
                relay.receipt.update(qualityManifests=[], measuredSource=source_media)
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
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_QUALITY": options.live_quality or "",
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
            if options.live_quality == "accepted" and not any(
                    codec != "copy" for codec in rendered_video_codecs(root / "config")):
                raise RuntimeError("Stock Jellyfin did not render the changed quality with a video encoder.")
            if relay and (not options.live_quality or options.live_quality.startswith("stop-")) and (
                    docker("logs", tuner).splitlines().count("Opened tuner channel") != 1):
                raise RuntimeError("The stock tuner must be opened exactly once.")
        finally:
            if relay:
                with relay.lock:
                    if options.live_quality:
                        relay.receipt["renderedVideoCodecs"] = rendered_video_codecs(root / "config")
                    print(json.dumps(relay.receipt, sort_keys=True), flush=True)
                print(json.dumps({"tunerOpens": docker("logs", tuner).splitlines().count("Opened tuner channel")}), flush=True)
    feature = "live Playback Info" if options.playback_info else "live Quality" if options.live_quality else "rewind"
    print(f"Stock Jellyfin {feature} test result: {result}")


if __name__ == "__main__":
    main()
