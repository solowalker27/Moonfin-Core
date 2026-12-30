#!/usr/bin/env python3
"""Verify iPhone Episode Details local-first across an exact stock Jellyfin Series queue."""

import argparse
import hashlib
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
from runpy import run_path
import secrets
import shutil
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
import time
from urllib.parse import urlencode, urlsplit


SCRIPTS = Path(__file__).resolve().parent
DOWNLOAD = run_path(SCRIPTS / "run-download-edition-fixture.py")
BOOT = run_path(SCRIPTS / "run-live-jellyfin-dvr.py")["initialize_server"]
RUN = DOWNLOAD["run"]
SHOW = "Moonfin Signal Routes"
TITLES = "The Red Beacon", "The Green Relay", "The Blue Shore"
SEED = "MoonfinNativeTests/OfflineDownloadEditionTests/testSeedStockOriginalsForEpisodeDetailsLocalFirst"
SCREEN = "MoonfinNativeUITests/OfflineDownloadEditionUITests/testStockEpisodeDetailsUsesTheOriginalAndKeepsTheOnlineSeriesQueue"
EDIT = b"0 9 0\n"


def author(media):
    series = media / SHOW
    season = series / "Season 01"
    edits = season / "edl"
    edits.mkdir(parents=True)
    (series / "tvshow.nfo").write_text(f"<tvshow><title>{SHOW}</title><year>2025</year></tvshow>\n")
    clips = []
    for index, (title, color, frequency, duration) in enumerate(zip(
            TITLES, ("red", "green", "blue"), (410, 620, 830), (24, 45, 45)), start=1):
        stem = season / f"{SHOW} S01E{index:02}"
        clip = stem.with_suffix(".mp4")
        RUN("ffmpeg", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", f"color={color}:duration={duration}:size=320x180:rate=24",
            "-f", "lavfi", "-i", f"sine=frequency={frequency}:duration={duration}",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-movflags", "+faststart", str(clip))
        stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{title}</title><season>1</season><episode>{index}</episode></episodedetails>\n")
        stem.with_suffix(".fr.srt").write_text(f"1\n00:00:09,000 --> 00:00:23,000\nCaption for {title}\n")
        clips.append(clip)
    (edits / f"{clips[1].stem}.edl").write_bytes(EDIT)
    return clips, edits / f"{clips[0].stem}.edl"


def exact_catalog(admin, viewer, owner, clips):
    admin.add_library("Episode Originals", "tvshows", "/media")
    admin.request("/Library/Refresh", "POST")
    series_query = urlencode({"Recursive": "true", "IncludeItemTypes": "Series"})
    for _ in range(45):
        listings = viewer.request(f"/Users/{owner}/Items?{series_query}")["Items"]
        series = next((item["Id"] for item in listings if item["Name"] == SHOW), None)
        if series is not None:
            listing = viewer.request(f"/Shows/{series}/Episodes?UserId={owner}")["Items"]
            if [row["Name"] for row in listing] == list(TITLES):
                break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not expose the exact three ordered episodes.")
    episode_ids = [row["Id"] for row in listing]
    captions = []
    digests = []
    for index, (identity, clip) in enumerate(zip(episode_ids, clips), start=1):
        for _ in range(30):
            item = viewer.request(f"/Users/{owner}/Items/{identity}?Fields=MediaSources,MediaStreams")
            tracks = [track for source in item.get("MediaSources", []) for track in source.get("MediaStreams", [])]
            caption = next((track for track in tracks
                            if track["Type"] == "Subtitle" and track.get("IsExternal")), None)
            if caption is not None:
                break
            time.sleep(1)
        else:
            raise RuntimeError("The viewer did not receive the episode's external text track.")
        sources = item["MediaSources"]
        if (item["SeriesId"] != series or not item.get("SeasonId") or item["IndexNumber"] != index
                or len(sources) != 1 or sources[0]["Id"] != identity or sources[0]["Container"] != "mp4"
                or caption["Codec"] not in ("srt", "subrip")):
            raise RuntimeError("The viewer did not receive the canonical MP4 occurrence.")
        captions.append(caption)
        query = urlencode({"MediaSourceId": identity})
        original = viewer.request(f"/Items/{identity}/Download?{query}")
        if original != clip.read_bytes():
            raise RuntimeError("The stock Original content differed from the exact authored bytes.")
        digests.append(hashlib.sha256(original).hexdigest())
        edited = f"/Plugins/Edl/ByItem/{identity}?{query}"
        if index == 2:
            if viewer.request(edited) != EDIT:
                raise RuntimeError("The stock EDL did not contain the successor's authored edit.")
        else:
            try:
                viewer.request(edited)
            except RuntimeError as error:
                if not str(error).endswith("HTTP 404"):
                    raise
            else:
                raise RuntimeError("An unexpected edit was returned for an unedited episode.")
    if len(set(digests)) != 3 or captions[0]["Index"] != captions[2]["Index"]:
        raise RuntimeError("The fixture must prove independent exact Originals and same-index captions.")
    return episode_ids, captions, digests


class EpisodeRelay(DOWNLOAD["LocalFirstRelay"]):
    def dispatch(self):
        route = urlsplit(self.path).path
        if route not in ("/fixture/local-episode", "/fixture/local-episode/edit"):
            return super().dispatch()
        if self.headers.get("X-Moonfin-Fixture-Key") != self.server.control_key:
            return self.status(404)
        if route.endswith("/edit") and self.command == "POST":
            self.server.authored_edl.write_bytes(EDIT)
            return self.status(204)
        if self.command != "GET":
            return self.status(405)
        folder = DOWNLOAD["local_download_folder"](self.server.device)
        records = json.loads((folder / "index.json").read_text())
        owned = {record["itemID"]: record for record in records
                 if record.get("accountID") == self.server.download_account}
        current = owned[self.server.edl_item]
        with self.server.lock:
            result = {
                "transport": self.server.receipt["transport"],
                "savedItems": sorted(owned),
                "bookmark": current.get("positionTicks"),
                "completed": current.get("bookmarkCompleted", False),
            }
            return self.status(200, json.dumps(result).encode())


def verify_saved(device, account, identities, digests):
    folder = DOWNLOAD["local_download_folder"](device)
    records = json.loads((folder / "index.json").read_text())
    records = {record["itemID"]: record for record in records if record.get("accountID") == account}
    if set(records) != {identities[0], identities[2]}:
        raise RuntimeError("Exactly episodes 1 and 3 must be saved for this viewer.")
    for index in (0, 2):
        identifier = identities[index]
        record = records[identifier]
        if record["mediaSourceID"] != identifier or record["mediaType"] != "Episode":
            raise RuntimeError("A saved episode did not retain its exact Original authority.")
        if hashlib.sha256((folder / record["fileName"]).read_bytes()).hexdigest() != digests[index]:
            raise RuntimeError("The saved file does not equal its exact stock Original.")


def signed_flow(options, admin, user, owner, password, identities, captions, digests, edit):
    with ThreadingHTTPServer(("127.0.0.1", 0), EpisodeRelay) as relay:
        relay.stock_port = urlsplit(admin.address).port
        relay.lock = Lock()
        relay.release_stop = Event()
        relay.hold_edl = Event()
        relay.edl_item = identities[0]
        relay.authored_edl = edit
        relay.control_key = secrets.token_urlsafe(24)
        relay.device = options.device
        relay.receipt = {"transport": []}
        address = f"http://127.0.0.1:{relay.server_port}"
        relay.download_account = f"jellyfin|{address}|{owner}"
        environment = {f"MOONFIN_EDITION_{key}": value for key, value in {
            "URL": address, "USER": user, "PASSWORD": password, "OWNER": owner,
            "ITEM": identities[0], "TITLE": TITLES[0], "LOCAL_TEXT": str(captions[0]["Index"]),
            "LOCAL_TEXT_TITLE": captions[0]["DisplayTitle"], "LOCAL_KEY": relay.control_key,
            "NEXT_EPISODE": identities[1], "NEXT_TITLE": TITLES[1],
            "SAVED_LATER": identities[2], "SAVED_LATER_TITLE": TITLES[2],
        }.items()}
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        try:
            xctestrun = options.xctestrun.resolve()
            DOWNLOAD["run_hosted_test"](options.device, xctestrun, options.seed_result.resolve(), environment, SEED)
            verify_saved(options.device, relay.download_account, identities, digests)
            runner = os.environ | {f"TEST_RUNNER_{key}": value for key, value in environment.items()}
            RUN("xcodebuild", "test-without-building", "-xctestrun", str(xctestrun), "-destination", f"id={options.device}",
                "-parallel-testing-enabled", "NO", f"-only-testing:{SCREEN}", "-resultBundlePath", str(options.result.resolve()),
                environment=runner)
            verify_saved(options.device, relay.download_account, identities, digests)
        finally:
            relay.shutdown()
            thread.join()
            options.receipt.write_text(json.dumps({"episodes": identities, "originalSHA256": digests,
                                                   "siblingCaptionIndex": captions[0]["Index"], **relay.receipt},
                                                  indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--edl-plugin", required=True, type=Path)
    parser.add_argument("--device")
    parser.add_argument("--xctestrun", type=Path)
    parser.add_argument("--seed-result", type=Path)
    parser.add_argument("--result", type=Path)
    parser.add_argument("--receipt", type=Path)
    parser.add_argument("--probe", action="store_true", help="Verify the exact stock contract without Xcode or a simulator")
    options = parser.parse_args()
    if not options.probe and any(value is None for value in (
            options.device, options.xctestrun, options.seed_result, options.result, options.receipt)):
        parser.error("Signed verification requires --device, --xctestrun, --seed-result, --result and --receipt.")
    with TemporaryDirectory(prefix="moonfin-stock-local-episode-") as temporary:
        root = Path(temporary)
        config, cache, media = (root / name for name in ("config", "cache", "media"))
        cache.mkdir()
        plugin = config / "plugins" / "edl"
        plugin.mkdir(parents=True)
        shutil.copyfile(options.edl_plugin, plugin / "Jellyfin.Plugin.Edl.dll")
        clips, edit = author(media)
        container = RUN("docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
                        "--label", "org.moonfin.fixture=iphone-local-first-episode",
                        "--mount", f"type=bind,source={config},target=/config",
                        "--mount", f"type=bind,source={cache},target=/cache",
                        "--mount", f"type=bind,source={media},target=/media,readonly",
                        "ghcr.io/jellyfin/jellyfin:12.4", capture=True)
        try:
            address = "http://" + RUN("docker", "port", container, "8096/tcp", capture=True)
            admin = DOWNLOAD["Jellyfin"](address)
            BOOT(admin, secrets.token_urlsafe(18))
            user = "local-first-episode-viewer"
            viewer, owner, password = DOWNLOAD["ordinary_downloader"](admin, user)
            identities, captions, digests = exact_catalog(admin, viewer, owner, clips)
            version = viewer.request("/System/Info/Public")["Version"]
            print(f"Stock Jellyfin {version} verified three ordered canonical MP4 Originals with distinct exact bytes, "
                  "same-index sibling captions, and the selected episode 2 EDL 0 to 9.", flush=True)
            if not options.probe:
                signed_flow(options, admin, user, owner, password, identities, captions, digests, edit)
        finally:
            RUN("docker", "stop", container, capture=True)


if __name__ == "__main__":
    main()
