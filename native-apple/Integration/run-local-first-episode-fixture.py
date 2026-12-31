#!/usr/bin/env python3
"""Verify iPhone Episode Details local-first across an exact stock Jellyfin Series queue."""

import argparse
import hashlib
from http.server import ThreadingHTTPServer
from io import BytesIO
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
from zipfile import ZipFile


SCRIPTS = Path(__file__).resolve().parent
DOWNLOAD = run_path(SCRIPTS / "run-download-edition-fixture.py")
BOOT = run_path(SCRIPTS / "run-live-jellyfin-dvr.py")["initialize_server"]
SEGMENTS = run_path(SCRIPTS / "run-live-jellyfin-tvos-intro.py")
RUN = DOWNLOAD["run"]
SHOW = "Moonfin Signal Routes"
TITLES = "The Red Beacon", "The Green Relay", "The Blue Shore"
SEED = "MoonfinNativeTests/OfflineDownloadEditionTests/testSeedStockOriginalsForEpisodeDetailsLocalFirst"
SCREEN = "MoonfinNativeUITests/OfflineDownloadEditionUITests/testStockEpisodeDetailsUsesTheOriginalAndKeepsTheOnlineSeriesQueue"
NEXT_UP_SCREEN = "MoonfinNativeUITests/OfflineDownloadEditionUITests/testStockTerminalNextUpSelectsTheExactSavedOriginalAfterStop"
MANUAL_SCREEN = "MoonfinNativeUITests/OfflineDownloadEditionUITests/testStockManualEpisodeQueueUsesExactSavedOriginalAndCanStreamTheQueue"
CREDITS_SCREEN = "MoonfinNativeUITests/OfflineDownloadEditionUITests/testStockEarlyCreditsNextUpUsesTheExactSavedOriginal"
OFFLINE_SECONDARY_SCREEN = "MoonfinNativeUITests/OfflineDownloadEditionUITests/testStockSecondaryCaptionsFollowTheExactOfflineOriginal"
HOME_SCREEN = "MoonfinNativeUITests/OfflineDownloadEditionUITests/testStockHomeActivityOpensExactSavedOriginals"
HOME_EDIT = b"0 24 0\n"
HOME_BOOKMARK = 130_000_000
SECONDARY_LANGUAGES = {"eng": "Primary", "fra": "French", "spa": "Spanish"}
EDIT = b"0 9 0\n"
OPENING_EDIT = b"0 6 0\n"
CREDITS_START, CREDITS_END, ORIGINAL_LENGTH = 4, 36, 65


