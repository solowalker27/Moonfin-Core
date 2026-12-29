#!/usr/bin/env python3
"""Verify chapter-first Previous/Next with authorized stock Jellyfin Episodes."""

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
BROWSE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
DVR = BROWSE["DVR"]
SERIES = "Signal Steps"
LIBRARY = "Episode Steps Television"
TV_SEED = "MoonfinNativeTVTests/LiveTVChannelPickerTests/testSeedAppleTVJellyfinLibraryCardPlaybackViewer"
TV_TEST = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockAppleTVJellyfinEpisodeTransportStepsChaptersAndExactQueue"
IPHONE_TEST = "MoonfinNativeUITests/PlaybackInformationUITests/testStockIPhoneJellyfinEpisodeTransportStepsChaptersAndExactQueue"
VIEWER = "episode-steps-viewer"
TICKS = 10_000_000
EPISODES = (
    ("Relay One", "mkv", "mpeg4", ("0 4 0", "14 19 0"), (0, 20), 76),
    ("Relay Two", "mp4", "libx264", ("0 1 0",), (), 90),
)


def write_media(root):
    series = root / "media" / SERIES
    season = series / "Season 01"
    (season / "edl").mkdir(parents=True)
    (series / "tvshow.nfo").write_text(f"<tvshow><title>{SERIES}</title><year>2025</year></tvshow>\n")
    chapter_input = root / "chapters.txt"
    chapter_input.write_text(
        ";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=20000\ntitle=Opening Signal\n"
        "[CHAPTER]\nTIMEBASE=1/1000\nSTART=20000\nEND=76000\ntitle=Closing Signal\n"
    )
    for number, (title, container, codec, edits, chapters, duration) in enumerate(EPISODES, 1):
        stem = season / f"{SERIES} S01E{number:02}"
        chapter_arguments = ["-f", "ffmetadata", "-i", str(chapter_input)] if chapters else []
        subprocess.run([
            "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
            f"testsrc2=duration={duration}:size=320x180:rate=24", "-f", "lavfi", "-i",
            f"sine=frequency={440 * number}:sample_rate=48000:duration={duration}",
            *chapter_arguments, "-map", "0:v:0", "-map", "1:a:0", "-map_chapters", "2" if chapters else "-1",
            "-vf", f"hue=h={number * 50}", "-c:v", codec, "-g", "24", "-pix_fmt", "yuv420p", "-c:a", "aac",
            *(["-preset", "ultrafast", "-movflags", "+faststart"] if container == "mp4" else []),
            str(stem.with_suffix("." + container)),
        ], check=True)
        stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{title}</title><season>1</season><episode>{number}</episode>"
            f"<aired>2025-01-{number:02}</aired></episodedetails>\n")
        (season / "edl" / f"{stem.name}.edl").write_text("\n".join(edits) + "\n")


def prepare(address):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    assert version.startswith("12.4."), version
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    assert not login["User"]["Policy"]["IsAdministrator"]
    owner = login["User"]["Id"]
    viewer.authorization += f', Token="{login["AccessToken"]}"'
    admin.add_library(LIBRARY, "tvshows", "/media")
    admin.request("/Library/Refresh", "POST")
    for _ in range(45):
        indexed = viewer.request(f"/Users/{owner}/Items?Recursive=true&IncludeItemTypes=Episode&Fields=MediaSources")
        episodes = {item["IndexNumber"]: item for item in indexed["Items"] if item.get("SeriesName") == SERIES}
        if set(episodes) == {1, 2} and all(item.get("MediaSources") for item in episodes.values()):
            break
        sleep(1)
    else:
        raise RuntimeError("Jellyfin did not index the exact two intended Episodes.")
    records = []
    for number, (title, container, codec, edits, chapters, duration) in enumerate(EPISODES, 1):
        item = episodes[number]["Id"]
        detail = viewer.request(f"/Users/{owner}/Items/{item}?Fields=Chapters,MediaSources")
        source, = detail["MediaSources"]
        assert detail["Id"] == item == source["Id"] and detail["Type"] == "Episode" and detail["Name"] == title
        assert source["Container"] == container, source["Container"]
        video, = [row for row in source["MediaStreams"] if row.get("Type") == "Video"]
        assert video["Codec"] == ("h264" if codec == "libx264" else codec)
        expected_chapters = [seconds * TICKS for seconds in chapters]
        assert [row["StartPositionTicks"] for row in (detail.get("Chapters") or [])] == expected_chapters
        exact = viewer.request(f"/Plugins/Edl/ByItem/{item}?" + urlencode({"mediaSourceId": source["Id"]}))
        assert exact.decode().splitlines() == list(edits)
        records.append({"item": item, "source": source["Id"], "title": title, "chapters": expected_chapters,
                        "opening": int(edits[0].split()[1]) * TICKS, "duration": duration * TICKS})
    series, = {episode["SeriesId"] for episode in episodes.values()}
    library, = [entry["Id"] for entry in viewer.request(f"/Users/{owner}/Views")["Items"] if entry["Name"] == LIBRARY]
    seasons = viewer.request(f"/Shows/{series}/Seasons?UserId={owner}")["Items"]
    season, = [entry["Id"] for entry in seasons if entry.get("IndexNumber") == 1]
    return {"viewer": owner, "library": library, "series": series, "season": season, "title": SERIES,
            "version": version, "episodes": records}, password


