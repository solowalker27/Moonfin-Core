#!/usr/bin/env python3
"""Verify Apple TV Intro markers with the stock Jellyfin Chapter Segments and EDL providers."""

import argparse
from contextlib import contextmanager
from hashlib import sha256
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
from runpy import run_path
import secrets
import shutil
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
import time
from urllib.parse import urlencode, urlsplit
from zipfile import ZipFile


SCRIPTS = Path(__file__).resolve().parent
CINEMA = run_path(SCRIPTS / "run-live-jellyfin-tvos-cinema.py")
JELLYFIN = CINEMA["JELLYFIN"]
RUN = CINEMA["RUN"]
AUTHENTICATE = CINEMA["authenticate"]
IMAGE = CINEMA["IMAGE"]
CHAPTER_SHA256 = "b8dc37e2f3522495e5a41d1d04d21506840f06d659ffe1189532d70e4aae5337"
SERIES = "Anchor House"
TITLE = "Morning Watch"
EDL = "0 6 0\n"
INTRO_START = 40_000_000
INTRO_END = 360_000_000


def media(folder):
    show = folder / "shows" / SERIES
    season = show / "Season 01"
    (season / "edl").mkdir(parents=True)
    stem = season / f"{SERIES} S01E01"
    (show / "tvshow.nfo").write_text(f"<tvshow><title>{SERIES}</title><year>2026</year></tvshow>\n")
    stem.with_suffix(".nfo").write_text(
        f"<episodedetails><title>{TITLE}</title><season>1</season><episode>1</episode></episodedetails>\n")
    (season / "edl" / f"{stem.name}.edl").write_text(EDL)
    chapters = folder / "chapters.txt"
    chapters.write_text(""";FFMETADATA1
[CHAPTER]
TIMEBASE=1/1000
START=0
END=4000
title=Cold Open
[CHAPTER]
TIMEBASE=1/1000
START=4000
END=36000
title=Intro
[CHAPTER]
TIMEBASE=1/1000
START=36000
END=65000
title=Main Episode
""")
    RUN("ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi",
        "-i", "testsrc2=size=320x180:rate=24:duration=65", "-f", "lavfi", "-i", "sine=frequency=477:duration=65",
        "-f", "ffmetadata", "-i", str(chapters), "-map_chapters", "2", "-c:v", "libx264", "-preset", "ultrafast",
        "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart", str(stem.with_suffix(".mp4")))
    chapters.unlink()


def prepare(address):
    bootstrap = JELLYFIN(address)
    for _ in range(40):
        try:
            bootstrap.request("/Startup/Configuration")
            break
        except (OSError, RuntimeError):
            time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not start.")
    admin_password = secrets.token_urlsafe(24)
    bootstrap.request("/Startup/Configuration", "POST", {
        "UICulture": "en-US", "MetadataCountryCode": "US", "PreferredMetadataLanguage": "en",
    })
    bootstrap.request("/Startup/FirstUser")
    bootstrap.request("/Startup/User", "POST", {"Name": "intro-admin", "Password": admin_password})
    bootstrap.request("/Startup/RemoteAccess", "POST", {"EnableRemoteAccess": True, "EnableAutomaticPortMapping": False})
    bootstrap.request("/Startup/Complete", "POST")
    admin, _ = AUTHENTICATE(address, "intro-admin", admin_password)
    version = admin.request("/System/Info")["Version"]
    if not version.startswith("12.4"):
        raise RuntimeError(f"Expected stock Jellyfin 12.4, got {version}.")
    admin.add_library("Intro Shows", "tvshows", "/media/shows")
    admin.request("/Library/Refresh", "POST")
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": "viewer", "Password": password})
    viewer, viewer_id = AUTHENTICATE(address, "viewer", password)
    if viewer.request("/Users/Me")["Policy"]["IsAdministrator"]:
        raise RuntimeError("Expected an ordinary stock viewer.")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Episode", "SearchTerm": TITLE, "Fields": "MediaSources,Chapters"})
    for _ in range(45):
        episodes = viewer.request(f"/Users/{viewer_id}/Items?{query}")["Items"]
        if len(episodes) == 1 and episodes[0].get("Chapters"):
            episode = episodes[0]
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the exact episode and authored chapters.")
    episode_id = episode["Id"]
    source = episode["MediaSources"][0]["Id"]
    actual_edl = viewer.request(f"/Plugins/Edl/ByItem/{episode_id}?" + urlencode({"mediaSourceId": source}))
    if actual_edl.decode().splitlines() != EDL.splitlines():
        raise RuntimeError("The real EDL plugin did not publish the opening cut on the exact episode.")
    task = next((entry for entry in admin.request("/ScheduledTasks") if entry["Name"] == "Media Segment Scan"), None)
    if not task:
        raise RuntimeError("Stock Jellyfin did not expose its Media Segment Scan task.")
    admin.request(f"/ScheduledTasks/Running/{task['Id']}", "POST")
    for _ in range(45):
        segments = viewer.request(f"/MediaSegments/{episode_id}")["Items"]
        intro = next((segment for segment in segments if segment["Type"] == "Intro"), None)
        if intro:
            break
        time.sleep(1)
    else:
        raise RuntimeError(f"The official Chapter Segments Provider did not publish Intro. Chapters: {episode['Chapters']}")
    if (intro["StartTicks"], intro["EndTicks"]) != (INTRO_START, INTRO_END):
        raise RuntimeError("The official provider did not preserve the Intro chapter's original range.")
    return {
        "version": version, "series": episode["SeriesId"], "season": episode["SeasonId"], "episode": episode_id,
        "source": source, "introStart": INTRO_START, "introEnd": INTRO_END, "edlStart": 60_000_000,
        "preroll": None,
    }, password