def author(media, *, next_up, manual=False, credits=False, offline_secondary=False, home_activity=False):
    series = media / SHOW
    season = series / "Season 01"
    edits = season / "edl"
    edits.mkdir(parents=True)
    (series / "tvshow.nfo").write_text(f"<tvshow><title>{SHOW}</title><year>2025</year></tvshow>\n")
    clips = []
    first_duration = ORIGINAL_LENGTH if credits else 48 if manual or offline_secondary or home_activity else 24
    for index, (title, color, frequency, duration) in enumerate(zip(
            TITLES, ("red", "green", "blue"), (410, 620, 830), (first_duration, 45, 45)), start=1):
        stem = season / f"{SHOW} S01E{index:02}"
        clip = stem.with_suffix(".mp4")
        chapters = []
        if manual or (credits and index == 1):
            metadata = media.parent / f"chapters-{index}.txt"
            marks = ([("Cold Open", 0, CREDITS_START), ("Credits", CREDITS_START, CREDITS_END),
                      ("Final Scene", CREDITS_END, duration)] if credits
                     else [("Opening", 0, 20), ("Main Scene", 20, duration)])
            SEGMENTS["write_marker_chapters"](metadata, marks)
            chapters = ["-f", "ffmetadata", "-i", str(metadata), "-map", "0:v", "-map", "1:a", "-map_chapters", "2"]
        RUN("ffmpeg", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", f"color={color}:duration={duration}:size=320x180:rate=24",
            "-f", "lavfi", "-i", f"sine=frequency={frequency}:duration={duration}", *chapters,
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-movflags", "+faststart", str(clip))
        stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{title}</title><season>1</season><episode>{index}</episode></episodedetails>\n")
        if (manual or credits or home_activity) and index == 2:
            cue_start = "00:00:00,000"
        else:
            cue_start = "00:00:01,000" if next_up and index == 2 else "00:00:09,000"
        cue_end = f"00:01:{duration - 1 - 60:02d},000" if credits and index == 1 else "00:00:23,000"
        if offline_secondary:
            for language, prefix in SECONDARY_LANGUAGES.items():
                stem.with_suffix(f".{language}.srt").write_text(
                    f"1\n00:00:00,000 --> 00:00:43,000\n{prefix} for {title}\n")
        else:
            stem.with_suffix(".fr.srt").write_text(f"1\n{cue_start} --> {cue_end}\nCaption for {title}\n")
        clips.append(clip)
    target = edits / f"{clips[1].stem}.edl"
    if home_activity:
        return clips, edits / f"{clips[0].stem}.edl"
    if offline_secondary:
        return clips, target
    if manual or credits:
        (edits / f"{clips[0].stem}.edl").write_bytes(OPENING_EDIT if credits else EDIT)
        return clips, target
    if next_up:
        return clips, target
    target.write_bytes(EDIT)
    return clips, edits / f"{clips[0].stem}.edl"


def exact_catalog(admin, viewer, owner, clips, *, next_up, manual=False, credits=False, offline_secondary=False, home_activity=False):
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
    secondary = {}
    digests = []
    for index, (identity, clip) in enumerate(zip(episode_ids, clips), start=1):
        for _ in range(30):
            item = viewer.request(f"/Users/{owner}/Items/{identity}?Fields=MediaSources,MediaStreams")
            tracks = [track for source in item.get("MediaSources", []) for track in source.get("MediaStreams", [])]
            text = [track for track in tracks if track["Type"] == "Subtitle" and track.get("IsExternal")]
            if offline_secondary:
                language_tracks = {track["Language"]: track for track in text}
                if len(text) == 3 and set(language_tracks) == set(SECONDARY_LANGUAGES):
                    caption = language_tracks["fra"]
                    break
            elif text:
                caption = text[0]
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
        if offline_secondary:
            sidecars = {}
            for language, track in language_tracks.items():
                if track["Codec"] not in ("srt", "subrip") or track.get("IsForced"):
                    raise RuntimeError("Stock did not expose the exact ordinary external SubRip track.")
                path = f"/Videos/{identity}/{identity}/Subtitles/{track['Index']}/Stream.js"
                expected = f"{SECONDARY_LANGUAGES[language]} for {TITLES[index - 1]}"
                if expected not in json.dumps(viewer.request(path)):
                    raise RuntimeError("The exact stock text delivery did not include its authored cue.")
                sidecars[language] = {"index": track["Index"], "title": track["DisplayTitle"], "cue": expected}
            secondary[identity] = sidecars
        query = urlencode({"MediaSourceId": identity})
        original = viewer.request(f"/Items/{identity}/Download?{query}")
        if original != clip.read_bytes():
            raise RuntimeError("The stock Original content differed from the exact authored bytes.")
        digests.append(hashlib.sha256(original).hexdigest())
        edited = f"/Plugins/Edl/ByItem/{identity}?{query}"
        expected_edit = ((OPENING_EDIT if credits else EDIT)
                         if index == (1 if manual or credits else 2) and not (next_up or offline_secondary or home_activity) else None)
        if expected_edit is not None:
            if viewer.request(edited) != expected_edit:
                raise RuntimeError("The stock EDL did not contain the exact authored edit.")
        else:
            try:
                viewer.request(edited)
            except RuntimeError as error:
                if not str(error).endswith("HTTP 404"):
                    raise
            else:
                raise RuntimeError("An unexpected edit was returned for an unedited episode.")
    if len(set(digests)) != 3 or len({caption["Index"] for caption in captions}) != 1:
        raise RuntimeError("The fixture must prove independent exact Originals and same-index captions.")
    if offline_secondary:
        first, sibling = (secondary[episode_ids[index]]["fra"] for index in (0, 2))
        if (first["index"], first["title"]) != (sibling["index"], sibling["title"]) or first["cue"] == sibling["cue"]:
            raise RuntimeError("The two owned Episodes must share the French descriptor and index, with distinct cues.")
    return episode_ids, captions, digests, secondary


def exact_home_activity(viewer, owner, identities, *, next_up):
    first, second, _ = identities
    if next_up:
        viewer.request(f"/UserPlayedItems/{first}", "POST")
        endpoint = f"/Shows/NextUp?UserId={owner}&EnableResumable=false"
        target, ticks = second, 0
    else:
        viewer.request(f"/UserItems/{first}/UserData", "POST", {"PlaybackPositionTicks": HOME_BOOKMARK})
        endpoint = "/UserItems/Resume?MediaTypes=Video"
        target, ticks = first, HOME_BOOKMARK
    rows = viewer.request(endpoint)["Items"]
    bookmark = viewer.request(f"/UserItems/{target}/UserData")
    if [row["Id"] for row in rows] != [target] or bookmark["PlaybackPositionTicks"] != ticks or bookmark["Played"]:
        raise RuntimeError("Stock Jellyfin did not publish the exact ordinary Home activity occurrence and bookmark.")
    return {"kind": "next-up" if next_up else "continue-watching", "item": target, "ticks": ticks}


def exact_credits(admin, viewer, episode):
    task, = [entry for entry in admin.request("/ScheduledTasks") if entry["Name"] == "Media Segment Scan"]
    admin.request(f"/ScheduledTasks/Running/{task['Id']}", "POST")
    for _ in range(40):
        segments = viewer.request(f"/MediaSegments/{episode}")["Items"]
        markers = [segment for segment in segments if segment["Type"] == "Outro"]
        if markers:
            marker, = markers
            assert marker["ItemId"] == episode
            assert (marker["StartTicks"], marker["EndTicks"]) == (CREDITS_START * 10_000_000, CREDITS_END * 10_000_000)
            print(f"Stock Chapter Segments verified the exact {CREDITS_START}–{CREDITS_END}s Credits and {ORIGINAL_LENGTH}s Original.", flush=True)
            return marker
        time.sleep(1)
    raise RuntimeError("Stock Chapter Segments did not publish the authored Credits and post-credits tail.")


class EpisodeRelay(DOWNLOAD["LocalFirstRelay"]):
    def event(self, target, details):
        if self.server.credits:
            parts = target.path.strip("/").split("/")
            if self.command == "GET" and len(parts) == 2 and parts[0] == "MediaSegments":
                return {"kind": "segments", "item": parts[1], "source": parts[1]}
            if self.command == "POST" and parts[0] == "UserPlayedItems":
                return {"kind": "watched", "item": parts[-1], "source": parts[-1]}
        if self.server.credits or self.server.offline_secondary:
            parts = target.path.strip("/").split("/")
            if (self.command == "GET" and len(parts) == 6 and parts[0] == "Videos"
                    and parts[3] == "Subtitles" and parts[4].isdigit()):
                event = {"kind": "subtitle", "item": parts[1], "source": parts[2], "subtitleIndex": int(parts[4])}
                if self.server.offline_secondary:
                    event["authorized"] = bool(self.headers.get("Authorization"))
                return event
        return super().event(target, details)

    def dispatch(self):
        target = urlsplit(self.path)
        route = target.path
        if self.server.stop_item is not None and route == "/Sessions/Playing/Stopped" and self.command == "POST":
            body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
            event = self.event(target, json.loads(body))
            if event["kind"] == "stop" and event["item"] == self.server.stop_item:
                with self.server.lock:
                    self.server.stop_result = None
                    self.server.release_stop.clear()
                    self.server.receipt["transport"].append({**event, "kind": "stop-held", "status": None})
                if not self.server.release_stop.wait(18):
                    return self.status(503)
                if self.server.stop_result == "refuse":
                    with self.server.lock:
                        self.server.receipt["transport"].append({**event, "status": 503})
                    return self.status(503)
            self.rfile = BytesIO(body)
        if self.server.offline_secondary:
            if route in ("/fixture/local-episode/offline", "/fixture/local-episode/online") and self.command == "POST":
                if self.headers.get("X-Moonfin-Fixture-Key") != self.server.control_key:
                    return self.status(404)
                with self.server.lock:
                    self.server.offline = route.endswith("/offline")
                    self.server.receipt["connectivity"].append(self.server.offline)
                return self.status(204)
            if self.server.offline and route != "/fixture/local-episode":
                body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
                details = json.loads(body) if body and self.headers.get("Content-Type", "").startswith("application/json") else {}
                event = self.event(target, details)
                if event and event["kind"] != "bookmark":
                    with self.server.lock:
                        self.server.receipt["blockedPlayback"].append(event)
                return self.status(503)
            if route == self.server.legacy_sidecar and not target.query and self.command == "GET":
                event = self.event(target, {})
                with self.server.lock:
                    self.server.receipt["transport"].append({**event, "status": 302})
                self.send_response(302)
                self.send_header("Location", self.server.legacy_sidecar + "?stock=legacy")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
        if route not in ("/fixture/local-episode", "/fixture/local-episode/edit",
                         "/fixture/local-episode/clear-edit", "/fixture/local-episode/accept", "/fixture/local-episode/refuse"):
            return super().dispatch()
        if self.headers.get("X-Moonfin-Fixture-Key") != self.server.control_key:
            return self.status(404)
        if route.endswith("/edit") and self.command == "POST":
            self.server.authored_edl.write_bytes(EDIT)
            return self.status(204)
        if route.endswith("/clear-edit") and self.command == "POST" and self.server.credits:
            self.server.authored_edl.unlink(missing_ok=True)
            return self.status(204)
        if route.endswith(("/accept", "/refuse")) and self.command == "POST" and self.server.stop_item is not None:
            with self.server.lock:
                self.server.stop_result = route.rsplit("/", 1)[-1]
                self.server.release_stop.set()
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
            if self.server.offline_secondary:
                result.update(offline=self.server.offline, blockedPlayback=self.server.receipt["blockedPlayback"])
            return self.status(200, json.dumps(result).encode())


class HomeActivityRelay(EpisodeRelay):
    def event(self, target, details):
        if self.command == "GET" and target.path in ("/UserItems/Resume", "/Shows/NextUp"):
            return {"kind": "home-resume" if target.path.endswith("Resume") else "home-next-up",
                    "item": "", "source": "", "authorized": bool(self.headers.get("Authorization"))}
        return super().event(target, details)

    def dispatch(self):
        path = urlsplit(self.path).path
        if path in ("/fixture/local-episode/home-next", "/fixture/local-episode/edit", "/fixture/local-episode/clear-edit"):
            if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.control_key:
                return self.status(404)
            if path.endswith("/home-next"):
                result = self.server.home_next()
                with self.server.lock:
                    self.server.receipt["homeActivities"].append(result)
            elif path.endswith("/clear-edit"):
                self.server.authored_edl.unlink(missing_ok=True)
            else:
                self.server.authored_edl.write_bytes(HOME_EDIT)
            return self.status(204)
        return super().dispatch()


def verify_saved(device, account, identities, digests, *, saved_index, sibling_index=2):
    folder = DOWNLOAD["local_download_folder"](device)
    records = json.loads((folder / "index.json").read_text())
    records = {record["itemID"]: record for record in records if record.get("accountID") == account}
    if set(records) != {identities[saved_index], identities[sibling_index]}:
        raise RuntimeError("Only the scenario's exact two Episodes must be saved for this viewer.")
    for index in (saved_index, sibling_index):
        identifier = identities[index]
        record = records[identifier]
        if record["mediaSourceID"] != identifier or record["mediaType"] != "Episode":
            raise RuntimeError("A saved episode did not retain its exact Original authority.")
        if hashlib.sha256((folder / record["fileName"]).read_bytes()).hexdigest() != digests[index]:
            raise RuntimeError("The saved file does not equal its exact stock Original.")


def signed_flow(options, admin, user, owner, password, identities, captions, digests, edit, marker=None, secondary=None,
                home_resume=None, home_next=None):
    handler = HomeActivityRelay if options.home_activity else EpisodeRelay
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as relay:
        relay.stock_port = urlsplit(admin.address).port
        relay.lock = Lock()
        relay.release_stop = Event()
        relay.hold_edl = Event()
        saved_index = 1 if options.next_up or options.manual or options.credits else 0
        sibling_index = 1 if options.home_activity else 0 if options.manual or options.credits else 2
        relay.edl_item = identities[saved_index]
        relay.stop_item = identities[0] if options.next_up or options.manual or options.credits else None
        relay.credits = options.credits
        relay.offline_secondary = options.offline_secondary
        relay.offline = False
        relay.authored_edl = edit
        relay.control_key = secrets.token_urlsafe(24)
        relay.device = options.device
        relay.receipt = {"transport": []}
        relay.release_edl = Event()
        if options.home_activity:
            relay.edl_source = relay.edl_item
            relay.home_next = home_next
            relay.receipt["homeActivities"] = [home_resume]
        if options.offline_secondary:
            sibling = identities[sibling_index]
            legacy_index = secondary[sibling]["spa"]["index"]
            relay.legacy_sidecar = f"/Videos/{sibling}/{sibling}/Subtitles/{legacy_index}/Stream.js"
            relay.receipt.update(connectivity=[], blockedPlayback=[], stockCaptions=secondary)
        address = f"http://127.0.0.1:{relay.server_port}"
        relay.download_account = f"jellyfin|{address}|{owner}"
        environment = {f"MOONFIN_EDITION_{key}": value for key, value in {
            "URL": address, "USER": user, "PASSWORD": password, "OWNER": owner,
            "ITEM": identities[0], "TITLE": TITLES[0], "LOCAL_TEXT": str(captions[saved_index]["Index"]),
            "LOCAL_TEXT_TITLE": captions[saved_index]["DisplayTitle"], "LOCAL_KEY": relay.control_key,
            "NEXT_EPISODE": identities[1], "NEXT_TITLE": TITLES[1],
            "SAVED_LATER": identities[2], "SAVED_LATER_TITLE": TITLES[2],
        }.items()}
        if options.next_up or options.manual or options.credits:
            environment["MOONFIN_EDITION_DOWNLOADED_ITEM"] = identities[saved_index]
        if options.manual or options.credits or options.home_activity:
            environment["MOONFIN_EDITION_SAVED_SIBLING"] = identities[sibling_index]
        if options.home_activity:
            environment["MOONFIN_EDITION_HOME_ACTIVITY"] = "1"
        if options.credits:
            environment["MOONFIN_EDITION_CREDITS"] = json.dumps({
                "end": marker["EndTicks"], "duration": ORIGINAL_LENGTH * 10_000_000,
                "predecessorCaption": captions[0]["DisplayTitle"],
            })
        if options.offline_secondary:
            environment["MOONFIN_EDITION_OFFLINE_SECONDARY"] = json.dumps(secondary)
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        try:
            xctestrun = options.xctestrun.resolve()
            DOWNLOAD["run_hosted_test"](options.device, xctestrun, options.seed_result.resolve(), environment, SEED)
            verify_saved(options.device, relay.download_account, identities, digests, saved_index=saved_index, sibling_index=sibling_index)
            runner = os.environ | {f"TEST_RUNNER_{key}": value for key, value in environment.items()}
            if options.home_activity:
                selector = HOME_SCREEN
            elif options.offline_secondary:
                selector = OFFLINE_SECONDARY_SCREEN
            elif options.credits:
                selector = CREDITS_SCREEN
            else:
                selector = MANUAL_SCREEN if options.manual else NEXT_UP_SCREEN if options.next_up else SCREEN
            RUN("xcodebuild", "test-without-building", "-xctestrun", str(xctestrun), "-destination", f"id={options.device}",
                "-parallel-testing-enabled", "NO", f"-only-testing:{selector}",
                "-resultBundlePath", str(options.result.resolve()),
                environment=runner)
            verify_saved(options.device, relay.download_account, identities, digests, saved_index=saved_index, sibling_index=sibling_index)
        finally:
            relay.release_stop.set()
            relay.release_edl.set()
            relay.shutdown()
            thread.join()
            receipt = {"episodes": identities, "originalSHA256": digests,
                       "siblingCaptionIndex": captions[0]["Index"], **relay.receipt}
            if marker is not None:
                receipt["credits"] = marker
            options.receipt.write_text(json.dumps(receipt, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--edl-plugin", required=True, type=Path)
    parser.add_argument("--device")
    parser.add_argument("--xctestrun", type=Path)
    parser.add_argument("--seed-result", type=Path)
    parser.add_argument("--result", type=Path)
    parser.add_argument("--receipt", type=Path)
    parser.add_argument("--probe", action="store_true", help="Verify the exact stock contract without Xcode or a simulator")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--next-up", action="store_true", help="Start online and resolve the immediate saved terminal successor")
    modes.add_argument("--manual", action="store_true", help="Resolve an exact saved episode during manual queue transport")
    modes.add_argument("--home-activity", action="store_true", help="Resolve exact saved Originals from stock iPhone Home activity")
    modes.add_argument("--offline-secondary", action="store_true", help="Verify exact secondary choice across a stock saved Original")
    modes.add_argument("--credits", action="store_true", help="Resolve the immediate saved Original from early Credits Next Up")
    parser.add_argument("--chapter-segments", type=Path, help="Official Chapter Segments Provider 5 archive for early Credits")
    options = parser.parse_args()
    if options.credits != (options.chapter_segments is not None):
        parser.error("The Credits workflow requires the Chapter Segments archive.")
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
        if options.credits:
            assert hashlib.sha256(options.chapter_segments.read_bytes()).hexdigest() == SEGMENTS["CHAPTER_SHA256"]
            directory = config / "plugins" / "chapter-segments"
            directory.mkdir()
            with SEGMENTS["ZipFile"](options.chapter_segments) as archive:
                for name in ("Jellyfin.Plugin.ChapterSegments.dll", "meta.json"):
                    (directory / name).write_bytes(archive.read(name))
        clips, edit = author(media, next_up=options.next_up, manual=options.manual, credits=options.credits,
                             offline_secondary=options.offline_secondary, home_activity=options.home_activity)
        label = ("iphone-home-activity-original" if options.home_activity else "iphone-offline-secondary" if options.offline_secondary else "iphone-credits-local-original" if options.credits else "iphone-episode-manual-original" if options.manual
                 else "iphone-local-first-next-up" if options.next_up else "iphone-local-first-episode")
        container = RUN("docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
                        "--label", f"org.moonfin.fixture={label}",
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
            identities, captions, digests, secondary = exact_catalog(
                admin, viewer, owner, clips, next_up=options.next_up, manual=options.manual, credits=options.credits,
                offline_secondary=options.offline_secondary, home_activity=options.home_activity)
            home_resume = exact_home_activity(viewer, owner, identities, next_up=False) if options.home_activity else None

            def home_next():
                return exact_home_activity(viewer, owner, identities, next_up=True)

            if options.home_activity and options.probe:
                print(json.dumps([home_resume, home_next()], indent=2), flush=True)
            marker = exact_credits(admin, viewer, identities[0]) if options.credits else None
            version = viewer.request("/System/Info/Public")["Version"]
            print(f"Stock Jellyfin {version} verified three ordered canonical MP4 Originals with distinct exact bytes, "
                  "same-index sibling captions, and the expected initial exact EDL state.", flush=True)
            if not options.probe:
                signed_flow(options, admin, user, owner, password, identities, captions, digests, edit, marker, secondary,
                            home_resume=home_resume, home_next=home_next if options.home_activity else None)
        finally:
            RUN("docker", "stop", container, capture=True)


if __name__ == "__main__":
    main()
