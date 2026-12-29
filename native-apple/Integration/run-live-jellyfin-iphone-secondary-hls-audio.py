#!/usr/bin/env python3
"""Verify stock Apple TV or iPhone HLS audio and Quality with a selected secondary SubRip."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import shutil
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import Request, urlopen

NATIVE = Path(__file__).resolve().parents[1]
SECONDARY = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-secondary-choice.py"))
AUDIO = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-hls-audio.py"))
IPHONE_SELECTOR = "MoonfinNativeUITests/PlaybackInformationUITests/testStockIPhoneHLSAudioRetainsExactSecondarySubtitle"
QUALITY_SELECTOR = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                    "testStockIPhoneHLSQualityRetainsExactSecondarySubtitleAndDelay")
TV_SEED = "MoonfinNativeTVTests/LiveTVChannelPickerTests/testSeedAppleTVJellyfinSecondaryHLSViewer"
TV_AUDIO_SELECTOR = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockAppleTVHLSAudioRetainsExactSecondarySubtitle"
TV_QUALITY_SELECTOR = ("MoonfinNativeTVUITests/PlaybackInformationUITests/"
                       "testStockAppleTVHLSQualityRetainsExactSecondarySubtitleAndDelay")


def probe_stock(viewer, user, episode, audio, caption):
    item, source = episode["item"], episode["source"]
    profile = {
        "Name": "Moonfin Native",
        "MaxStreamingBitrate": 120_000_000,
        "DirectPlayProfiles": [{"Container": "mp4,mov,m4v", "Type": "Video", "VideoCodec": "h264,hevc", "AudioCodec": "aac"}],
        "TranscodingProfiles": [{"Container": "ts", "Protocol": "hls", "Type": "Video", "Context": "Streaming",
                                 "VideoCodec": "h264", "AudioCodec": "aac", "MaxAudioChannels": "2",
                                 "SegmentLength": 3, "MinSegments": 1, "BreakOnNonKeyFrames": True}],
        "SubtitleProfiles": [{"Format": codec, "Method": "External"} for codec in ("srt", "subrip", "vtt", "webvtt")],
    }
    fields = {
        "UserId": user, "MediaSourceId": source, "SubtitleStreamIndex": -1, "EnableDirectPlay": False,
        "EnableDirectStream": False, "EnableTranscoding": True, "AutoOpenLiveStream": False, "DeviceProfile": profile,
    }

    def negotiation(index):
        body = dict(fields, AudioStreamIndex=index)
        result = viewer.request(f"/Items/{item}/PlaybackInfo?userId={user}", "POST", body)
        edition, = result["MediaSources"]
        assert edition["Id"] == source
        session = result["PlaySessionId"]
        descriptor, = [track for track in edition["MediaStreams"] if track["Index"] == caption]
        assert descriptor["IsExternal"] is True and descriptor["Codec"] in {"subrip", "srt"}
        endpoint = edition["TranscodingUrl"]
        parts = urlsplit(endpoint)
        path = parts.path.lower().split("/")
        assert path[:2] == ["", "videos"] and len(path) == 4 and path[2].replace("-", "") == item.lower()
        assert path[3] in {"master.m3u8", "main.m3u8"} and not parts.netloc
        query = {key.lower(): values for key, values in parse_qs(parts.query).items()}
        assert query["mediasourceid"] == [source] and query["playsessionid"] == [session]
        assert query["audiostreamindex"] == [str(index)]
        returned_subtitle = query.get("subtitlestreamindex", [])
        assert returned_subtitle in ([], ["-1"])
        if not returned_subtitle:
            endpoint += "&SubtitleStreamIndex=-1"
        assert viewer.request(endpoint).startswith(b"#EXTM3U")
        return session, descriptor, parts.path

    def accepted(route, method, body=None):
        request = Request(viewer.address + route, method=method,
                          headers={"Authorization": viewer.authorization, "Content-Type": "application/json"},
                          data=json.dumps(body).encode() if body is not None else None)
        with urlopen(request, timeout=15) as response:
            assert response.status == 204, (route.split("?")[0], response.status)

    first, original_caption, initial_root = negotiation(audio[0])
    second, replacement_caption, candidate_root = negotiation(audio[1])
    assert first != second and initial_root == candidate_root and original_caption == replacement_caption

    sidecar = viewer.request(f"/Videos/{item}/{source}/Subtitles/{caption}/Stream.js")
    subtitle_text = sidecar if isinstance(sidecar, bytes) else json.dumps(sidecar, sort_keys=True).encode()
    assert episode["tracks"]["spa"]["cue"].encode() in subtitle_text

    for session, index in zip((first, second), audio):
        report = {"ItemId": item, "MediaSourceId": source, "PlaySessionId": session,
                  "PositionTicks": episode["startTicks"], "AudioStreamIndex": index, "SubtitleStreamIndex": -1,
                  "PlayMethod": "Transcode", "IsPaused": True}
        accepted("/Sessions/Playing", "POST", report)
        accepted("/Sessions/Playing/Stopped", "POST", report)
        accepted("/Videos/ActiveEncodings?" + urlencode({"deviceId": "moonfin-fixture", "playSessionId": session}), "DELETE")
    return {"item": item, "source": source, "root": initial_root, "sessions": [first, second],
            "englishAndJapanese": audio, "subtitleIndex": -1, "secondaryIndex": caption,
            "sidecarSHA256": sha256(subtitle_text).hexdigest(), "sameExactDescriptor": True,
            "startTicks": episode["startTicks"], "acceptedStopsAndEncoderReleases": 2}


def prepare(address):
    stock, user, password = SECONDARY["prepare"](address)
    episode = stock["episodes"][1]
    viewer = SECONDARY["Jellyfin"](address)
    auth = viewer.request("/Users/AuthenticateByName", "POST", {"Username": SECONDARY["VIEWER"], "Pw": password})
    assert auth["User"]["Id"] == user
    viewer.authorization += f', Token="{auth["AccessToken"]}"'
    movie_fields = viewer.request(f"/Users/{user}/Items/{episode['item']}?Fields=MediaSources")
    source, = movie_fields["MediaSources"]
    assert source["Id"] == episode["item"] == episode["source"]
    tracks = source["MediaStreams"]
    published = []
    for language in ("eng", "jpn"):
        row, = [track for track in tracks if track["Type"] == "Audio" and track["Language"] == language]
        assert row["Codec"] == "aac"
        published.append(row["Index"])
    sibling = stock["episodes"][0]
    sibling_item = viewer.request(f"/Users/{user}/Items/{sibling['item']}?Fields=MediaSources")
    sibling_source, = sibling_item["MediaSources"]
    wrong_path, = [row["Path"] for row in sibling_source["MediaStreams"]
                   if row["Type"] == "Subtitle" and row["Language"] == "fra"]
    return {
        "owner": user, "item": episode["item"], "source": episode["source"], "title": episode["title"],
        "series": stock["series"], "season": stock["season"], "library": stock["library"], "startTicks": episode["startTicks"],
        "audio": published, "caption": dict(episode["tracks"]["spa"], index=episode["tracks"]["spa"]["id"]),
        "bitmap": None, "decoyCaptionPath": wrong_path,
        "probe": probe_stock(viewer, user, episode, published, episode["tracks"]["spa"]["id"]),
    }, password


class SecondaryAudioRelay(AUDIO["AudioRelay"]):
    def request_rejection(self, path, query, body):
        rejection = super().request_rejection(path, query, body)
        if rejection is not None or not self.authorized(query):
            return rejection
        server = self.server
        if self.command == "POST" and path == f"/Items/{server.fixture_item}/PlaybackInfo":
            payload = json.loads(body)
            if payload.get("AudioStreamIndex") == server.stock["audio"][1]:
                with server.lock:
                    server.candidate_count += 1
                    self.mismatches_caption = server.candidate_count < server.refused_candidate
        if self.command == "POST" and path == "/Sessions/Playing/Stopped":
            report = json.loads(body)
            with server.lock:
                original = next((row for row in server.receipt["events"] if row["event"] == "start"), None)
                exact = original and report["PlaySessionId"] == original["session"] and report["ItemId"] == original["item"] \
                    and report["MediaSourceId"] == original["source"]
                phase = server.candidate_count
                if exact and phase >= server.refused_candidate:
                    server.receipt["events"].append(dict(original, event="stopPending", ticks=report["PositionTicks"], ordinal=phase))
            if exact and (phase == server.refused_candidate or phase > server.refused_candidate and not server.released.wait(timeout=25)):
                self.observe_response(path, query, body, 409)
                return 409
        if self.command == "DELETE" and path == "/Videos/ActiveEncodings":
            with server.lock:
                original = next((row for row in server.receipt["events"] if row["event"] == "start"), None)
                held = (original and query.get("playsessionid") == original["session"]
                        and server.candidate_count > server.refused_candidate)
                if held:
                    server.receipt["events"].append(dict(original, event="encoderPending"))
            if held and not server.released_next_encoder.wait(timeout=25):
                self.observe_response(path, query, body, 409)
                return 409
        return None



class SecondaryQualityRelay(AUDIO["AudioRelay"]):
    def request_rejection(self, path, query, body):
        rejection = super().request_rejection(path, query, body)
        if rejection is not None or not self.authorized(query):
            return rejection
        server = self.server
        if self.command == "POST" and path == f"/Items/{server.fixture_item}/PlaybackInfo":
            payload = json.loads(body)
            if payload.get("MaxStreamingBitrate") == 2_000_000:
                with server.lock:
                    server.candidate_count += 1
                    self.mismatches_caption = server.candidate_count == 1
        if self.command == "POST" and path == "/Sessions/Playing/Stopped":
            report = json.loads(body)
            with server.lock:
                original = next((row for row in server.receipt["events"] if row["event"] == "start"), None)
                held = (server.candidate_count == 2 and original and report["PlaySessionId"] == original["session"]
                        and report["ItemId"] == original["item"] and report["MediaSourceId"] == original["source"])
                if held:
                    server.receipt["events"].append(dict(original, event="stopPending", ticks=report["PositionTicks"]))
            if held and not server.released.wait(timeout=25):
                self.observe_response(path, query, body, 409)
                return 409
        if self.command == "DELETE" and path == "/Videos/ActiveEncodings":
            with server.lock:
                original = next((row for row in server.receipt["events"] if row["event"] == "start"), None)
                held = server.candidate_count == 2 and original and query.get("playsessionid") == original["session"]
                if held:
                    server.receipt["events"].append(dict(original, event="encoderPending"))
            if held and not server.released_next_encoder.wait(timeout=25):
                self.observe_response(path, query, body, 409)
                return 409
        return None



class PrimarySubRipQualityRelay(SecondaryQualityRelay):
    def request_rejection(self, path, query, body):
        rejection = super().request_rejection(path, query, body)
        if rejection is not None or not self.authorized(query):
            return rejection
        server = self.server
        if self.command == "POST" and path == f"/Items/{server.fixture_item}/PlaybackInfo":
            settings = json.loads(body)
            if settings.get("StartTimeTicks") is not None and settings.get("MaxStreamingBitrate") is None:
                with server.lock:
                    if sum(row["event"] == "start" for row in server.receipt["events"]) == 2:
                        server.automatic_candidates += 1
                        self.mismatches_caption = server.automatic_candidates == 1
                        self.mismatched_caption_track = server.stock["secondary"]
        return None


def write_quality_caption(root):
    name = SECONDARY["SERIES"]
    path = root / "media" / name / "Season 01" / f"{name} S01E02.spa.srt"

    def timestamp(milliseconds):
        seconds, fractions = divmod(milliseconds, 1_000)
        minutes, seconds = divmod(seconds, 60)
        return f"00:{minutes:02d}:{seconds:02d},{fractions:03d}"

    cue = SECONDARY["EPISODES"][1][2]["spa"]
    start = (SECONDARY["EPISODES"][1][1] - 1) * 1_000
    path.write_text("\n".join(
        f"{number + 1}\n{timestamp(ticks)} --> {timestamp(ticks + 250)}\n{cue} {number:03d}\n"
        for number, ticks in enumerate(range(start, 75_000, 250))
    ))



def verify(args, address, stock, password, *, primary_pgs_quality=False, primary_subrip_quality=False):
    is_tv = args.apple_tv or args.apple_tv_quality
    quality = args.iphone_quality or args.apple_tv_quality or primary_pgs_quality
    if primary_subrip_quality:
        handler = PrimarySubRipQualityRelay
    else:
        handler = SecondaryQualityRelay if quality else SecondaryAudioRelay
    with (ThreadingHTTPServer(("127.0.0.1", 0), handler) as relay,
          ThreadPoolExecutor(max_workers=3) as samples):
        relay.upstream, relay.viewer_id = urlsplit(address), stock["owner"]
        relay.fixture_item, relay.fixture_key = stock["item"], secrets.token_urlsafe(24)
        relay.lock, relay.released = Lock(), Event()
        relay.released_next, relay.released_next_encoder = None, Event()
        relay.stock, relay.mode, relay.samples = stock, "secondary-handoff", samples
        relay.sampled = set()
        relay.receipt = {"events": [], "plans": [], "playlists": [], "signals": [], "sampleErrors": [],
                         "audioIndices": stock["audio"], "mismatchedCaptions": 0, "viewerConfigurationWrites": 0}
        relay.tokens, relay.closing, relay.candidate_count = set(), False, 0
        relay.automatic_candidates = 0
        relay.refused_candidate = 1 if args.apple_tv else 2
        relay.next_stop_session = None
        relay.quality_stop = relay.inline_scrub = relay.inline_capture = None
        relay.recognizes_subtitle_reads = True
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        fixture = {key: stock[key] for key in ("item", "source", "series", "season", "title", "startTicks", "audio", "caption")}
        if is_tv:
            scheme = "MoonfinNativeTV"
            selectors = [TV_SEED, TV_QUALITY_SELECTOR if quality else TV_AUDIO_SELECTOR]
            fixture_variable = "MOONFIN_TV_SECONDARY_HLS_QUALITY" if quality else "MOONFIN_TV_SECONDARY_HLS_AUDIO"
        else:
            scheme = "MoonfinNative"
            selectors = [QUALITY_SELECTOR if quality else IPHONE_SELECTOR]
            fixture_variable = "MOONFIN_IPHONE_SECONDARY_HLS_QUALITY" if quality else "MOONFIN_IPHONE_SECONDARY_HLS_AUDIO"
        if primary_pgs_quality:
            test = "HLSQualityRetainsExactPrimaryPGSAndDelay"
            if is_tv:
                selectors = [TV_SEED, f"MoonfinNativeTVUITests/PlaybackInformationUITests/testStockAppleTV{test}"]
                fixture_variable = "MOONFIN_TV_PRIMARY_PGS_HLS_QUALITY"
            else:
                selectors = [f"MoonfinNativeUITests/PlaybackInformationUITests/testStockIPhone{test}"]
                fixture_variable = "MOONFIN_IPHONE_PRIMARY_PGS_HLS_QUALITY"
            fixture.update({key: stock[key] for key in ("seriesTitle", "audioName", "bitmap")})
        if primary_subrip_quality:
            test = "HLSQualityRetainsExactPrimaryAndIndependentSecondarySubRip"
            if is_tv:
                selectors = [TV_SEED, f"MoonfinNativeTVUITests/PlaybackInformationUITests/testStockAppleTV{test}"]
                fixture_variable = "MOONFIN_TV_PRIMARY_SUBRIP_HLS_QUALITY"
            else:
                selectors = [f"MoonfinNativeUITests/PlaybackInformationUITests/testStockIPhone{test}"]
                fixture_variable = "MOONFIN_IPHONE_PRIMARY_SUBRIP_HLS_QUALITY"
            fixture.update({key: stock[key] for key in ("audioName", "secondary", "captionStartTicks", "captionPeriodTicks")})
        env = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": f"http://127.0.0.1:{relay.server_port}",
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": SECONDARY["VIEWER"],
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_KEY": relay.fixture_key,
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED": stock["library"],
            "TEST_RUNNER_" + fixture_variable: json.dumps(fixture),
        })
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", scheme, "-destination", f"id={args.device}",
                "-jobs", "3", "-parallel-testing-enabled", "NO", "-derivedDataPath", str(args.derived_data),
                "-resultBundlePath", str(args.result_bundle), "CODE_SIGN_IDENTITY=-",
                "COMPILER_INDEX_STORE_ENABLE=NO", *(f"-only-testing:{selector}" for selector in selectors),
            ], env=env, check=True)
            result = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle),
            ]))
            assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (len(selectors), 0, 0)
        finally:
            relay.closing = True
            relay.released.set()
            relay.released_next_encoder.set()
            relay.shutdown()
            thread.join()
            print(json.dumps(relay.receipt, sort_keys=True), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", nargs="?")
    platform = parser.add_mutually_exclusive_group()
    platform.add_argument("--apple-tv", action="store_true")
    platform.add_argument("--iphone-quality", action="store_true")
    platform.add_argument("--apple-tv-quality", action="store_true")
    parser.add_argument("--plugin-build", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    args = parser.parse_args()
    if args.device and (args.derived_data is None or args.result_bundle is None or args.result_bundle.exists()):
        parser.error("The simulator requires DerivedData and a fresh result bundle.")
    with TemporaryDirectory(prefix="moonfin-stock-secondary-hls-audio-") as temporary:
        root = Path(temporary)
        SECONDARY["write_episodes"](root)
        if args.iphone_quality or args.apple_tv_quality:
            write_quality_caption(root)
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        (root / "cache").mkdir()
        container = subprocess.check_output([
            "docker", "run", "--rm", "--detach", "--pull=never", "--publish", "127.0.0.1::8096",
            *(part for directory in ("media", "cache", "config") for part in
              ("--mount", f"type=bind,source={root / directory},target=/{directory}")),
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = prepare(address)
            print(json.dumps({"stockSecondaryAudio": stock["probe"]}, sort_keys=True), flush=True)
            if args.device:
                verify(args, address, stock, password)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
