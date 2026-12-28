#!/usr/bin/env python3
"""Verify native audio selection on one rendition of an authorized stock Jellyfin encode."""

import argparse
from array import array
from concurrent.futures import ThreadPoolExecutor
from http.client import HTTPConnection
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import shutil
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
from time import sleep
from urllib.parse import parse_qs, urlencode, urljoin, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
DIAGNOSTICS = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-playback-info.py"))
DVR = DIAGNOSTICS["DVR"]
LIBRARY = "HLS Audio Stock Library"
TITLE = "HLS Audio Stock Feature"
VIEWER = "HLS Audio Stock Viewer"
EDITION = "01 Verified Audio"
DECOY = "02 Other Audio"
CAPTION = "Authorized edition caption"
DECOY_CAPTION = "Other edition caption"
EDL = "0 4 0\n14 16 0\n"
SEED = DIAGNOSTICS["LIBRARY"]["TV_LIBRARY_CARD_PLAY_SEED"]
TEST = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockAppleTVChoosesCurrentJellyfinHLSServerAudio"
IPHONE_TEST = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneSwitchesHLSAudioOnTheSelectedEdition"


def create_media(root, with_srt=False):
    folder = root / "media" / f"{TITLE} (2025)"
    (folder / "edl").mkdir(parents=True)
    for edition, tones in ((EDITION, (440, 880)), (DECOY, (620, 1040))):
        stem = folder / f"{folder.name} - {edition}"
        subprocess.run([
            "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-threads", "2",
            "-f", "lavfi", "-i", "color=c=navy:s=640x360:r=24:d=96",
            "-f", "lavfi", "-i", f"sine=frequency={tones[0]}:duration=96",
            "-f", "lavfi", "-i", f"sine=frequency={tones[1]}:duration=96",
            "-map", "0:v:0", "-map", "1:a:0", "-map", "2:a:0",
            "-metadata:s:a:0", "language=eng", "-metadata:s:a:0", "title=English Signal",
            "-metadata:s:a:1", "language=jpn", "-metadata:s:a:1", "title=Japanese Signal",
            "-disposition:a:0", "default", "-disposition:a:1", "0",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "ultrafast", "-c:a", "aac",
            str(stem.with_suffix(".mkv")),
        ], check=True)
        stem.with_suffix(".nfo").write_text(f"<movie><title>{TITLE}</title><year>2025</year></movie>\n")
        text = (CAPTION if edition == EDITION else DECOY_CAPTION) if with_srt else "Caption decoy"
        end = "00:00:13,000" if with_srt else "00:00:36,000"
        stem.with_suffix(".en.srt").write_text(f"1\n00:00:04,000 --> {end}\n{text}\n")
        (folder / "edl" / (stem.name + ".edl")).write_text(EDL)


