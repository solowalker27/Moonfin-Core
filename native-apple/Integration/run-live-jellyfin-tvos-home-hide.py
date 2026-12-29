#!/usr/bin/env python3
"""Verify the exact Jellyfin bookmark reset for Apple TV Home Hide from Continue Watching."""

import argparse
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock, Thread
import time
from urllib.parse import urlsplit


NATIVE = Path(__file__).resolve().parents[1]
ACTIVITY = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-home-activity.py"))
DVR = ACTIVITY["DVR"]
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinHomeHideViewer"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinHomeHideResetsOnlyTheSelectedEpisode"
VIEWER = "Home Hide Viewer"
TITLES = {
    "target": "Hide Target Episode",
    "sibling": "Same Series Sibling",
    "survivor": "Surviving Episode",
    "fresh": "Fresh Episode",
    "prior": "Previously Watched Episode",
}
BOOKMARKS = {"target": 240_000_000, "sibling": 410_000_000, "survivor": 320_000_000}


def make_media(root):
    clip = root / "episode.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
        "testsrc2=duration=96:size=320x180:rate=24", "-f", "lavfi", "-i",
        "anullsrc=channel_layout=stereo:sample_rate=48000", "-shortest", "-threads", "2", "-c:v",
        "libx264", "-preset", "ultrafast", "-g", "24", "-pix_fmt", "yuv420p", "-c:a", "aac",
        "-movflags", "+faststart", str(clip),
    ], check=True)
    for series, keys in (("Hide Series", ("target", "sibling")),
                         ("Survivor Series", ("survivor",)),
                         ("Fresh Series", ("prior", "fresh"))):
        folder = root / "media" / f"{series} (2025)"
        season = folder / "Season 01"
        season.mkdir(parents=True)
        (folder / "tvshow.nfo").write_text(f"<tvshow><title>{series}</title><year>2025</year></tvshow>\n")
        for number, key in enumerate(keys, 1):
            stem = season / f"{series} S01E{number:02d}"
            os.link(clip, stem.with_suffix(".mp4"))
            stem.with_suffix(".nfo").write_text(
                f"<episodedetails><title>{TITLES[key]}</title><season>1</season><episode>{number}</episode>"
                f"<aired>2025-01-0{number}</aired><plot>{TITLES[key]} stock synopsis.</plot></episodedetails>\n"
            )


def ordinary_viewer(admin, address, name):
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": name, "Password": password})
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
    if login["User"]["Policy"]["IsAdministrator"]:
        raise RuntimeError("The stock fixture requires an ordinary playback viewer.")
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    return viewer, login["User"]["Id"], password


def user_data(viewer, item):
    data = viewer.request(f"/UserItems/{item['id']}/UserData")
    return {"position": data["PlaybackPositionTicks"], "played": data["Played"]}


def set_bookmark(viewer, item, ticks, age):
    date = (datetime.now(timezone.utc) - timedelta(minutes=age)).isoformat()
    viewer.request(f"/UserItems/{item['id']}/UserData", "POST",
                   {"PlaybackPositionTicks": ticks, "LastPlayedDate": date})
    assert user_data(viewer, item) == {"position": ticks, "played": False}


def prepare(address, *, libraries=None):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    if not version.startswith("12.4"):
        raise RuntimeError(f"Expected stock Jellyfin 12.4, got {version}.")
    viewer, viewer_id, password = ordinary_viewer(admin, address, VIEWER)
    other, other_id, other_password = ordinary_viewer(admin, address, "Other Home Hide Viewer")
    probe, probe_id, _ = ordinary_viewer(admin, address, "Home Hide Probe Viewer")
    assert len({viewer_id, other_id, probe_id}) == 3
    config = admin.request("/System/Configuration")
    config["MinResumeDurationSeconds"] = 0
    admin.request("/System/Configuration", "POST", config)
    for name, kind, path in libraries or (("Home Hide Television", "tvshows", "/media"),):
        admin.add_library(name, kind, path)
    admin.request("/Library/Refresh", "POST")
    for _ in range(45):
        indexed = viewer.request(f"/Users/{viewer_id}/Items?Recursive=true&IncludeItemTypes=Episode&Fields=MediaSources,Overview")["Items"]
        by_name = {episode["Name"]: episode for episode in indexed if episode.get("MediaSources") and episode.get("Overview")}
        if set(TITLES.values()) <= by_name.keys():
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index all exact Home Hide episodes.")
    items = {}
    for key, title in TITLES.items():
        media = by_name[title]
        source, = media["MediaSources"]
        items[key] = {"id": media["Id"], "title": title, "source": source["Id"], "synopsis": media["Overview"]}

    for age, (key, ticks) in enumerate(BOOKMARKS.items()):
        set_bookmark(viewer, items[key], ticks, age)
    set_bookmark(other, items["target"], 470_000_000, 0)
    set_bookmark(other, items["sibling"], 530_000_000, 1)
    set_bookmark(probe, items["target"], 610_000_000, 0)
    before_probe = user_data(probe, items["target"])
    probe.request(f"/UserPlayedItems/{items['target']['id']}", "DELETE")
    after_probe = user_data(probe, items["target"])
    assert after_probe == {"position": 0, "played": False}
    assert user_data(viewer, items["target"]) == {"position": BOOKMARKS["target"], "played": False}
    assert user_data(other, items["target"]) == {"position": 470_000_000, "played": False}
    viewer.request("/UserPlayedItems/" + items["prior"]["id"], "POST")
    resume = viewer.request("/UserItems/Resume?MediaTypes=Video")["Items"]
    next_up = viewer.request(f"/Shows/NextUp?UserId={viewer_id}&EnableResumable=false")["Items"]
    assert {items["target"]["id"], items["survivor"]["id"]} <= {entry["Id"] for entry in resume}
    assert items["fresh"]["id"] in {entry["Id"] for entry in next_up}
    stock = {"version": version, "viewer": viewer_id, "otherViewer": other_id, "items": items,
             "probe": {"before": before_probe, "after": after_probe}, "survivorTicks": BOOKMARKS["survivor"]}
    return stock, viewer, other, password, other_password


