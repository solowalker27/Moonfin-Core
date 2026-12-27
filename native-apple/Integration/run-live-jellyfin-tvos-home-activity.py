#!/usr/bin/env python3
"""Verify native Apple TV Home episode actions with stock Jellyfin and an exact EDL source."""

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
from threading import Lock, Thread
import time
from urllib.parse import urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
SCRIPTS = NATIVE / "Integration"
DVR = runpy.run_path(str(SCRIPTS / "run-live-jellyfin-dvr.py"))
LIBRARY = runpy.run_path(str(SCRIPTS / "run-live-jellyfin-library-browse-search.py"))
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinHomeActivityViewer"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinHomeActivityUsesTheExactEpisodeAndSourceClock"
USERNAME = "home-activity-viewer"
SERIES = "Home Activity Series"
SYNOPSIS = "Exact selected Home Activity episode synopsis."
BOOKMARK = 240_000_000


def make_media(root, cut_length, *, selected_title="Selected Lantern", synopsis=SYNOPSIS):
    clip = root / "episode.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
        "testsrc2=duration=96:size=320x180:rate=24", "-f", "lavfi", "-i",
        "anullsrc=channel_layout=stereo:sample_rate=48000", "-shortest", "-c:v",
        "libx264", "-preset", "ultrafast", "-g", "24", "-pix_fmt", "yuv420p", "-c:a", "aac",
        "-movflags", "+faststart", str(clip),
    ], check=True)
    series = root / "media" / f"{SERIES} (2025)"
    season = series / "Season 01"
    season.mkdir(parents=True)
    (series / "tvshow.nfo").write_text(f"<tvshow><title>{SERIES}</title><year>2025</year></tvshow>\n")
    for number, title in enumerate(("Previous Lantern", selected_title, "Next Lantern"), 1):
        stem = season / f"{SERIES} S01E{number:02d}"
        os.link(clip, stem.with_suffix(".mp4"))
        plot = "" if number != 2 else f"<plot>{synopsis}</plot>"
        stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{title}</title><season>1</season><episode>{number}</episode>"
            f"<aired>2025-01-0{number}</aired>{plot}</episodedetails>\n"
        )
    sidecar = season / "edl"
    sidecar.mkdir()
    (sidecar / f"{SERIES} S01E02.edl").write_text(f"0 {cut_length} 0\n")


