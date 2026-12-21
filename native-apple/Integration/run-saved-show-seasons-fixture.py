#!/usr/bin/env python3
"""Verify signed Saved Shows season selection with authorized stock Jellyfin originals."""

import argparse
from contextlib import contextmanager, nullcontext
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
from runpy import run_path
import secrets
import tempfile
from threading import Lock, Thread
import time
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
STOCK = run_path(NATIVE / "Integration/run-download-edition-fixture.py")
DVR = run_path(NATIVE / "Integration/run-live-jellyfin-dvr.py")
BROWSE = run_path(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py")
SEED = "MoonfinNativeTests/LiveSmartDownloadsTests/testSeedStockSavedShowsWithPlayableOriginals"
SCREEN = "MoonfinNativeUITests/DownloadsOverviewUITests/testStockSavedShowSelectsOneSeasonAndKeepsItAfterOfflineResume"
DETAILS = "MoonfinNativeUITests/DownloadsOverviewUITests/testStockSavedEpisodeDetailsAndResumeStayLocal"
OVERVIEW = "A saved route home from the second survey."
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


def make_media(root, *, details=False):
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
        if details and name == "Return Point":
            STOCK["run"](
                "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=red:duration=60:size=320x180:rate=24",
                "-f", "lavfi", "-i", "sine=frequency=410:duration=60", "-c:v", "libx264", "-preset", "ultrafast",
                "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart", str(stem.with_suffix(".mp4")),
            )
        else:
            os.link(template, stem.with_suffix(".mp4"))
        plot = f"<plot>{OVERVIEW}</plot>" if name == "Return Point" else ""
        stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{name}</title><season>{season}</season><episode>{episode}</episode>{plot}</episodedetails>\n"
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


class OfflineDetailsRelay(BROWSE["LibraryRelay"]):
    def end_headers(self):
        if urlsplit(self.path).path.endswith("/Download"):
            self.send_header("Content-Disposition", 'attachment; filename="saved-episode.mp4"')
        super().end_headers()

    def exchange(self):
        path = urlsplit(self.path).path
        server = self.server
        if path in ("/fixture/details-offline", "/fixture/details-receipt"):
            if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
                return self.reply(404)
            if path.endswith("offline") and self.command == "POST":
                with server.lock:
                    server.offline = True
            elif path.endswith("offline") or self.command != "GET":
                return self.reply(405)
            with server.lock:
                return self.reply(200, json.dumps({"offline": server.offline, **server.receipt}).encode())

        with server.lock:
            if server.offline:
                if server.episode_id in path.split("/"):
                    server.receipt["episodeReads"] += 1
                if path.startswith("/Videos/"):
                    server.receipt["videoReads"] += 1
                if "/Images/" in path:
                    server.receipt["artworkReads"] += 1
                return self.reply(503)
        return super().exchange()

    def catalog_rejection(self, path, query):
        return None

    do_GET = exchange
    do_POST = exchange
    do_HEAD = exchange


@contextmanager
def blocked_details_provider(address, owner, episode_id):
    with ThreadingHTTPServer(("127.0.0.1", 0), OfflineDetailsRelay) as relay:
        relay.upstream = urlsplit(address)
        relay.viewer_id, relay.episode_id = owner, episode_id
        relay.lock, relay.tokens = Lock(), set()
        relay.fixture_key = secrets.token_urlsafe(18)
        relay.offline = False
        relay.receipt = {"episodeReads": 0, "videoReads": 0, "artworkReads": 0}
        server = Thread(target=relay.serve_forever, daemon=True)
        server.start()
        try:
            yield f"http://127.0.0.1:{relay.server_address[1]}", relay.fixture_key
        finally:
            relay.shutdown()
            server.join()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    parser.add_argument("--xctestrun", required=True, type=Path)
    parser.add_argument("--seed-result", required=True, type=Path)
    parser.add_argument("--result", required=True, type=Path)
    parser.add_argument("--details", action="store_true", help="Verify local episode Details with the stock backend gated")
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="moonfin-saved-show-stock-") as work:
        root = Path(work)
        make_media(root, details=options.details)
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
            provider = blocked_details_provider(address, owner_id, episode_ids["secondResume"]) if options.details else nullcontext((address, ""))
            with provider as (endpoint, fixture_key):
                shared["MOONFIN_SAVED_SHOW_URL"] = seed["MOONFIN_SAVED_SHOW_URL"] = endpoint
                if options.details:
                    shared["MOONFIN_SAVED_SHOW_DETAILS_KEY"] = fixture_key
                STOCK["run_hosted_test"](options.device, options.xctestrun.resolve(), options.seed_result.resolve(), seed, SEED)
                environment = os.environ | {"TEST_RUNNER_" + key: value for key, value in shared.items()}
                test = DETAILS if options.details else SCREEN
                run("xcodebuild", "test-without-building", "-xctestrun", str(options.xctestrun.resolve()),
                    "-destination", f"id={options.device}", "-parallel-testing-enabled", "NO",
                    f"-only-testing:{test}", "-resultBundlePath", str(options.result.resolve()), environment=environment)
        finally:
            run("docker", "stop", container, capture=True)


if __name__ == "__main__":
    main()
