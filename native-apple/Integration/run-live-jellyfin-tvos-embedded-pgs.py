#!/usr/bin/env python3
"""Verify exact authenticated embedded bitmap playback on a stock Jellyfin stream."""

import argparse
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
from threading import Lock, Thread
from time import sleep
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
DIAGNOSTICS = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-playback-info.py"))
DVR = DIAGNOSTICS["DVR"]
BITMAP = runpy.run_path(str(NATIVE / "Integration/run-silo-bitmap-subtitle-fixture.py"))["write_bitmap"]
TITLE = "Embedded PGS Fixture"
LIBRARY = "Embedded PGS Movies"
VIEWER = "Embedded PGS Viewer"
CUT = "Selected MKV"
EDL = "0 8 0\n18 26 0\n"
SEED = "MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVStockJellyfinPreplaySubtitleViewer"
TESTS = {
    "in-player": "testStockJellyfinAppleTVSelectsTheExactEmbeddedPGSOnItsActiveSource",
    "details": "testStockJellyfinAppleTVDetailsStartsTheExactEmbeddedPGSAndAudio",
}


def make_media(root, entry):
    folder = root / "media" / f"{TITLE} (2025)"
    (folder / "edl").mkdir(parents=True)
    selected = folder / f"{folder.name} - {CUT}"
    alternate = folder / f"{folder.name} - Other MKV"
    video = root / "video.mp4"
    DIAGNOSTICS["write_movie"](video, "libx264", "640x360", duration=90, color="navy", dual_audio=True)
    chosen = root / "chosen.sup"
    first = root / "yellow.sup"
    second = root / "green.sup"
    competitor = root / "decoy.sup"
    frame_count = 16 if entry == "details" else 1
    BITMAP(first, display_times=tuple(7.8 + i * 0.6 for i in range(frame_count)), clear_time=20)
    BITMAP(second, display_times=tuple(25.8 + i * 0.6 for i in range(frame_count)), clear_time=86, color=(145, 34, 54))
    chosen.write_bytes(first.read_bytes() + second.read_bytes())
    BITMAP(competitor, display_times=(4,), clear_time=86, color=(114, 210, 225))
    for edition, first_bitmap in ((selected, chosen), (alternate, competitor)):
        subprocess.run([
            "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-copyts", "-i", str(video),
            "-f", "sup", "-i", str(first_bitmap), "-f", "sup", "-i", str(competitor),
            "-map", "0:v", "-map", "0:a", "-map", "1:s", "-map", "2:s", "-c", "copy",
            "-metadata:s:s:0", "language=spa", "-metadata:s:s:0", "title=Exact Embedded Bitmap",
            "-metadata:s:s:1", "language=spa", "-metadata:s:s:1", "title=Other Embedded Bitmap",
            "-disposition:s:0", "0", "-disposition:s:1", "forced", str(edition.with_suffix(".mkv")),
        ], check=True)
        edition.with_suffix(".nfo").write_text(f"<movie><title>{TITLE}</title><year>2025</year></movie>\n")
    (folder / "edl" / f"{selected.name}.edl").write_text(EDL)


