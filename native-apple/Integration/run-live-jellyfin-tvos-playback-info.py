#!/usr/bin/env python3
"""Exercise signed Apple TV playback diagnostics with disposable stock Jellyfin and real EDL."""

import argparse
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
from urllib.parse import urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
LIBRARY = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
DVR = LIBRARY["DVR"]
TITLE = "Playback Diagnostics Fixture"
DECOY = "Unplayed Diagnostics Fixture"
VIEWER = "Playback Diagnostics Viewer"
SELECTED_CUT = "Verified Cut"
OTHER_CUT = "Unplayed Cut"
EDL = "0 4 0\n"
TEST = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinPlaybackInformationKeepsThePausedSource"
QUALITY_TEST = "MoonfinNativeTVUITests/StreamingQualityUITests/testStockJellyfinQualityResolvesOnlyThePlayingEdition"


class DiagnosticRelay(LIBRARY["LibraryRelay"]):
    do_DELETE = LIBRARY["LibraryRelay"].exchange

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        fields = urlsplit(self.path).path.strip("/").split("/")
        if status == 200 and self.server.quality_stop and len(fields) == 3 and fields[0] == "Items" and fields[2] == "PlaybackInfo":
            session = json.loads(body).get("PlaySessionId")
            with self.server.lock:
                for event in reversed(self.server.receipt["events"]):
                    if event["event"] == "negotiate" and event["item"] == fields[1] and event["session"] is None:
                        event["session"] = session
                        break
        super().reply(status, body, content_type, headers)

    def catalog_rejection(self, path, query):
        if path != "/Sessions/Playing/Stopped" or not self.server.quality_stop:
            return None
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            if self.server.intercepted_stop or not token or token[1] not in self.server.tokens:
                return None
            events = self.server.receipt["events"]
            active = next((entry for entry in events if entry["event"] == "start"), None)
            changing_quality = any(entry["event"] == "negotiate" and entry["bitrate"] == 2_000_000 for entry in events)
            if not active or not changing_quality:
                return None
            self.server.intercepted_stop = True
            self.server.receipt["events"].append(dict(active, event="stopPending"))
        if self.server.quality_stop == "held" and self.server.released.wait(timeout=24):
            return None
        length = int(self.headers.get("Content-Length", "0"))
        report = self.rfile.read(length)
        self.observe_response(path, query, report, 409)
        return 409

    def observe_response(self, path, query, body, status):
        fields = path.strip("/").split("/")
        if path in {"/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"}:
            event = {"/Sessions/Playing": "start", "/Sessions/Playing/Progress": "progress",
                     "/Sessions/Playing/Stopped": "stop"}[path]
            report = json.loads(body)
            item, source = report.get("ItemId"), report.get("MediaSourceId")
        elif len(fields) == 3 and fields[0] == "Items" and fields[2] == "PlaybackInfo":
            event, item, report = "negotiate", fields[1], json.loads(body) if body else {}
            source = report.get("MediaSourceId", query.get("mediasourceid"))
        elif len(fields) == 4 and fields[:3] == ["Plugins", "Edl", "ByItem"]:
            event, item, source, report = "edl", fields[-1], query.get("mediasourceid"), {}
        elif path == "/Videos/ActiveEncodings" and self.command == "DELETE":
            event, item, source, report = "encoderRelease", self.server.fixture_item, None, {}
        elif len(fields) >= 3 and fields[0].lower() == "videos" and self.command == "GET":
            if fields[-1].endswith(".m3u8"):
                event = "hls"
            elif fields[-1].startswith("stream"):
                event = "stream"
            else:
                return
            item, source, report = fields[1], query.get("mediasourceid"), {}
        else:
            return
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        token_value = token[1] if token else query.get("api_key")
        with self.server.lock:
            self.server.receipt["events"].append({
                "event": event, "item": item, "source": source,
                "session": report.get("PlaySessionId", query.get("playsessionid")),
                "ticks": report.get("PositionTicks"), "paused": report.get("IsPaused"),
                "bitrate": report.get("MaxStreamingBitrate") if event == "negotiate" else None,
                "videoBitrate": int(query["videobitrate"]) if event == "hls" and query.get("videobitrate", "").isdigit() else None,
                "method": report.get("PlayMethod"), "status": status,
                "videoStreamCopy": query.get("allowvideostreamcopy") if event == "hls" else None,
                "authorized": token_value in self.server.tokens,
            })


