#!/usr/bin/env python3
"""Check Apple TV Next Up series suppression against ordinary stock Jellyfin profiles."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock, Thread
import time
from urllib.parse import urlsplit


NATIVE = Path(__file__).resolve().parents[1]
HIDE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-home-hide.py"))
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinHomeNextUpHideViewers"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinHomeNextUpHideSuppressesOnlyTheSelectedSeries"
VIEWER = "Home Hide Viewer"
OTHER = "Other Home Hide Viewer"


class NextUpRelay(HIDE["HideRelay"]):
    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if self.command in {"POST", "DELETE"} and path.lower().startswith("/livetv/"):
            with self.server.lock:
                self.server.receipt["liveWrites"].append({"method": self.command, "status": status})


def make_media(root):
    HIDE["make_media"](root)
    for series, episodes in (
        ("Fresh Series", ((3, "Saved Episode in the Fresh Series"),)),
        ("Other Next Up Series", ((1, "Other Series Previous Episode"), (2, "Surviving Next Up Episode"))),
    ):
        folder = root / "media" / f"{series} (2025)"
        season = folder / "Season 01"
        if not season.exists():
            season.mkdir(parents=True)
            (folder / "tvshow.nfo").write_text(f"<tvshow><title>{series}</title><year>2025</year></tvshow>\n")
        for number, title in episodes:
            stem = season / f"{series} S01E{number:02d}"
            os.link(root / "episode.mp4", stem.with_suffix(".mp4"))
            stem.with_suffix(".nfo").write_text(
                f"<episodedetails><title>{title}</title><season>1</season><episode>{number}</episode>"
                f"<aired>2025-01-0{number}</aired><plot>{title} stock synopsis.</plot></episodedetails>\n"
            )


def shelves(viewer, viewer_id):
    resume = viewer.request("/UserItems/Resume?MediaTypes=Video")["Items"]
    next_up = viewer.request(f"/Shows/NextUp?UserId={viewer_id}&EnableResumable=false")["Items"]
    return {"resume": [item["Id"] for item in resume], "nextUp": [item["Id"] for item in next_up]}


def arrange(stock, viewer, other, combined):
    extras = {"nextSibling": "Saved Episode in the Fresh Series", "nextSurvivor": "Surviving Next Up Episode",
              "nextPrior": "Other Series Previous Episode"}
    for _ in range(30):
        rows = viewer.request(f"/Users/{stock['viewer']}/Items?Recursive=true&IncludeItemTypes=Episode&Fields=MediaSources,Overview")
        by_name = {row["Name"]: row for row in rows["Items"]}
        if all(by_name.get(name, {}).get("MediaSources") for name in extras.values()):
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the same-series bookmark and the independent Next Up episodes.")
    items = stock["items"]
    for key, title in extras.items():
        row = by_name[title]
        source, = row["MediaSources"]
        items[key] = {"id": row["Id"], "title": title, "source": source["Id"], "synopsis": row["Overview"]}
    for profile in (viewer, other):
        profile.request(f"/UserPlayedItems/{items['nextPrior']['id']}", "POST")
        profile.request(f"/UserPlayedItems/{items['prior']['id']}", "POST")
    HIDE["set_bookmark"](viewer, items["nextSibling"], 550_000_000, 9)
    HIDE["set_bookmark"](other, items["nextSibling"], 630_000_000, 8)
    if combined:
        HIDE["set_bookmark"](viewer, items["fresh"], 270_000_000, 0)
    visible = shelves(viewer, stock["viewer"])
    other_visible = shelves(other, stock["otherViewer"])
    assert items["nextSibling"]["id"] in visible["resume"], visible
    assert items["fresh"]["id"] in other_visible["nextUp"] and items["nextSibling"]["id"] in other_visible["resume"], other_visible
    assert items["nextSurvivor"]["id"] in visible["nextUp"], visible
    target_rows = "resume" if combined else "nextUp"
    assert items["fresh"]["id"] in visible[target_rows], visible
    stock["combined"] = combined
    stock["legacyHiddenSeries"] = by_name[items["target"]["title"]]["SeriesId"]
    return stock


def snapshot(stock, viewer, other):
    items = stock["items"]
    read = HIDE["user_data"]
    return {
        "active": {key: read(viewer, items[key]) for key in ("fresh", "nextSibling", "prior", "nextSurvivor", "target")},
        "other": {key: read(other, items[key]) for key in ("fresh", "nextSibling", "prior")},
        "activeRows": shelves(viewer, stock["viewer"]),
        "otherRows": shelves(other, stock["otherViewer"]),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated Apple TV simulator ID.")
    parser.add_argument("--case", choices=("separate", "combined"), required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    combined = args.case == "combined"
    with TemporaryDirectory(prefix="moonfin-stock-tv-next-up-hide-") as temporary, HIDE["fixture"](Path(temporary), make_media) as data:
        address, (stock, viewer, other, password, other_password) = data
        arrange(stock, viewer, other, combined)
        before = snapshot(stock, viewer, other)
        with ThreadingHTTPServer(("127.0.0.1", 0), NextUpRelay) as relay:
            relay.upstream = urlsplit(address)
            relay.fixture_key = secrets.token_urlsafe(24)
            relay.viewer_id = stock["viewer"]
            relay.tokens = set()
            relay.lock = Lock()
            relay.receipt = {"transport": [], "writes": [], "edl": [], "details": [], "liveWrites": []}
            thread = Thread(target=relay.serve_forever, daemon=True)
            thread.start()
            environment = dict(os.environ, **{
                "TEST_RUNNER_MOONFIN_TV_NEXT_UP_HIDE_URL": f"http://127.0.0.1:{relay.server_port}",
                "TEST_RUNNER_MOONFIN_TV_NEXT_UP_HIDE_USERNAME": VIEWER,
                "TEST_RUNNER_MOONFIN_TV_NEXT_UP_HIDE_PASSWORD": password,
                "TEST_RUNNER_MOONFIN_TV_NEXT_UP_HIDE_OTHER_USERNAME": OTHER,
                "TEST_RUNNER_MOONFIN_TV_NEXT_UP_HIDE_OTHER_PASSWORD": other_password,
                "TEST_RUNNER_MOONFIN_TV_NEXT_UP_HIDE_KEY": relay.fixture_key,
                "TEST_RUNNER_MOONFIN_TV_NEXT_UP_HIDE_STOCK": json.dumps(stock),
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
                    expected_active = {**before["active"], "fresh": {"position": 0, "played": False}}
                    assert after["active"] == expected_active and after["other"] == before["other"]
                    assert after["otherRows"] == before["otherRows"]
                    if not combined:
                        assert after["activeRows"] == before["activeRows"]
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