class EpisodeStepRelay(BROWSE["TVLibraryCardPlaybackRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def authenticated(self, query):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return (token[1] if token else query.get("api_key")) in self.server.tokens

    def exchange(self):
        if self.path == "/fixture/release-encoder":
            if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            self.server.encoder_released.set()
            with self.server.lock:
                return self.reply(200, json.dumps(self.server.receipt).encode())
        return super().exchange()

    do_GET = exchange
    do_POST = exchange
    do_DELETE = exchange
    do_HEAD = exchange

    def request_rejection(self, path, query, body):
        if not self.authenticated(query):
            return None
        server = self.server
        first = server.stock["episodes"][0]
        with server.lock:
            original = next((row for row in server.receipt["transport"]
                             if row["event"] == "start" and row["item"] == first["item"]), None)
        if not original:
            return None
        if self.command == "POST" and path == "/Sessions/Playing/Stopped":
            stop = json.loads(body)
            if (stop["PlaySessionId"], stop["ItemId"], stop["MediaSourceId"]) != (
                    original["session"], first["item"], first["source"]):
                return None
            with server.lock:
                server.attempts += 1
                attempt = server.attempts
                if attempt == 2:
                    server.receipt["transport"].append(dict(original, event="stopPending", status=0,
                                                            position=stop["PositionTicks"], paused=stop["IsPaused"]))
            if attempt == 1 or (attempt == 2 and not server.released.wait(timeout=24)):
                self.observe_response(path, query, body, 409)
                return 409
        if (self.command == "DELETE" and path == "/Videos/ActiveEncodings"
                and query.get("playsessionid") == original["session"]):
            with server.lock:
                server.receipt["transport"].append(dict(original, event="encoderPending", status=0))
            if not server.encoder_released.wait(timeout=24):
                self.observe_response(path, query, body, 409)
                return 409
        return None

    def observe_response(self, path, query, body, status):
        server = self.server
        if self.command == "GET" and (match := re.fullmatch(r"/Plugins/Edl/ByItem/([^/]+)", path)):
            entry = dict(event="edl", item=match[1], source=query.get("mediasourceid"))
        elif self.command == "DELETE" and path == "/Videos/ActiveEncodings":
            session = query.get("playsessionid")
            with server.lock:
                start = next((row for row in server.receipt["transport"]
                              if row["event"] == "start" and row["session"] == session), {})
            entry = dict(event="encoderRelease", item=start.get("item", ""), source=start.get("source"), session=session)
        else:
            return super().observe_response(path, query, body, status)
        with server.lock:
            server.receipt["transport"].append(dict(entry, authorized=self.authenticated(query), status=status))


def run_test(args, address, stock, password):
    with ThreadingHTTPServer(("127.0.0.1", 0), EpisodeStepRelay) as relay:
        relay.upstream, relay.viewer_id, relay.stock = urlsplit(address), stock["viewer"], stock
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens, relay.lock, relay.released, relay.encoder_released = set(), Lock(), Event(), Event()
        relay.attempts, relay.receipt = 0, {"transport": [], "stock": stock}
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        environment = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": f"http://127.0.0.1:{relay.server_port}",
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": VIEWER,
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED": stock["library"],
            "TEST_RUNNER_" + ("MOONFIN_TV_EPISODE_STEPS" if args.apple_tv else "MOONFIN_EPISODE_STEPS"): json.dumps(stock),
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_KEY": relay.fixture_key,
        })
        scheme = "MoonfinNativeTV" if args.apple_tv else "MoonfinNative"
        selectors = [TV_SEED, TV_TEST] if args.apple_tv else [IPHONE_TEST]
        try:
            subprocess.run(["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                            "-scheme", scheme, "-destination", f"id={args.device}",
                            "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-",
                            "COMPILER_INDEX_STORE_ENABLE=NO", "-derivedDataPath", str(args.derived_data),
                            "-resultBundlePath", str(args.result_bundle),
                            *("-only-testing:" + selector for selector in selectors)], env=environment, check=True)
            result = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle),
            ]))
            assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (len(selectors), 0, 0)
        finally:
            relay.released.set()
            relay.encoder_released.set()
            relay.shutdown()
            thread.join()
            args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", nargs="?")
    parser.add_argument("--apple-tv", action="store_true")
    parser.add_argument("--plugin-build", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    parser.add_argument("--receipt", type=Path)
    args = parser.parse_args()
    if args.device and (not args.derived_data or not args.result_bundle or args.result_bundle.exists()
                        or not args.receipt or args.receipt.exists()):
        parser.error("The simulator requires DerivedData and fresh result and receipt paths.")
    with TemporaryDirectory(prefix="moonfin-stock-iphone-episode-steps-") as temporary:
        root = Path(temporary)
        write_media(root)
        (root / "cache").mkdir()
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        container = subprocess.check_output([
            "docker", "run", "--rm", "--detach", "--pull=never", "--publish", "127.0.0.1::8096",
            *(argument for directory in ("media", "cache", "config") for argument in
              ("--mount", f"type=bind,source={root / directory},target=/{directory}")),
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"],
                                                           text=True).strip()
            stock, password = prepare(address)
            print(json.dumps({key: stock[key] for key in ("series", "version", "episodes")}, sort_keys=True), flush=True)
            if args.device:
                run_test(args, address, stock, password)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