def write_movie(output, codec, size, high_bitrate=False, duration=48):
    arguments = [
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-threads", "2",
        "-f", "lavfi", "-i", f"testsrc2=size={size}:rate=24:duration={duration}",
        "-f", "lavfi", "-i", f"sine=frequency=550:duration={duration}",
        "-c:v", codec, "-pix_fmt", "yuv420p", "-c:a", "aac",
    ]
    if codec == "libx264":
        arguments += ["-preset", "ultrafast"]
    if high_bitrate:
        arguments += ["-b:v", "4M", "-minrate", "4M", "-maxrate", "4M", "-bufsize", "8M",
                      "-x264-params", "nal-hrd=cbr:force-cfr=1"]
    if output.suffix == ".mp4":
        arguments += ["-movflags", "+faststart"]
    subprocess.run([*arguments, str(output)], check=True)


def arrange_media(media, mode, quality_stop=None):
    for name in (TITLE, DECOY):
        folder = media / f"{name} (2025)"
        folder.mkdir(parents=True)
        kind = mode if name == TITLE else "direct"
        codec = "mpeg4" if kind == "encode" else "libx264"
        extension = "mp4" if kind == "direct" else "mkv"
        stem = folder.name
        if name == TITLE and mode == "direct":
            stem += f" - {SELECTED_CUT}"
            write_movie(folder / f"{folder.name} - {OTHER_CUT}.mp4", "libx264", "320x180")
        testing_quality = name == TITLE and quality_stop is not None
        duration = 70 if testing_quality and quality_stop == "refused" else 48
        write_movie(folder / f"{stem}.{extension}", codec, "640x360", high_bitrate=testing_quality, duration=duration)
        metadata = f"<movie><title>{name}</title><year>2025</year></movie>\n"
        for movie in folder.glob(f"*.{extension}"):
            movie.with_suffix(".nfo").write_text(metadata)
        if name == TITLE:
            sidecar = folder / "edl"
            sidecar.mkdir()
            (sidecar / f"{stem}.edl").write_text(EDL)
            (folder / f"{stem}.en.srt").write_text("1\n00:00:05,000 --> 00:00:12,000\nKnown source\n")


def arrange_viewer(address, mode, quality_stop=None):
    administrator = DVR["Jellyfin"](address)
    DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
    administrator.add_library("Playback Diagnostics", "movies", "/media")
    configuration = administrator.request("/System/Configuration")
    configuration["MinResumeDurationSeconds"] = 0
    administrator.request("/System/Configuration", "POST", configuration)
    password = secrets.token_urlsafe(18)
    administrator.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    user = login["User"]
    assert not user["Policy"]["IsAdministrator"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    sleep(2)
    administrator.request("/Library/Refresh", "POST")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "Fields": "MediaSources"})
    for _ in range(45):
        movies = viewer.request(f"/Users/{user['Id']}/Items?{query}")["Items"]
        candidates = [item for item in movies if item["Name"].startswith(TITLE) and item.get("MediaSources")]
        if candidates and any(movie["Name"] == DECOY for movie in movies):
            if mode != "direct" or any(len(candidate["MediaSources"]) == 2 for candidate in candidates):
                break
        sleep(1)
    else:
        labels = [(movie["Name"], len(movie.get("MediaSources", []))) for movie in movies]
        raise RuntimeError(f"Stock Jellyfin did not expose the exact diagnostics fixture: {labels!r}.")
    item_id = next(candidate["Id"] for candidate in candidates
                   if mode != "direct" or len(candidate["MediaSources"]) == 2)
    film = viewer.request(f"/Users/{user['Id']}/Items/{item_id}?Fields=MediaSources")
    sources = film["MediaSources"]
    cut = ""
    if mode == "direct":
        source, = [entry for entry in sources if SELECTED_CUT in entry["Name"]]
        assert len(sources) == 2 and any(OTHER_CUT in entry["Name"] for entry in sources)
        cut = source["Name"]
    else:
        source, = sources
    source_id = source["Id"]
    if quality_stop and source["Bitrate"] <= 2_000_000:
        raise RuntimeError("The stock quality fixture must start above the requested 2 Mbps cap.")
    video = next(track for track in source["MediaStreams"] if track["Type"] == "Video")
    assert video["Codec"] == ("mpeg4" if mode == "encode" else "h264")
    assert source["Container"] == ("mp4" if mode == "direct" else "mkv")
    export = viewer.request(f"/Plugins/Edl/ByItem/{item_id}?" + urlencode({"mediaSourceId": source_id}))
    assert export.decode().splitlines() == EDL.splitlines()
    bookmark = f"/UserItems/{item_id}/UserData"
    viewer.request(bookmark, "POST", {"PlaybackPositionTicks": 20_000_000})
    assert viewer.request(bookmark)["PlaybackPositionTicks"] == 20_000_000
    library = next(library["Id"] for library in viewer.request(f"/Users/{user['Id']}/Views")["Items"]
                   if library["Name"] == "Playback Diagnostics")
    version = administrator.request("/System/Info/Public")["Version"]
    print(f"Stock Jellyfin {version} verified authorized {source['Container']}/{video['Codec']} and plugin EDL.", flush=True)
    return password, user["Id"], library, item_id, source_id, cut