def prepare(address, with_srt=False):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    assert admin.request("/System/Info/Public")["Version"].startswith("12.4")
    admin.add_library(LIBRARY, "movies", "/media")
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    assert not login["User"]["Policy"]["IsAdministrator"]
    owner = login["User"]["Id"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    configuration = viewer.request("/Users/Me")["Configuration"]
    configuration.update(SubtitleMode="None", AudioLanguagePreference="eng")
    viewer.request("/Users/Configuration", "POST", configuration)
    assert viewer.request("/Users/Me")["Configuration"]["SubtitleMode"] == "None"
    admin.request("/Library/Refresh", "POST")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "SearchTerm": TITLE, "Fields": "MediaSources"})
    observed = []
    for _ in range(45):
        titles = viewer.request(f"/Users/{owner}/Items?{query}")["Items"]
        if len(titles) == 1:
            item = viewer.request(f"/Users/{owner}/Items/{titles[0]['Id']}?Fields=MediaSources")
            editions = item.get("MediaSources", [])
            source = next((row for row in editions if EDITION in row["Name"]), None)
            decoy = next((row for row in editions if DECOY in row["Name"]), None)
            if len(editions) == 2 and source and decoy:
                streams = source.get("MediaStreams", [])
                audio = sorted((row for row in streams if row["Type"] == "Audio"), key=lambda track: track["Index"])
                observed = [(track.get("Language"), track.get("Title"), track["IsDefault"]) for track in audio]
                if (observed == [("eng", "English Signal", True), ("jpn", "Japanese Signal", False)]
                        and any(row["Type"] == "Subtitle" for row in streams)):
                    break
        sleep(1)
    else:
        raise RuntimeError(f"Stock Jellyfin did not finish indexing both exact MKV editions and audio metadata: {observed!r}.")
    assert source["Container"] == decoy["Container"] == "mkv" and source["Id"] != decoy["Id"]
    assert viewer.request(f"/Plugins/Edl/ByItem/{item['Id']}?mediaSourceId={source['Id']}").decode().splitlines() == EDL.splitlines()
    caption = None
    decoy_caption_path = None
    if with_srt:
        sidecar, = [row for row in source["MediaStreams"] if row.get("IsExternal") and row.get("Type") == "Subtitle"
                    and row.get("Codec") in {"srt", "subrip"}]
        payload = viewer.request(f"/Videos/{item['Id']}/{source['Id']}/Subtitles/{sidecar['Index']}/Stream.js")
        rendered = payload.decode() if isinstance(payload, bytes) else json.dumps(payload)
        assert CAPTION in rendered and DECOY_CAPTION not in rendered
        other_sidecar, = [row for row in decoy["MediaStreams"] if row.get("IsExternal") and row.get("Type") == "Subtitle"
                          and row.get("Codec") in {"srt", "subrip"}]
        decoy_caption_path = other_sidecar["Path"]
        assert decoy_caption_path and sidecar["Path"] and decoy_caption_path != sidecar["Path"]
        assert other_sidecar["Index"] == sidecar["Index"]
        caption = {"index": sidecar["Index"], "text": CAPTION}
    library, = [row["Id"] for row in viewer.request(f"/Users/{owner}/Views")["Items"] if row["Name"] == LIBRARY]
    return {"owner": owner, "library": library, "item": item["Id"], "source": source["Id"],
            "edition": source["Name"], "decoy": decoy["Id"], "audio": [track["Index"] for track in audio],
            "caption": caption, "decoyCaptionPath": decoy_caption_path}, password


def frequency(segment):
    streams = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "a", "-show_entries", "stream=index", "-of", "json", "pipe:",
    ], input=segment, stderr=subprocess.DEVNULL))["streams"]
    if len(streams) != 1:
        raise ValueError("Expected one actual in-band audio stream.")
    samples = subprocess.check_output([
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-i", "pipe:",
        "-map", "0:a:0", "-t", "0.7", "-ac", "1", "-ar", "8000", "-f", "s16le", "pipe:",
    ], input=segment, stderr=subprocess.DEVNULL)
    pcm = array("h", samples)[800:]
    if len(pcm) < 1600 or max(map(abs, pcm)) < 250:
        raise ValueError("Expected enough decoded stock audio samples.")
    return round(8000 * sum(a <= 0 < b for a, b in zip(pcm, pcm[1:])) / len(pcm))