class IntroRelay(CINEMA["Relay"]):
    def dispatch(self):
        route = urlsplit(self.path).path
        if self.command == "GET" and route == "/fixture/intro-episode":
            return self.status(200, json.dumps(self.server.stock).encode())
        if self.command == "GET" and route == "/fixture/intro-transport":
            with self.server.lock:
                return self.status(200, json.dumps(self.server.receipt).encode())
        return super().dispatch()

    def event(self, original, details):
        route = original.path.strip("/").split("/")
        if self.command == "GET" and route[:1] == ["MediaSegments"] and len(route) == 2:
            return {"kind": "segments", "item": route[-1], "source": ""}
        return super().event(original, details)


@contextmanager
def server(options):
    if sha256(options.chapter_segments.read_bytes()).hexdigest() != CHAPTER_SHA256:
        raise RuntimeError("Use the official ABI 12 Chapter Segments Provider 5.0.0.0 archive.")
    with TemporaryDirectory(prefix="moonfin-stock-intro-") as temporary:
        root = Path(temporary)
        config, cache, library = (root / name for name in ("config", "cache", "media"))
        for folder in (config, cache, library):
            folder.mkdir()
        edl_dir, chapters_dir = (config / "plugins" / name for name in ("edl", "chapter-segments"))
        edl_dir.mkdir(parents=True)
        chapters_dir.mkdir()
        shutil.copyfile(options.edl_plugin, edl_dir / "Jellyfin.Plugin.Edl.dll")
        with ZipFile(options.chapter_segments) as archive:
            for name in ("Jellyfin.Plugin.ChapterSegments.dll", "meta.json"):
                (chapters_dir / name).write_bytes(archive.read(name))
        media(library)
        container = RUN("docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
                        "--label", "org.moonfin.fixture=stock-tvos-intro",
                        "--mount", f"type=bind,source={config},target=/config",
                        "--mount", f"type=bind,source={cache},target=/cache",
                        "--mount", f"type=bind,source={library},target=/media,readonly", IMAGE, capture=True).strip()
        try:
            stock_port = int(RUN("docker", "port", container, "8096/tcp", capture=True).strip().rsplit(":", 1)[-1])
            stock, password = prepare(f"http://127.0.0.1:{stock_port}")
            with ThreadingHTTPServer(("127.0.0.1", 0), IntroRelay) as relay:
                relay.stock_port = stock_port
                relay.stock = stock
                relay.lock = Lock()
                relay.release_stop = Event()
                relay.receipt = {"intros": [], "transport": []}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                try:
                    yield relay, password
                finally:
                    relay.shutdown()
                    thread.join()
        finally:
            RUN("docker", "stop", container, capture=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--edl-plugin", type=Path, required=True)
    parser.add_argument("--chapter-segments", type=Path, required=True)
    parser.add_argument("--simulator")
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    parser.add_argument("--case", choices=("activate", "cancel"), default="activate")
    parser.add_argument("--receipt", type=Path, required=True)
    options = parser.parse_args()
    if options.simulator and (options.result_bundle is None or options.derived_data is None):
        parser.error("--simulator requires --result-bundle and --derived-data")
    test = {
        "activate": "testStockJellyfinIntroSelectSeeksToItsOriginalEndOnAppleTV",
        "cancel": "testStockJellyfinIntroBackHidesTheExactOfferWithoutSeekingOnAppleTV",
    }[options.case]
    with server(options) as (relay, password):
        print(json.dumps(relay.stock), flush=True)
        result = 0
        if options.simulator:
            env = {
                **os.environ,
                "TEST_RUNNER_MOONFIN_TV_INTRO_SEED": "1",
                "TEST_RUNNER_MOONFIN_TV_INTRO_URL": f"http://127.0.0.1:{relay.server_port}",
                "TEST_RUNNER_MOONFIN_TV_INTRO_PASSWORD": password,
            }
            result = subprocess.run([
                "xcodebuild", "test", "-project", str(SCRIPTS.parent / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV", "-destination", f"platform=tvOS Simulator,id={options.simulator}",
                "-derivedDataPath", str(options.derived_data), "-resultBundlePath", str(options.result_bundle),
                "-parallel-testing-enabled", "NO", "-jobs", "3",
                "-only-testing:MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVStockJellyfinIntroViewer",
                "-only-testing:MoonfinNativeTVUITests/PlaybackEpisodeBrowserUITests/" + test,
            ], env=env).returncode
        options.receipt.write_text(json.dumps({"stock": relay.stock, **relay.receipt}, indent=2) + "\n")
        return result


if __name__ == "__main__":
    raise SystemExit(main())
