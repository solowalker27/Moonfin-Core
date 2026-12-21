#!/usr/bin/env python3
"""Verify signed Saved Shows season selection with authorized stock Jellyfin originals."""

import argparse
import json
import os
from pathlib import Path
from runpy import run_path
import secrets
import tempfile
import time
from urllib.parse import urlencode

NATIVE = Path(__file__).resolve().parents[1]
STOCK = run_path(NATIVE / "Integration/run-download-edition-fixture.py")
DVR = run_path(NATIVE / "Integration/run-live-jellyfin-dvr.py")
SEED = "MoonfinNativeTests/LiveSmartDownloadsTests/testSeedStockSavedShowsWithPlayableOriginals"
SCREEN = "MoonfinNativeUITests/DownloadsOverviewUITests/testStockSavedShowSelectsOneSeasonAndKeepsItAfterOfflineResume"
SHOW = "Offline Atlas"
SOLO = "One Trail"
EPISODES = {
    "special": (SHOW, 0, 1, "Hidden Map"),
    "first": (SHOW, 1, 1, "First Survey"),
    "secondStart": (SHOW, 2, 1, "Second Survey"),
    "secondResume": (SHOW, 2, 2, "Return Point"),
    "foreign": (SHOW, 2, 3, "Another Viewer’s Field Note"),
    "solo": (SOLO, 1, 1, "Only Trail"),
}


def make_media(root):
    shows = root / "media"
    shows.mkdir()
    template = root / "episode.mp4"
    STOCK["run"](
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=duration=60:size=320x180:rate=24",
        "-f", "lavfi", "-i", "sine=frequency=560:duration=60", "-c:v", "libx264", "-preset", "ultrafast",
        "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart", str(template),
    )
    for show in (SHOW, SOLO):
        directory = shows / (show + " (2025)")
        directory.mkdir()
        (directory / "tvshow.nfo").write_text(f"<tvshow><title>{show}</title><year>2025</year></tvshow>\n")
    for show, season, episode, name in EPISODES.values():
        directory = shows / (show + " (2025)") / ("Specials" if season == 0 else f"Season {season:02d}")
        directory.mkdir(exist_ok=True)
        stem = directory / f"{show} S{season:02d}E{episode:02d}"
        os.link(template, stem.with_suffix(".mp4"))
        stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{name}</title><season>{season}</season><episode>{episode}</episode></episodedetails>\n"
        )


def catalog(admin, viewer, viewer_id):
    admin.add_library("Saved Show Fixtures", "tvshows", "/media")
    admin.request("/Library/Refresh", "POST")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Series"})
    types = {key: (show, season, episode) for key, (show, season, episode, _) in EPISODES.items()}
    for _ in range(50):
        shows = viewer.request(f"/Users/{viewer_id}/Items?{query}")["Items"]
        series = {item["Name"]: item["Id"] for item in shows if item["Name"] in (SHOW, SOLO)}
        if len(series) == 2:
            rows = {}
            for show, identifier in series.items():
                episodes = viewer.request(f"/Shows/{identifier}/Episodes?UserId={viewer_id}")["Items"]
                rows.update({(show, item.get("ParentIndexNumber"), item.get("IndexNumber")): item["Id"] for item in episodes})
            if all(key in rows for key in types.values()):
                return series, {key: rows[value] for key, value in types.items()}
        time.sleep(1)
    raise RuntimeError("The stock Jellyfin fixture must expose the exact saved shows and aired episode numbers.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    parser.add_argument("--xctestrun", required=True, type=Path)
    parser.add_argument("--seed-result", required=True, type=Path)
    parser.add_argument("--result", required=True, type=Path)
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="moonfin-saved-show-stock-") as work:
        root = Path(work)
        make_media(root)
        for name in ("config", "cache"):
            (root / name).mkdir()
        run = STOCK["run"]
        container = run("docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
                        "--mount", f"type=bind,source={root / 'config'},target=/config",
                        "--mount", f"type=bind,source={root / 'cache'},target=/cache",
                        "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                        "ghcr.io/jellyfin/jellyfin:12.4", capture=True)
        try:
            address = "http://" + run("docker", "port", container, "8096/tcp", capture=True)
            admin = STOCK["Jellyfin"](address)
            DVR["initialize_server"](admin, secrets.token_urlsafe(18))
            configuration = admin.request("/System/Configuration")
            configuration["MinResumeDurationSeconds"] = 0
            admin.request("/System/Configuration", "POST", configuration)
            username, foreign = "saved-show-viewer", "saved-show-other"
            viewer, owner_id, password = STOCK["ordinary_downloader"](admin, username)
            _, foreign_id, foreign_password = STOCK["ordinary_downloader"](admin, foreign)
            series, episode_ids = catalog(admin, viewer, owner_id)
            version = viewer.request("/System/Info/Public")["Version"]
            print(f"Stock Jellyfin {version} supplied two exact saved shows and six episode identities for two ordinary viewers.",
                  flush=True)
            shared = {
                "MOONFIN_SAVED_SHOW_URL": address, "MOONFIN_SAVED_SHOW_USER": username,
                "MOONFIN_SAVED_SHOW_PASSWORD": password, "MOONFIN_SAVED_SHOW_OWNER": owner_id,
                "MOONFIN_SAVED_SHOW_GROUP": series[SHOW], "MOONFIN_SAVED_SHOW_SOLO": series[SOLO],
                "MOONFIN_SAVED_SHOW_EPISODES": json.dumps(episode_ids),
            }
            seed = shared | {
                "MOONFIN_SAVED_SHOW_OTHER_USER": foreign, "MOONFIN_SAVED_SHOW_OTHER_ID": foreign_id,
                "MOONFIN_SAVED_SHOW_OTHER_PASSWORD": foreign_password,
            }
            STOCK["run_hosted_test"](options.device, options.xctestrun.resolve(), options.seed_result.resolve(), seed, SEED)
            environment = os.environ | {"TEST_RUNNER_" + key: value for key, value in shared.items()}
            run("xcodebuild", "test-without-building", "-xctestrun", str(options.xctestrun.resolve()),
                "-destination", f"id={options.device}", "-parallel-testing-enabled", "NO",
                f"-only-testing:{SCREEN}", "-resultBundlePath", str(options.result.resolve()), environment=environment)
        finally:
            run("docker", "stop", container, capture=True)


if __name__ == "__main__":
    main()