def prepare(address):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    assert version.startswith("12.4"), version
    admin.add_library(LIBRARY, "movies", "/media")
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    assert not login["User"]["Policy"]["IsAdministrator"]
    user = login["User"]["Id"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    configuration = viewer.request("/Users/Me")["Configuration"]
    configuration["SubtitleMode"] = "None"
    viewer.request("/Users/Configuration", "POST", configuration)
    admin.request("/Library/Refresh", "POST")
    listing = urlencode({"UserId": user, "Recursive": "true", "IncludeItemTypes": "Movie", "Fields": "MediaSources",
                         "SearchTerm": TITLE})
    for _ in range(45):
        hits = viewer.request(f"/Items?{listing}")["Items"]
        versions = [movie for movie in hits if movie["Name"] == TITLE and len(movie.get("MediaSources", [])) == 2]
        if len(versions) == 1:
            item = versions[0]["Id"]
            detail = viewer.request(f"/Users/{user}/Items/{item}?Fields=MediaSources")
            if detail["Name"] == TITLE and len(detail.get("MediaSources", [])) == 2:
                break
        sleep(1)
    else:
        raise RuntimeError("Stock Search did not expose the finalized movie with both exact Matroska editions.")
    source, = [row for row in detail["MediaSources"] if CUT in row["Name"]]
    alternate, = [row for row in detail["MediaSources"] if "Other MKV" in row["Name"]]
    assert source["Container"] == alternate["Container"] == "mkv"
    source_id = source["Id"]
    exported = viewer.request(f"/Plugins/Edl/ByItem/{item}?" + urlencode({"mediaSourceId": source_id}))
    assert exported.decode().strip() == EDL.strip()
    bitmap, = [track for track in source["MediaStreams"] if track.get("Title") == "Exact Embedded Bitmap"]
    decoy, = [track for track in source["MediaStreams"] if track.get("Title") == "Other Embedded Bitmap"]
    assert bitmap["Codec"].lower() == decoy["Codec"].lower() == "pgssub"
    assert bitmap["IsExternal"] is False and decoy["IsExternal"] is False and decoy["IsForced"]
    japanese, = [track for track in source["MediaStreams"] if track["Type"] == "Audio" and track.get("Language") == "jpn"]
    default_audio, = [track for track in source["MediaStreams"] if track["Type"] == "Audio" and track.get("IsDefault")]
    assert default_audio.get("Language") == "eng" and default_audio["Index"] != japanese["Index"]

    def embedded(source, index):
        return viewer.request(f"/Videos/{item}/{source}/Subtitles/{index}/0/Stream.pgssub")

    extracted = embedded(source_id, bitmap["Index"])
    forced = embedded(source_id, decoy["Index"])
    other = embedded(alternate["Id"], bitmap["Index"])
    assert all(contents.startswith(b"PG") for contents in (extracted, forced, other))
    assert sha256(extracted).digest() not in {sha256(forced).digest(), sha256(other).digest()}
    cue_seconds = []
    position = 0
    while position + 13 <= len(extracted):
        packet = extracted[position:position + 13]
        assert packet.startswith(b"PG")
        size = int.from_bytes(packet[11:13], "big")
        payload = extracted[position + 13:position + 13 + size]
        if packet[10] == 0x16 and len(payload) > 10 and payload[10] > 0:
            cue_seconds.append(int.from_bytes(packet[2:6], "big") / 90_000)
        position += 13 + size
    assert cue_seconds[0] == 7.8 and 25.8 in cue_seconds, cue_seconds
    library, = [row["Id"] for row in viewer.request(f"/Users/{user}/Views")["Items"] if row["Name"] == LIBRARY]
    return {
        "version": version, "item": item, "source": source_id, "alternate": alternate["Id"], "title": detail["Name"],
        "cut": source["Name"], "alternateCut": alternate["Name"], "library": library, "viewer": user,
        "bitmap": bitmap["Index"], "decoy": decoy["Index"], "defaultAudio": default_audio["Index"],
        "bitmapName": bitmap["Title"], "decoyName": decoy["Title"],
        "audio": japanese["Index"], "audioName": japanese["DisplayTitle"], "cueSeconds": cue_seconds,
        "selectedSHA256": sha256(extracted).hexdigest(), "forcedSHA256": sha256(forced).hexdigest(),
        "alternateSHA256": sha256(other).hexdigest(),
    }, password


class EmbeddedPGSRelay(DIAGNOSTICS["DiagnosticRelay"]):
    def request_rejection(self, path, query, body):
        if self.server.denied_extract and self.command == "GET" and path == self.server.denied_extract:
            self.observe_response(path, query, body, self.server.extraction_status)
            return self.server.extraction_status
        if self.server.refuse_startup_release and self.command == "DELETE" and path == "/Videos/ActiveEncodings":
            with self.server.lock:
                planned = next((event.get("session") for event in self.server.receipt["events"]
                                if event["event"] == "negotiate" and event["source"] == self.server.stock["source"]), None)
            if planned and query.get("playsessionid") == planned:
                self.observe_response(path, query, body, 409)
                return 409
        return None

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if status == 200 and path.lower().endswith(".m3u8"):
            route = {"source": query.get("mediasourceid"), "audio": query.get("audiostreamindex"),
                     "session": query.get("playsessionid")}
            with self.server.lock:
                if route not in self.server.receipt["audioRoutes"]:
                    self.server.receipt["audioRoutes"].append(route)
                caption_route = dict(route, subtitle=query.get("subtitlestreamindex"), method=query.get("subtitlemethod"))
                if caption_route not in self.server.receipt["captionRoutes"]:
                    self.server.receipt["captionRoutes"].append(caption_route)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", nargs="?", help="Dedicated Apple simulator UDID")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="tvos")
    parser.add_argument("--plugin-build", required=True, type=Path)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    parser.add_argument("--entry", choices=TESTS, default="in-player")
    parser.add_argument("--deny-extraction", action="store_true", help="Return 404 for the one exact selected SUP extraction")
    parser.add_argument("--forbid-extraction", action="store_true", help="Return 403 for the one exact selected iPhone SUP extraction")
    parser.add_argument("--refuse-startup-release", action="store_true", help="Refuse release of the iPhone Details plan after its exact 404 extract")
    parser.add_argument("--probe-only", action="store_true", help="Check authenticated stock extraction without running Xcode")
    parser.add_argument("--iphone-pgs-delay", action="store_true", help="Check paused primary bitmap timing on iPhone.")
    arguments = parser.parse_args()
    if not arguments.probe_only and not all((arguments.device, arguments.derived_data, arguments.result_bundle)):
        parser.error("Provide a simulator, DerivedData and result bundle, or use --probe-only.")
    iphone = arguments.platform == "iphone"
    iphone_details = iphone and arguments.entry == "details"
    if arguments.iphone_pgs_delay and (not iphone or iphone_details or arguments.deny_extraction or arguments.forbid_extraction):
        parser.error("--iphone-pgs-delay requires the authorized iPhone in-player extraction.")
    if not iphone and arguments.deny_extraction and arguments.entry != "details":
        parser.error("Apple TV uses --deny-extraction with its Details workflow.")
    if arguments.forbid_extraction and (not iphone or arguments.deny_extraction):
        parser.error("Use --forbid-extraction by itself for the iPhone workflow.")
    if arguments.refuse_startup_release and (not iphone_details or not arguments.deny_extraction):
        parser.error("Use --refuse-startup-release with iPhone Details and --deny-extraction.")
    status = 403 if arguments.forbid_extraction else 404 if arguments.deny_extraction else None
    with TemporaryDirectory(prefix="moonfin-stock-embedded-pgs-") as temporary:
        root = Path(temporary)
        make_media(root, arguments.entry)
        shutil.copytree(arguments.plugin_build, root / "config/plugins/Edl")
        (root / "cache").mkdir()
        container = subprocess.check_output([
            "docker", "run", "--rm", "--detach", "--publish", "127.0.0.1::8096",
            "--label", f"org.moonfin.fixture=stock-{arguments.platform}-embedded-pgs",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly", "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = prepare(address)
            print(json.dumps({"stock": stock}), flush=True)
            if arguments.probe_only:
                return
            with ThreadingHTTPServer(("127.0.0.1", 0), EmbeddedPGSRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = stock["viewer"]
                relay.fixture_item = stock["item"]
                relay.stock = stock
                relay.denied_extract = (f"/Videos/{stock['item']}/{stock['source']}/Subtitles/{stock['bitmap']}/0/Stream.pgssub"
                                        if status is not None else None)
                relay.extraction_status = status
                relay.iphone_preplay_pgs = iphone_details
                relay.refuse_startup_release = arguments.refuse_startup_release
                relay.quality_stop = None
                relay.recognizes_subtitle_reads = True
                relay.inline_capture = None
                relay.inline_scrub = None
                relay.lock = Lock()
                relay.tokens = set()
                relay.receipt = {"events": [], "audioRoutes": [], "captionRoutes": []}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                environment = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_USER": VIEWER,
                    "TEST_RUNNER_MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_USER_ID": relay.viewer_id,
                    "TEST_RUNNER_MOONFIN_TV_EMBEDDED_PGS_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_EMBEDDED_PGS_STOCK": json.dumps(stock),
                    "TEST_RUNNER_MOONFIN_TV_EMBEDDED_PGS_DETAILS": (
                        "fallback" if arguments.deny_extraction else "local") if arguments.entry == "details" else "",
                })
                if iphone:
                    environment.update({
                        "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": f"http://127.0.0.1:{relay.server_port}",
                        "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": VIEWER,
                        "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
                        "TEST_RUNNER_MOONFIN_IPHONE_EMBEDDED_PGS_KEY": relay.fixture_key,
                        "TEST_RUNNER_MOONFIN_IPHONE_EMBEDDED_PGS_STOCK": json.dumps({**stock, "firstCue": 7.8}),
                        "TEST_RUNNER_MOONFIN_IPHONE_EMBEDDED_PGS_STATUS": str(status or 200),
                        "TEST_RUNNER_MOONFIN_IPHONE_EMBEDDED_PGS_RELEASE_STATUS": str(409 if arguments.refuse_startup_release else 204),
                    })
                    scheme = "MoonfinNative"
                    test = ("testStockJellyfinIPhoneDetailsStartsExactEmbeddedPGSAndAudio" if iphone_details
                            else "testStockJellyfinIPhoneSelectsEmbeddedPGSOnItsActiveSource")
                    if arguments.iphone_pgs_delay:
                        test = "testStockJellyfinIPhoneAdjustsPrimaryEmbeddedPGSDelayOnTheActiveSource"
                    tests = ["MoonfinNativeUITests/PlaybackInformationUITests/" + test]
                else:
                    scheme = "MoonfinNativeTV"
                    tests = [SEED, "MoonfinNativeTVUITests/PlaybackInformationUITests/" + TESTS[arguments.entry]]
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                        "-destination", f"id={arguments.device}", "-jobs", "3", "-parallel-testing-enabled", "NO",
                        "-derivedDataPath", str(arguments.derived_data), "-resultBundlePath", str(arguments.result_bundle),
                        "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", *["-only-testing:" + case for case in tests],
                    ], env=environment, check=True)
                    result = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(arguments.result_bundle),
                    ]))
                    assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (len(tests), 0, 0)
                    with relay.lock:
                        events = relay.receipt["events"]
                        started = [event for event in events if event["event"] == "start"]
                        negotiated = [event for event in events if event["event"] == "negotiate"]
                        assert all(event["method"] == "Transcode" for event in started)
                        audio_routes = relay.receipt["audioRoutes"]
                        if iphone_details and status is None:
                            assert [event["requestedAudioIndex"] for event in negotiated] == [None, stock["audio"], stock["audio"]]
                            assert audio_routes[0]["audio"] in (None, str(stock["defaultAudio"])), audio_routes
                            expected_audio = [audio_routes[0]["audio"], str(stock["audio"]), str(stock["audio"])]
                        else:
                            assert all(event["requestedAudioIndex"] == stock["audio"] for event in negotiated)
                            expected_audio = [str(stock["audio"])] * len(started)
                        assert audio_routes == [
                            {"source": stock["source"], "audio": audio, "session": event["session"]}
                            for audio, event in zip(expected_audio, started)
                        ], audio_routes
                        if iphone:
                            encoded = [{"session": route["session"], "index": route["subtitle"]}
                                       for route in relay.receipt["captionRoutes"] if (route["method"] or "").lower() == "encode"]
                            burn = started[0 if iphone_details else 1] if status == 404 and not arguments.refuse_startup_release else None
                            assert encoded == ([{"session": burn["session"], "index": str(stock["bitmap"])}]
                                               if burn else []), relay.receipt["captionRoutes"]
                finally:
                    relay.shutdown()
                    thread.join()
                    print(json.dumps(relay.receipt, sort_keys=True), flush=True)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