class AudioRelay(DIAGNOSTICS["DiagnosticRelay"]):
    def viewer_token(self, query):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return token[1] if token else query.get("api_key") or query.get("apikey")

    def authorized(self, query):
        return self.viewer_token(query) in self.server.tokens

    def request_rejection(self, path, query, body):
        exact_plan = self.command == "POST" and path == f"/Items/{self.server.fixture_item}/PlaybackInfo"
        self.mismatches_caption = (self.server.mode == "mismatched-caption" and exact_plan and body and self.authorized(query)
                                   and json.loads(body).get("AudioStreamIndex") == self.server.stock["audio"][1])
        if (self.server.mode in {"held", "refused"} and path == "/Sessions/Playing/Stopped"
                and body and self.authorized(query)):
            report = json.loads(body)
            with self.server.lock:
                first = next((row for row in self.server.receipt["events"] if row["event"] == "start"), None)
                switching = any(row["requestedAudioIndex"] == self.server.stock["audio"][1]
                                for row in self.server.receipt["events"] if row["event"] == "negotiate")
                held = (switching and first and not self.server.intercepted and report.get("ItemId") == first["item"]
                        and report.get("MediaSourceId") == first["source"] and report.get("PlaySessionId") == first["session"])
                if held:
                    self.server.intercepted = True
                    self.server.receipt["events"].append(dict(first, event="stopPending", ticks=report["PositionTicks"]))
            if held and (self.server.mode == "refused" or not self.server.released.wait(timeout=20)):
                self.observe_response(path, query, body, 409)
                return 409
        return super().request_rejection(path, query, body)

    def observe_response(self, path, query, body, status):
        if self.command in {"POST", "PATCH"} and path.lower().startswith("/users/") and path.lower().endswith("/configuration"):
            with self.server.lock:
                self.server.receipt["viewerConfigurationWrites"] += 1
        return super().observe_response(path, query, body, status)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
        server = self.server
        session, source = query.get("playsessionid"), query.get("mediasourceid")
        token = self.viewer_token(query)
        if status == 200 and route.path == f"/Items/{server.fixture_item}/PlaybackInfo" and self.command == "POST":
            plan = json.loads(body)
            if exact := next((row for row in plan.get("MediaSources", []) if row["Id"] == server.stock["source"]), None):
                if getattr(self, "mismatches_caption", False):
                    caption, = [row for row in exact["MediaStreams"] if row.get("Type") == "Subtitle"
                                and row["Index"] == server.stock["caption"]["index"] and row.get("IsExternal")]
                    caption["Path"] = server.stock["decoyCaptionPath"]
                    body = json.dumps(plan).encode()
                    with server.lock:
                        server.receipt["mismatchedCaptions"] += 1
                with server.lock:
                    server.receipt["plans"].append({"session": plan.get("PlaySessionId"),
                                                    "source": exact["Id"], "defaultAudio": exact.get("DefaultAudioStreamIndex")})
        if status == 200 and body.startswith(b"#EXTM3U") and session and token in server.tokens:
            lines = body.decode().splitlines()
            with server.lock:
                server.receipt["playlists"].append({
                    "session": session, "source": source,
                    "audioGroups": sum(line.startswith("#EXT-X-MEDIA:") and "TYPE=AUDIO" in line for line in lines),
                    "audioIndex": query.get("audiostreamindex"), "subtitleIndex": query.get("subtitlestreamindex"),
                })
                media = []
                elapsed = 0.0
                duration = None
                for line in lines:
                    if line.startswith("#EXTINF:"):
                        duration = float(line.removeprefix("#EXTINF:").split(",", 1)[0])
                    elif duration is not None and line and not line.startswith("#"):
                        media.append((elapsed, line))
                        elapsed += duration
                        duration = None
                if (source == server.stock["source"] and media and session not in server.sampled and not server.closing):
                    server.sampled.add(session)
                    init = next((match[1] for line in lines if line.startswith("#EXT-X-MAP:")
                                 and (match := re.search(r'URI="([^"]+)"', line))), None)
                    server.samples.submit(self.sample_rendition, self.path, session, source, token, init, media)
        return super().reply(status, body, content_type, headers)

    def sample_rendition(self, playlist, session, source, token, init, media):
        server = self.server

        def read(relative):
            target = urlsplit(urljoin(server.upstream.geturl() + playlist, relative))
            if target.scheme != "http" or target.netloc != server.upstream.netloc:
                raise ValueError("The stock fixture segment escaped its exact origin.")
            resource = target.path + ("?" + target.query if target.query else "")
            connection = HTTPConnection(target.hostname, target.port, timeout=8)
            try:
                connection.request("GET", resource, headers={"X-Emby-Token": token})
                response = connection.getresponse()
                if response.status != 200:
                    raise ValueError(f"Stock media segment returned HTTP {response.status}.")
                return response.read()
            finally:
                connection.close()

        start = None
        for _ in range(80):
            with server.lock:
                if server.closing:
                    return
                start = next((row for row in server.receipt["events"] if row["event"] == "start"
                              and row["session"] == session and row["source"] == source and row["authorized"]), None)
            if start:
                break
            sleep(0.15)
        if not start:
            return

        position = (start["ticks"] or 0) / 10_000_000
        current = max((index for index, (time, _) in enumerate(media) if time <= position), default=0)
        candidates = [uri for _, uri in media[current:current + 2]]
        if current:
            candidates.append(media[current - 1][1])
        last_error = "No stock media segment could be decoded."
        for _ in range(8):
            with server.lock:
                if server.closing:
                    return
            try:
                header = read(init) if init else b""
                for candidate in candidates:
                    try:
                        tone = frequency(header + read(candidate))
                    except (ValueError, OSError, subprocess.CalledProcessError) as error:
                        last_error = str(error)
                        continue
                    with server.lock:
                        server.receipt["signals"].append({"session": session, "source": source,
                                                          "frequency": tone, "authorized": True})
                    return
            except (OSError, ValueError) as error:
                last_error = str(error)
            sleep(0.4)
        with server.lock:
            server.receipt["sampleErrors"].append(last_error)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--platform", choices=("tvos", "iphone"), default="tvos")
    parser.add_argument("--plugin-build", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--mode", choices=("held", "refused", "mismatched-caption"), default="held")
    parser.add_argument("--caption-srt", action="store_true", help="Select and retain the exact stock external SRT.")
    args = parser.parse_args()
    if args.caption_srt and args.platform != "tvos":
        parser.error("--caption-srt requires tvos")
    if args.mode == "mismatched-caption" and not args.caption_srt:
        parser.error("mismatched-caption requires --caption-srt")
    if args.result_bundle.exists():
        parser.error("--result-bundle must be fresh")
    with TemporaryDirectory(prefix="moonfin-stock-hls-audio-") as temp:
        root = Path(temp)
        create_media(root, args.caption_srt)
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        (root / "cache").mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache", "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = prepare(address, args.caption_srt)
            print("Stock authorized both distinct MKV editions, exact audio indices and EDL.", flush=True)
            if args.caption_srt:
                print("The ordinary viewer could read the exact edition's external SRT cue.", flush=True)
            with (ThreadingHTTPServer(("127.0.0.1", 0), AudioRelay) as relay,
                  ThreadPoolExecutor(max_workers=2) as samples):
                relay.upstream, relay.viewer_id = urlsplit(address), stock["owner"]
                relay.fixture_item, relay.fixture_key = stock["item"], secrets.token_urlsafe(24)
                relay.lock, relay.released = Lock(), Event()
                relay.stock, relay.mode, relay.samples = stock, args.mode, samples
                relay.sampled = set()
                relay.receipt = {"events": [], "plans": [], "playlists": [], "signals": [], "sampleErrors": [],
                                 "audioIndices": stock["audio"], "caption": stock["caption"], "mismatchedCaptions": 0,
                                 "viewerConfigurationWrites": 0}
                relay.tokens, relay.intercepted, relay.closing = set(), False, False
                relay.quality_stop = relay.inline_scrub = relay.inline_capture = None
                relay.recognizes_subtitle_reads = True
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                env = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": VIEWER,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED": stock["library"],
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_STANDALONE_STEPS": "hls-audio-" + ("srt-" if args.caption_srt else "") + args.mode,
                    "TEST_RUNNER_MOONFIN_TV_PLAYBACK_INFO_ITEM": stock["item"],
                    "TEST_RUNNER_MOONFIN_TV_PLAYBACK_INFO_SOURCE": stock["source"],
                    "TEST_RUNNER_MOONFIN_TV_PLAYBACK_INFO_CUT": stock["edition"],
                })
                iphone = args.platform == "iphone"
                if iphone:
                    env["TEST_RUNNER_MOONFIN_IPHONE_JELLYFIN_HLS_AUDIO"] = args.mode
                scheme = "MoonfinNative" if iphone else "MoonfinNativeTV"
                tests = (IPHONE_TEST,) if iphone else (SEED, TEST)
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", scheme, "-destination", f"id={args.device}",
                        "-derivedDataPath", str(args.derived_data), "-resultBundlePath", str(args.result_bundle),
                        "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", *(f"-only-testing:{test}" for test in tests),
                    ], env=env, check=True)
                    summary = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle),
                    ]))
                    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
                finally:
                    with relay.lock:
                        relay.closing = True
                    relay.released.set()
                    relay.shutdown()
                    thread.join()
                    samples.shutdown(wait=True)
                    print(json.dumps(relay.receipt, sort_keys=True), flush=True)
                    print(json.dumps({"stockHLSVideoProcessing": DIAGNOSTICS["video_processing"](root / "config")}), flush=True)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