def video_processing(config):
    codecs = set()
    for log in (config / "log").glob("FFmpeg*.log"):
        content = log.read_text(errors="replace")
        if "-hls_time" in content:
            codecs.update(re.findall(r"-(?:codec|c):v:(?:0|\d+) ([-A-Za-z0-9_]+)", content))
    return sorted(codecs)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--mode", choices=("direct", "remux", "encode"), default="direct")
    parser.add_argument("--quality-stop", choices=("held", "refused"),
                        help="Exercise a quality replan holding or refusing the original exact Stop.")
    parser.add_argument("--plugin-build", type=Path, required=True, help="Output of the local Jellyfin EDL plugin build")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    arguments = parser.parse_args()
    if not (arguments.plugin_build / "Jellyfin.Plugin.Edl.dll").is_file():
        parser.error("--plugin-build must point to a compiled local EDL plugin.")
    if arguments.quality_stop and arguments.mode != "direct":
        parser.error("--quality-stop starts with the exact eligible Direct Play edition.")
    if arguments.result_bundle.exists():
        parser.error("--result-bundle must point to a new test result.")

    with TemporaryDirectory(prefix="moonfin-tv-playback-info-") as temporary:
        root = Path(temporary)
        arrange_media(root / "media", arguments.mode, arguments.quality_stop)
        shutil.copytree(arguments.plugin_build, root / "config/plugins/Edl")
        (root / "cache").mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            port = subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            address = "http://" + port
            password, viewer, library, item, source, cut = arrange_viewer(address, arguments.mode, arguments.quality_stop)
            with ThreadingHTTPServer(("127.0.0.1", 0), DiagnosticRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = viewer
                relay.fixture_item = item
                relay.quality_stop = arguments.quality_stop
                relay.intercepted_stop = False
                relay.released = Event()
                relay.lock = Lock()
                relay.tokens = set()
                relay.receipt = {"events": []}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                env = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": VIEWER,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED": library,
                    "TEST_RUNNER_MOONFIN_TV_PLAYBACK_INFO_ITEM": item,
                    "TEST_RUNNER_MOONFIN_TV_PLAYBACK_INFO_SOURCE": source,
                    "TEST_RUNNER_MOONFIN_TV_PLAYBACK_INFO_CUT": cut,
                    "TEST_RUNNER_MOONFIN_TV_PLAYBACK_INFO_MODE": arguments.mode,
                    "TEST_RUNNER_MOONFIN_TV_QUALITY_STOP": arguments.quality_stop or "",
                })
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", "MoonfinNativeTV", "-destination", f"id={arguments.device}",
                        "-derivedDataPath", str(arguments.derived_data), "-resultBundlePath", str(arguments.result_bundle),
                        "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", "-only-testing:" + LIBRARY["TV_LIBRARY_CARD_PLAY_SEED"],
                        "-only-testing:" + (QUALITY_TEST if arguments.quality_stop else TEST),
                    ], env=env, check=True)
                    result = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(arguments.result_bundle),
                    ]))
                    assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (2, 0, 0)
                finally:
                    relay.released.set()
                    relay.shutdown()
                    thread.join()
                    print(json.dumps(relay.receipt, sort_keys=True), flush=True)
                    codecs = video_processing(root / "config")
                    print(json.dumps({"stockHLSVideoProcessing": codecs}), flush=True)
            if arguments.mode == "remux" and "copy" not in codecs:
                raise RuntimeError("Stock Jellyfin did not verify video stream copy for the HLS fixture.")
            if (arguments.mode == "encode" or arguments.quality_stop == "held") and not any(codec != "copy" for codec in codecs):
                raise RuntimeError("Stock Jellyfin did not verify video encoding for the HLS fixture.")
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