@contextmanager
def fixture(root, make_fixture_media=make_media, *, libraries=None):
    for name in ("media", "config", "cache"):
        (root / name).mkdir()
    make_fixture_media(root)
    container = subprocess.check_output([
        "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
        "--label", "org.moonfin.fixture=stock-tv-home-hide",
        "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
        "--mount", f"type=bind,source={root / 'config'},target=/config",
        "--mount", f"type=bind,source={root / 'cache'},target=/cache",
        "ghcr.io/jellyfin/jellyfin:12.4",
    ], text=True).strip()
    try:
        address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
        yield address, prepare(address, libraries=libraries)
    finally:
        subprocess.check_output(["docker", "stop", container])


class HideRelay(ACTIVITY["ActivityRelay"]):
    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        parts = path.strip("/").split("/")
        if self.command not in {"POST", "DELETE"} or not (
            parts[0] in {"UserPlayedItems", "UserFavoriteItems"} or parts[-1] == "UserData"
        ):
            return
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            self.server.receipt["writes"].append(dict(
                method=self.command, item=parts[-2] if parts[-1] == "UserData" else parts[-1],
                route=parts[0], status=status,
                authorized=bool(token and token[1] in self.server.tokens and "userid" not in query),
            ))

    do_DELETE = ACTIVITY["ActivityRelay"].exchange


def snapshot(stock, viewer, other):
    items = stock["items"]
    return {"active": {name: user_data(viewer, items[name]) for name in ("target", "sibling", "survivor", "prior")},
            "other": {name: user_data(other, items[name]) for name in ("target", "sibling")}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated Apple TV simulator ID.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-stock-tv-home-hide-") as temporary, fixture(Path(temporary)) as data:
        address, (stock, viewer, other, password, _) = data
        before = snapshot(stock, viewer, other)
        with ThreadingHTTPServer(("127.0.0.1", 0), HideRelay) as relay:
            relay.upstream = urlsplit(address)
            relay.fixture_key = secrets.token_urlsafe(24)
            relay.viewer_id = stock["viewer"]
            relay.tokens = set()
            relay.lock = Lock()
            relay.receipt = {"transport": [], "writes": [], "edl": [], "details": []}
            thread = Thread(target=relay.serve_forever, daemon=True)
            thread.start()
            environment = dict(os.environ, **{
                "TEST_RUNNER_MOONFIN_TV_HOME_HIDE_URL": f"http://127.0.0.1:{relay.server_port}",
                "TEST_RUNNER_MOONFIN_TV_HOME_HIDE_USERNAME": VIEWER,
                "TEST_RUNNER_MOONFIN_TV_HOME_HIDE_PASSWORD": password,
                "TEST_RUNNER_MOONFIN_TV_HOME_HIDE_VIEWER": stock["viewer"],
                "TEST_RUNNER_MOONFIN_TV_HOME_HIDE_KEY": relay.fixture_key,
                "TEST_RUNNER_MOONFIN_TV_HOME_HIDE_STOCK": json.dumps(stock),
            })
            try:
                status = subprocess.run([
                    "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                    "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                    "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath",
                    str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                    "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                    "-only-testing:" + HOST, "-only-testing:" + UI,
                ], env=environment).returncode
                if status == 0:
                    summary = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary",
                        "--path", str(args.result_bundle.resolve()),
                    ]))
                    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
                    after = snapshot(stock, viewer, other)
                    assert after["active"]["target"] == {"position": 0, "played": False}
                    assert after["active"]["sibling"] == before["active"]["sibling"]
                    assert after["active"]["prior"] == before["active"]["prior"]
                    assert after["other"] == before["other"]
            finally:
                with relay.lock:
                    captured = relay.receipt.copy()
                args.receipt.write_text(json.dumps(
                    {"stock": stock, "before": before, "after": snapshot(stock, viewer, other), **captured}, indent=2
                ) + "\n")
                relay.shutdown()
                thread.join()
    return status


if __name__ == "__main__":
    raise SystemExit(main())