def prepare(address, scenario, cut_length, *, username=USERNAME, server_name=None, synopsis=SYNOPSIS,
            bookmark_ticks=BOOKMARK):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    if not version.startswith("12.4"):
        raise RuntimeError(f"Expected stock Jellyfin 12.4, got {version}.")
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": username, "Password": password})
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": username, "Pw": password})
    if login["User"]["Policy"]["IsAdministrator"]:
        raise RuntimeError("The fixture app must use an ordinary viewer.")
    viewer_id = login["User"]["Id"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    config = admin.request("/System/Configuration")
    config["MinResumeDurationSeconds"] = 0
    if server_name:
        config["ServerName"] = server_name
    admin.request("/System/Configuration", "POST", config)
    if server_name and viewer.request("/System/Info/Public")["ServerName"] != server_name:
        raise RuntimeError("The fixture server did not adopt its exact authored display name.")
    admin.add_library("Home Activity Television", "tvshows", "/media")
    admin.request("/Library/Refresh", "POST")
    for _ in range(45):
        indexed = viewer.request(
            f"/Users/{viewer_id}/Items?Recursive=true&IncludeItemTypes=Episode&Fields=MediaSources,Overview"
        )["Items"]
        episodes = {episode["IndexNumber"]: episode for episode in indexed
                    if episode.get("SeriesName") == SERIES and episode.get("ParentIndexNumber") == 1}
        if set(episodes) == {1, 2, 3} and episodes[2].get("Overview") == synopsis and episodes[2].get("MediaSources"):
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the exact titled episodes, synopsis and media sources.")

    item = episodes[2]["Id"]
    source, = episodes[2]["MediaSources"]
    export = viewer.request(f"/Plugins/Edl/ByItem/{item}?" + urlencode({"mediaSourceId": source["Id"]}))
    if export.decode().splitlines() != [f"0 {cut_length} 0"]:
        raise RuntimeError("The ordinary viewer did not receive the exact stock episode EDL.")
    viewer.request("/UserPlayedItems/" + episodes[1]["Id"], "POST")
    next_up = scenario == "next-up"
    user_data = f"/UserItems/{item}/UserData"
    if not next_up:
        viewer.request(user_data, "POST", {"PlaybackPositionTicks": bookmark_ticks})
        path = "/UserItems/Resume?MediaTypes=Video"
    else:
        path = f"/Shows/NextUp?UserId={viewer_id}&EnableResumable=false"
    bookmark = 0 if next_up else bookmark_ticks
    if viewer.request(user_data)["PlaybackPositionTicks"] != bookmark:
        raise RuntimeError("The fixture's exact ordinary viewer bookmark was not retained.")
    if [entry["Id"] for entry in viewer.request(path)["Items"]] != [item]:
        raise RuntimeError("The ordinary viewer's Jellyfin Home shelf did not contain the exact episode.")
    episode = {"id": item, "source": source["Id"], "title": episodes[2]["Name"], "synopsis": synopsis,
               "action": "Play" if next_up else "Resume",
               "startTicks": cut_length * 10_000_000 if next_up else bookmark_ticks}
    return {"version": version, "viewer": viewer_id, "episode": episode, "edlCutSeconds": cut_length,
            "bookmarkedTicks": bookmark, "case": scenario}, password


class ActivityRelay(LIBRARY["TVLibraryCardPlaybackRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if self.command != "GET":
            return
        if match := re.fullmatch(r"/Plugins/Edl/ByItem/([^/]+)", path):
            event, source = "edl", query.get("mediasourceid")
        elif match := re.fullmatch(r"/(?:Users/[^/]+/)?Items/([^/]+)", path):
            event, source = "details", None
        else:
            return
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            self.server.receipt[event].append(dict(
                event=event, item=match[1], source=source, status=status,
                authorized=bool(token and token[1] in self.server.tokens),
            ))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated Apple TV simulator ID.")
    parser.add_argument("--case", choices=("resume", "next-up", "play-on-select"), required=True)
    parser.add_argument("--plugin-build", type=Path, required=True, help="Compiled compatible Jellyfin EDL plugin directory.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-stock-tv-home-activity-") as temporary:
        root = Path(temporary)
        for name in ("media", "config", "cache"):
            (root / name).mkdir()
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        cut_seconds = 9 if args.case == "next-up" else 7
        make_media(root, cut_seconds)
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-tv-home-activity",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            upstream = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = prepare(upstream, args.case, cut_seconds)
            with ThreadingHTTPServer(("127.0.0.1", 0), ActivityRelay) as relay:
                relay.upstream = urlsplit(upstream)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = stock["viewer"]
                relay.tokens = set()
                relay.lock = Lock()
                relay.receipt = {"transport": [], "edl": [], "details": []}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                environment = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_TV_HOME_ACTIVITY_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_TV_HOME_ACTIVITY_USERNAME": USERNAME,
                    "TEST_RUNNER_MOONFIN_TV_HOME_ACTIVITY_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_TV_HOME_ACTIVITY_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_HOME_ACTIVITY_CASE": args.case,
                    "TEST_RUNNER_MOONFIN_TV_HOME_ACTIVITY_VIEWER": stock["viewer"],
                    "TEST_RUNNER_MOONFIN_TV_HOME_ACTIVITY_EPISODE": json.dumps(stock["episode"]),
                })
                try:
                    status = subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                        "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath",
                        str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                        "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", "-only-testing:" + HOST,
                        "-only-testing:" + UI,
                    ], env=environment).returncode
                    if status == 0:
                        summary = json.loads(subprocess.check_output([
                            "xcrun", "xcresulttool", "get", "test-results", "summary",
                            "--path", str(args.result_bundle.resolve()),
                        ]))
                        assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
                finally:
                    with relay.lock:
                        args.receipt.write_text(json.dumps({"stock": stock, **relay.receipt}, indent=2) + "\n")
                    relay.shutdown()
                    thread.join()
        finally:
            subprocess.check_output(["docker", "stop", container])
    return status


if __name__ == "__main__":
    raise SystemExit(main())
