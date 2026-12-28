#!/usr/bin/env python3
"""Verify iPhone Still Watching against ordinary stock Jellyfin episodes."""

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
TEST = "MoonfinNativeUITests/StillWatchingPromptUITests/testStockJellyfinHeldSecondStopGatesStillWatching"
SERIES = "Still Watching Signals"
VIEWER = "still-watching-viewer"
EPISODES = (("Opening Signal", 4, 16), ("Weather Signal", 6, 18), ("Last Signal", 9, 60))


def make_media(root):
    show = root / "media" / f"{SERIES} (2025)"
    season = show / "Season 01"
    (season / "edl").mkdir(parents=True)
    (show / "tvshow.nfo").write_text(f"<tvshow><title>{SERIES}</title><year>2025</year></tvshow>\n")
    for number, (title, cut, duration) in enumerate(EPISODES, 1):
        stem = season / f"{SERIES} S01E{number:02}"
        subprocess.run([
            "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
            f"testsrc2=duration={duration}:size=320x180:rate=24", "-f", "lavfi", "-i",
            "anullsrc=channel_layout=stereo:sample_rate=48000", "-shortest", "-c:v", "libx264", "-preset", "ultrafast",
            "-vf", f"hue=h={number * 50}", "-g", "24", "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart",
            str(stem.with_suffix(".mp4")),
        ], check=True)
        stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{title}</title><season>1</season><episode>{number}</episode>"
            f"<aired>2025-01-{number:02}</aired></episodedetails>\n")
        (season / "edl" / f"{stem.name}.edl").write_text(f"0 {cut} 0\n")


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
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    viewer_id = login["User"]["Id"]
    admin.add_library("Still Watching Television", "tvshows", "/media")
    admin.request("/Library/Refresh", "POST")
    for _ in range(45):
        indexed = viewer.request(f"/Users/{viewer_id}/Items?Recursive=true&IncludeItemTypes=Episode&Fields=MediaSources")["Items"]
        episodes = {entry["IndexNumber"]: entry for entry in indexed
                    if entry.get("SeriesName") == SERIES and entry.get("IndexNumber") in {1, 2, 3}}
        if set(episodes) == {1, 2, 3} and all(episode.get("MediaSources") for episode in episodes.values()):
            break
        sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index all three episodes for the ordinary viewer.")
    sources = []
    for number, (title, cut, duration) in enumerate(EPISODES, 1):
        episode = episodes[number]
        source, = episode["MediaSources"]
        assert episode["Name"] == title and episode["ParentIndexNumber"] == 1 and source["Container"] == "mp4"
        assert any(stream["Type"] == "Video" and stream["Codec"] == "h264" for stream in source["MediaStreams"])
        edl = viewer.request(f"/Plugins/Edl/ByItem/{episode['Id']}?" + urlencode({"mediaSourceId": source["Id"]}))
        assert edl.decode().splitlines() == [f"0 {cut} 0"]
        sources.append(dict(item=episode["Id"], source=source["Id"], title=title, cut=cut * 10_000_000,
                            duration=duration * 10_000_000))
    series, = {episode["SeriesId"] for episode in episodes.values()}
    return dict(version=version, viewer=viewer_id, series=series, title=SERIES, episodes=sources), password


class StillWatchingRelay(BROWSE["TVLibraryCardPlaybackRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def request_rejection(self, path, query, body):
        if self.command != "POST" or path != "/Sessions/Playing/Stopped" or not body:
            return None
        server = self.server
        payload = json.loads(body)
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        if not token or token[1] not in server.tokens:
            return None
        second = server.stock["episodes"][1]
        with server.lock:
            start = next((event for event in server.receipt["transport"]
                          if event["event"] == "start" and event["item"] == second["item"] and event["authorized"]), None)
            if (server.intercepted or not start or payload.get("ItemId") != second["item"]
                    or payload.get("MediaSourceId") != second["source"] or payload.get("PlaySessionId") != start["session"]):
                return None
            server.intercepted = True
            server.receipt["transport"].append(dict(start, event="stopPending", status=0,
                                                    position=payload["PositionTicks"], paused=payload["IsPaused"]))
        if server.released.wait(timeout=22) and server.mode != "refused":
            return None
        self.observe_response(path, query, body, 409)
        return 409

    def observe_response(self, path, query, body, status):
        if self.command == "GET" and (match := re.fullmatch(r"/Plugins/Edl/ByItem/([^/]+)", path)):
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            with self.server.lock:
                self.server.receipt["transport"].append(dict(event="edl", item=match[1], source=query.get("mediasourceid"),
                                                              status=status, authorized=bool(token and token[1] in self.server.tokens)))
        else:
            super().observe_response(path, query, body, status)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="The exact dedicated iPhone simulator identifier.")
    parser.add_argument("--case", choices=("continue", "timed", "stop", "back", "off", "refused"), required=True)
    parser.add_argument("--plugin-build", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    build = parser.add_mutually_exclusive_group(required=True)
    build.add_argument("--derived-data", type=Path)
    build.add_argument("--xctestrun", type=Path)
    args = parser.parse_args()
    if not (args.plugin_build / "Jellyfin.Plugin.Edl.dll").is_file() or args.result_bundle.exists() or args.receipt.exists():
        parser.error("Provide a verified EDL build and new result and receipt paths.")

    with TemporaryDirectory(prefix="moonfin-stock-iphone-still-watching-") as temporary:
        root = Path(temporary)
        make_media(root)
        (root / "cache").mkdir()
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-iphone-still-watching",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = prepare(address)
            with ThreadingHTTPServer(("127.0.0.1", 0), StillWatchingRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.viewer_id = stock["viewer"]
                relay.stock = stock
                relay.mode = args.case
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.tokens = set()
                relay.lock = Lock()
                relay.released = Event()
                relay.intercepted = False
                relay.receipt = {"transport": [], "stock": stock}
                thread = Thread(target=relay.serve_forever)
                thread.start()
                environment = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_STILL_WATCHING_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_STILL_WATCHING_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_STILL_WATCHING_CASE": args.case,
                    "TEST_RUNNER_MOONFIN_STILL_WATCHING_USER": VIEWER,
                    "TEST_RUNNER_MOONFIN_STILL_WATCHING_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_STILL_WATCHING_STOCK": json.dumps(stock),
                })
                print(f"Verified stock Jellyfin {stock['version']} and three authorized MP4/H.264 episodes with exact EDL.", flush=True)
                if args.xctestrun:
                    command = ["xcodebuild", "test-without-building", "-xctestrun", str(args.xctestrun.resolve())]
                else:
                    command = ["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNative",
                               "-derivedDataPath", str(args.derived_data.resolve()), "-jobs", "3",
                               "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO"]
                try:
                    subprocess.run(command + ["-destination", f"id={args.device}", "-parallel-testing-enabled", "NO",
                                              "-only-testing:" + TEST, "-resultBundlePath", str(args.result_bundle.resolve())],
                                   env=environment, check=True)
                    result = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
                    ]))
                    assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (1, 0, 0)
                finally:
                    relay.released.set()
                    relay.shutdown()
                    thread.join()
                    with relay.lock:
                        args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
