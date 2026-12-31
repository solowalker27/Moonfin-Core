#!/usr/bin/env python3
"""Verify signed Saved Shows season selection with authorized stock Jellyfin originals."""

import argparse
import hashlib
from contextlib import contextmanager, nullcontext
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
import json
import os
import plistlib
import re
from pathlib import Path
from runpy import run_path
import secrets
import subprocess
import tempfile
from threading import Event, Lock, Thread
import time
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import Request, urlopen

NATIVE = Path(__file__).resolve().parents[1]
STOCK = run_path(NATIVE / "Integration/run-download-edition-fixture.py")
DVR = run_path(NATIVE / "Integration/run-live-jellyfin-dvr.py")
BROWSE = run_path(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py")
SEED = "MoonfinNativeTests/LiveSmartDownloadsTests/testSeedStockSavedShowsWithPlayableOriginals"
SCREEN = "MoonfinNativeUITests/DownloadsOverviewUITests/testStockSavedShowSelectsOneSeasonAndKeepsItAfterOfflineResume"
DETAILS = "MoonfinNativeUITests/DownloadsOverviewUITests/testStockSavedEpisodeDetailsAndResumeStayLocal"
IPAD_DETAILS = "MoonfinNativeUITests/DownloadsOverviewUITests/testStockJellyfinIPadSavedEpisodeDetailsReturnsToTheSameSeason"
IPAD_ACTIONS = "MoonfinNativeUITests/DownloadsOverviewUITests/testStockJellyfinIPadSavedShowActionsPlayAndRemoveOnlyTheOwnedSeason"
IPAD_NAVIGATION = "MoonfinNativeUITests/DownloadsOverviewUITests/testStockJellyfinIPadDownloadsNavigationPreservesOwnedSearchAcrossWidths"
DELETE_SEASON = "MoonfinNativeUITests/DownloadsOverviewUITests/testStockDeletesOnlyTheConfirmedOwnedSavedSeason"
EPISODE_QUEUE = "MoonfinNativeUITests/DownloadsOverviewUITests/testStockSavedEpisodeQueuesOnlyTheOwnedDownloadedSeason"
NEXT_UNWATCHED = "MoonfinNativeUITests/DownloadsOverviewUITests/testStockSavedShowPlaysNextUnwatchedThenFallsBackToFirstBookmark"
ASK_WATCHED = "MoonfinNativeUITests/DownloadsOverviewUITests/testStockJellyfinAsksAfterTheOwnedDownloadedEpisodeStopsNearItsEnd"
TIMED_WATCHED = "MoonfinNativeUITests/DownloadsOverviewUITests/testStockJellyfinTimedRemovalUsesOnlyAuthorizedManualWatchesAndProtectedSeries"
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

TIMED_EXTRA = {
    "before": (SHOW, 3, 1, "Before Policy"),
    "kept": (SHOW, 3, 2, "Retained Manually"),
    "pending": (SHOW, 3, 3, "Pending Bookmark"),
    "active": (SHOW, 3, 4, "Active Original"),
    "stale": (SHOW, 3, 5, "Stale Removal Reply"),
}


def make_media(root, *, details=False, delete_season=False):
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
        if delete_season:
            stem.with_suffix(".en.srt").write_text(f"1\n00:00:01,000 --> 00:00:50,000\nSaved caption for {name}\n")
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
            self.send_header("Content-Disposition", f'attachment; filename="{self.server.download_filename}"')
        super().end_headers()

    def exchange(self):
        target = urlsplit(self.path)
        path = target.path
        server = self.server
        if server.timed is not None and path.startswith("/fixture/timed-"):
            action = path.removeprefix("/fixture/timed-")
            if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
                return self.reply(404)
            with server.lock:
                if action == "arm" and self.command == "POST":
                    server.timed_armed = True
                elif action.startswith("release-") and self.command == "POST":
                    server.timed_gates[action.removeprefix("release-")].set()
                elif action != "state" or self.command != "GET":
                    return self.reply(405)
                events = list(server.timed_events)
                deletion_requests = server.receipt["deletionRequests"]
            lookup = {value: name for name, value in server.timed["ids"].items()}
            folder, records = downloaded_catalog(server.timed["device"])
            files = sorted(lookup[item["itemID"]] for item in records
                           if item["itemID"] in lookup and (folder / item["fileName"]).is_file())
            return self.reply(200, json.dumps(dict(files=files, events=events, remoteDeletes=deletion_requests)).encode())
        if server.timed is not None and self.command == "GET":
            parts = path.strip("/").split("/")
            auth = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            if (len(parts) == 4 and parts[:3] == ["Users", server.viewer_id, "Items"]
                    and parse_qs(target.query) == {"EnableUserData": ["true"], "EnableImages": ["false"]}
                    and auth and auth[1] in server.tokens):
                ids = server.timed["ids"]
                if parts[3] == ids["pending"]:
                    return self.reply(503)
                candidate = next((name for name in ("active", "stale") if parts[3] == ids[name]), None)
                with server.lock:
                    held = candidate and server.timed_armed
                    if held and candidate + "-held" not in server.timed_events:
                        server.timed_events.append(candidate + "-held")
                if held:
                    if not server.timed_gates[candidate].wait(45):
                        return self.reply(504)
                    try:
                        return super().exchange()
                    finally:
                        with server.lock:
                            server.timed_events.append(candidate + "-sent")
        if path == "/fixture/season-cancel-receipt":
            if (self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key
                    or self.command != "GET" or server.cancel_check is None):
                return self.reply(404)
            try:
                unchanged = server.cancel_check()
            except (OSError, RuntimeError) as error:
                print(f"Could not check the saved cancellation receipt: {type(error).__name__}", flush=True)
                unchanged = False
            with server.lock:
                return self.reply(200, json.dumps({"offline": server.offline, "unchanged": unchanged, **server.receipt}).encode())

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
            if self.command == "DELETE":
                server.receipt["deletionRequests"] += 1
            if server.offline:
                parts = path.strip("/").split("/")
                if not server.watched_item_ids.isdisjoint(parts):
                    server.receipt["episodeReads"] += 1
                    if (self.command == "GET" and len(parts) == 4 and parts[0] == "Users" and parts[2] == "Items"
                            and parse_qs(target.query) == {"EnableUserData": ["true"], "EnableImages": ["false"]}):
                        server.receipt["bookmarkReads"] += 1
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
    do_DELETE = exchange


@contextmanager
def blocked_details_provider(address, owner, watched_item_ids, cancel_check=None, *, download_filename="saved-episode.mp4",
                             timed=None):
    with ThreadingHTTPServer(("127.0.0.1", 0), OfflineDetailsRelay) as relay:
        relay.upstream = urlsplit(address)
        relay.download_filename = download_filename
        relay.viewer_id, relay.watched_item_ids = owner, set(watched_item_ids)
        relay.lock, relay.tokens = Lock(), set()
        relay.fixture_key = secrets.token_urlsafe(18)
        relay.offline = False
        relay.timed = timed
        relay.timed_armed = False
        relay.timed_gates = {name: Event() for name in ("active", "stale")}
        relay.timed_events = []
        relay.receipt = {"episodeReads": 0, "bookmarkReads": 0, "videoReads": 0, "artworkReads": 0, "deletionRequests": 0}
        endpoint = f"http://127.0.0.1:{relay.server_address[1]}"
        relay.cancel_check = (lambda: cancel_check(endpoint)) if cancel_check else None
        server = Thread(target=relay.serve_forever, daemon=True)
        server.start()
        try:
            yield endpoint, relay.fixture_key
        finally:
            for gate in relay.timed_gates.values():
                gate.set()
            relay.shutdown()
            server.join()


def downloaded_catalog(device):
    shell = STOCK["run"]
    app = Path(shell("xcrun", "simctl", "get_app_container", device, "org.moonfin.native", "data", capture=True))
    folder = app / "Library/Application Support/MoonfinDownloads"
    return folder, json.loads((folder / "index.json").read_text())


def local_files(folder, record):
    movie = record["fileName"]
    if Path(movie).name != movie:
        raise RuntimeError("A saved fixture filename must remain inside Downloads")
    paths = [folder / movie]
    paths += [folder / f"{movie}.caption-{caption['id']}.js" for caption in record.get("offlineCaptions", [])]
    if len(paths) != 2:
        raise RuntimeError("Every stock deletion fixture file must have its exact saved caption")
    # The XCTest runner can relocate the application's data container between test invocations.
    return {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in paths}


def snapshot_deletion(device, endpoint, owner_id, foreign_id, episode_ids):
    folder, records = downloaded_catalog(device)
    owner = f"jellyfin|{endpoint}|{owner_id}"
    foreign = f"jellyfin|{endpoint}|{foreign_id}"
    expected = {(foreign if name == "foreign" else owner, identifier) for name, identifier in episode_ids.items()}
    indexed = {(item["accountID"], item["itemID"]): item for item in records}
    if len(records) != len(expected) or set(indexed) != expected:
        raise RuntimeError("The fixture must contain only the exact scoped Originals")
    return {identity: local_files(folder, record) for identity, record in indexed.items()}


def verify_deletion(device, endpoint, owner_id, episode_ids, before,
                    retained_positions=range(240_000_001, 600_000_000)):
    folder, records = downloaded_catalog(device)
    owner = f"jellyfin|{endpoint}|{owner_id}"
    targets = {(owner, episode_ids[key]) for key in ("secondStart", "secondResume")}
    after = {(item["accountID"], item["itemID"]): item for item in records}
    if len(records) != len(after) or set(after) != set(before) - targets:
        raise RuntimeError("Only the exact selected season's owned local records may be removed")
    missing = [name for identity in targets for name in before[identity] if (folder / name).exists()]
    if missing:
        raise RuntimeError("The removed Originals and their caption sidecars must both be absent")
    for identity, record in after.items():
        if local_files(folder, record) != before[identity]:
            raise RuntimeError("An unselected viewer or season's Original or caption changed")
    resumed = after[(owner, episode_ids["first"])]
    if resumed.get("positionTicks", 0) not in retained_positions or resumed.get("bookmarkCompleted"):
        raise RuntimeError("The retained Season 1 file must have its expected offline bookmark")
    print("Removed two owned selected-season Originals and two sidecars. Preserved four other Originals, captions, and offline Resume.",
          flush=True)


def prepare_timed_stock(device, viewer, owner_id, episode_ids, now):
    watch_ages = {"special": 8, "first": 2, "secondStart": 0.1, "secondResume": 9,
                  "solo": 9, "before": 13, "kept": 9, "pending": 9, "active": 0.1, "stale": 0.1}
    watched = {}
    for key, days in watch_ages.items():
        item = episode_ids[key]
        date = now - timedelta(days=days)
        viewer.request("/UserPlayedItems/" + item + "?" + urlencode({"DatePlayed": date.isoformat()}), "POST")
        confirmed = viewer.request(f"/Users/{owner_id}/Items/{item}")["UserData"]
        assert confirmed["Played"] is True, key
        timestamp = re.sub(r"(\.\d{6})\d+(?=Z$)", r"\1", confirmed["LastPlayedDate"])
        stored = datetime.fromisoformat(timestamp.replace("Z", "+00:00"))
        assert abs((stored - date).total_seconds()) < 1, key
        watched[key] = confirmed["LastPlayedDate"]
    folder, records = downloaded_catalog(device)
    seed_policy = folder / "timed-watched-fixture-preferences.json"
    preferences = folder.parents[1] / "Preferences/org.moonfin.native.plist"
    owner = next(record["accountID"] for record in records if record["itemID"] == episode_ids["special"])
    policy_bytes = seed_policy.read_bytes()
    saved_policy = json.loads(policy_bytes)[owner]
    assert saved_policy["mode"] == 168 and saved_policy["keptSeries"]
    # The fixture owns this device. Stop its defaults process by shutting it down so
    # the application starts with this dated policy instead of cached test defaults.
    run = STOCK["run"]
    run("xcrun", "simctl", "shutdown", device)
    pending = episode_ids["pending"]
    for item in records:
        # The synthetic originals were genuinely downloaded by the hosted seed.
        # Backdate only this disposable index to model an old download.
        item["downloadedAt"] = (now - timedelta(days=20)).timestamp() - 978307200
        if item["itemID"] == pending:
            item["bookmarkPendingSync"] = True
            item["positionTicks"] = 15_000_000
    (folder / "index.json").write_text(json.dumps(records), encoding="utf-8")
    values = plistlib.loads(preferences.read_bytes()) if preferences.exists() else {}
    values["downloads.askBeforeRemovingWatched"] = policy_bytes
    preferences.write_bytes(plistlib.dumps(values))
    assert plistlib.loads(preferences.read_bytes())["downloads.askBeforeRemovingWatched"] == policy_bytes
    seed_policy.unlink()
    run("xcrun", "simctl", "bootstatus", device, "-b")
    run("simslim", "verify", device, "--profile", str(NATIVE / "Integration/simslim-test-profile.json"))
    return watched


def verify_timed_stock(device, endpoint, fixture_key, owner_id, foreign_id, episode_ids, before, watched, version):
    folder, records = downloaded_catalog(device)
    owner = f"jellyfin|{endpoint}|{owner_id}"
    peer = f"jellyfin|{endpoint}|{foreign_id}"
    expect_removed = {(owner, episode_ids[key]) for key in ("special", "first", "secondStart")}
    kept = {(item["accountID"], item["itemID"]): item for item in records}
    removed = set(before) - kept.keys()
    assert expect_removed <= removed <= expect_removed | {(owner, episode_ids["active"])}
    assert (peer, episode_ids["foreign"]) in kept and (owner, episode_ids["stale"]) in kept
    assert all(not (folder / name).exists() for identity in removed for name in before[identity])
    assert all(local_files(folder, item) == before[identity] for identity, item in kept.items())
    assert kept[(owner, episode_ids["kept"])]["kept"] is True
    assert kept[(owner, episode_ids["pending"])]["bookmarkPendingSync"] is True
    request = Request(endpoint + "/fixture/timed-state", headers={"X-Moonfin-Fixture-Key": fixture_key})
    with urlopen(request, timeout=10) as result:
        relay = json.load(result)
    assert relay["remoteDeletes"] == 0
    return {"version": version, "watched": watched, "checks": relay,
            "deleted": {key: before[(owner, identifier)] for key, identifier in episode_ids.items()
                        if (owner, identifier) in removed},
            "retained": {key: before[identity] for key, identifier in episode_ids.items()
                         if (identity := (peer if key == "foreign" else owner, identifier)) in kept}}


def verify_watched_prompt(device, endpoint, fixture_key, owner_id, foreign_id, episode_ids, before):
    folder, records = downloaded_catalog(device)
    owner = f"jellyfin|{endpoint}|{owner_id}"
    foreign = f"jellyfin|{endpoint}|{foreign_id}"
    deleted = (owner, episode_ids["special"])
    current = {(item["accountID"], item["itemID"]): item for item in records}
    assert len(records) == len(current) and set(current) == set(before) - {deleted}
    assert not any((folder / path).exists() for path in before[deleted])
    for identity, item in current.items():
        assert local_files(folder, item) == before[identity]
    assert current[(owner, episode_ids["secondStart"])]["kept"] is True
    assert current[(owner, episode_ids["secondResume"])]["automaticallyDownloaded"] is True
    assert current[(owner, episode_ids["secondResume"])]["automaticKind"] == "followedSeries"
    assert current[(owner, episode_ids["solo"])].get("kept") is not True
    assert current[(owner, episode_ids["first"])].get("kept") is not True
    assert current[(foreign, episode_ids["foreign"])].get("kept") is not True
    request = Request(endpoint + "/fixture/details-receipt", headers={"X-Moonfin-Fixture-Key": fixture_key})
    with urlopen(request, timeout=10) as response:
        relay = json.load(response)
    assert relay["offline"] and relay["deletionRequests"] == relay["videoReads"] == 0
    return {"deleted": {"item": deleted[1], "files": before[deleted]},
            "retained": [{"item": item["itemID"], "source": item.get("mediaSourceID"), "peer": account == foreign,
                          "kept": item.get("kept", False), "files": before[(account, identifier)]}
                         for (account, identifier), item in current.items()],
            "relay": relay}


def verify_played_originals(device, endpoint, owner_id, foreign_id, episode_ids, media_folder, expected_positions):
    folder, records = downloaded_catalog(device)
    owner = f"jellyfin|{endpoint}|{owner_id}"
    foreign = f"jellyfin|{endpoint}|{foreign_id}"
    indexed = {(item["accountID"], item["itemID"]): item for item in records}
    expected = {(foreign if name == "foreign" else owner, identifier) for name, identifier in episode_ids.items()}
    if len(records) != len(expected) or set(indexed) != expected:
        raise RuntimeError("Playback must retain exactly the six saved fixture records")
    hashes = {}
    for key, identifier in episode_ids.items():
        show, season, number, _ = EPISODES[key]
        season_folder = "Specials" if season == 0 else f"Season {season:02d}"
        original = media_folder / f"{show} (2025)" / season_folder / f"{show} S{season:02d}E{number:02d}.mp4"
        item = indexed[(foreign if key == "foreign" else owner, identifier)]
        local = folder / Path(item["fileName"]).name
        hashes[key] = hashlib.sha256(local.read_bytes()).digest()
        if hashes[key] != hashlib.sha256(original.read_bytes()).digest():
            raise RuntimeError("The saved file must still match the exact stock Original")
        position = item.get("positionTicks", 0)
        if item.get("bookmarkCompleted") or position not in expected_positions.get(key, (0,)):
            raise RuntimeError(f"Unexpected offline bookmark outcome for the fixture's {key} record")
    if hashes["secondStart"] == hashes["secondResume"]:
        raise RuntimeError("The two played local files must be distinct stock Originals")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    parser.add_argument("--xctestrun", required=True, type=Path)
    parser.add_argument("--seed-result", required=True, type=Path)
    parser.add_argument("--result", required=True, type=Path)
    variants = parser.add_mutually_exclusive_group()
    variants.add_argument("--details", action="store_true", help="Verify local episode Details with the stock backend gated")
    variants.add_argument("--ipad-details", action="store_true", help="Verify iPad local episode Details and exact Season return")
    variants.add_argument("--ipad-actions", action="store_true", help="Verify iPad local Play Next and exact Season deletion")
    variants.add_argument("--ipad-navigation", action="store_true", help="Verify the adaptive owned iPad Downloads navigation pane.")
    variants.add_argument("--delete-season", action="store_true", help="Verify deletion of the exact owned local season")
    variants.add_argument("--episode-queue", action="store_true", help="Verify playback and continuation from the exact owned local season")
    variants.add_argument("--next-unwatched", action="store_true", help="Verify the exact saved show shortcut and bookmark fallback")
    variants.add_argument("--ask-watched", action="store_true", help="Verify the owned offline completion prompt on iPhone")
    variants.add_argument("--timed-watched", action="store_true", help="Verify timing and protections for watched manual files")
    parser.add_argument("--receipt", type=Path, help="Save the stock and local file verification receipt")
    options = parser.parse_args()
    if options.timed_watched:
        EPISODES.update(TIMED_EXTRA)
    now = datetime.now(timezone.utc).replace(microsecond=0)
    with tempfile.TemporaryDirectory(prefix="moonfin-saved-show-stock-") as work:
        root = Path(work)
        compare_playback = options.episode_queue or options.next_unwatched or options.ipad_actions
        local_details = options.details or options.ipad_details or options.ipad_navigation
        deletes_season = options.delete_season or options.ipad_actions
        make_media(root, details=local_details or compare_playback or options.ask_watched,
                   delete_season=deletes_season or options.ask_watched or options.timed_watched)
        labels = (["--label", "org.moonfin.fixture=iphone-timed-downloads"] if options.timed_watched
                  else ["--label", "org.moonfin.fixture=iphone-finished-download-ask"] if options.ask_watched else [])
        for name in ("config", "cache"):
            (root / name).mkdir()
        run = STOCK["run"]
        container = run("docker", "run", "--detach", "--rm", *labels, "--publish", "127.0.0.1::8096",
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
            if options.ask_watched:
                configuration["MaxResumePct"] = 99
            admin.request("/System/Configuration", "POST", configuration)
            username, foreign = "saved-show-viewer", "saved-show-other"
            viewer, owner_id, password = STOCK["ordinary_downloader"](admin, username)
            _, foreign_id, foreign_password = STOCK["ordinary_downloader"](admin, foreign)
            series, episode_ids = catalog(admin, viewer, owner_id)
            version = viewer.request("/System/Info/Public")["Version"]
            print(f"Stock Jellyfin {version} supplied two exact saved shows and {len(episode_ids)} episode identities for two ordinary viewers.",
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
            before = None

            def check_cancel(endpoint):
                if before is None:
                    return False
                after = snapshot_deletion(options.device, endpoint, owner_id, foreign_id, episode_ids)
                unchanged = after == before
                if unchanged:
                    print("Cancel preserved all six owned/retained fixture records and their 12 files byte-for-byte.", flush=True)
                    if options.ipad_actions:
                        positions = {"special": (180_000_000,), "first": (320_000_000,),
                                     "secondStart": range(1, 240_000_000)}
                        verify_played_originals(options.device, endpoint, owner_id, foreign_id, episode_ids,
                                                root / "media", positions)
                        print("Only the exact first unstarted stock Original advanced its local bookmark.", flush=True)
                else:
                    mismatches = sum(files != before.get(identity) for identity, files in after.items())
                    print(f"The cancellation receipt found {mismatches} differing file sets.", flush=True)
                return unchanged

            offline = local_details or deletes_season or compare_playback or options.ask_watched
            cancel_check = check_cancel if deletes_season else None
            watched_items = ([*series.values(), *episode_ids.values()]
                             if compare_playback or options.ipad_details or options.ipad_navigation or options.ask_watched else [episode_ids["secondResume"]])
            timed = {"device": options.device, "ids": episode_ids} if options.timed_watched else None
            provider = (blocked_details_provider(address, owner_id, watched_items, cancel_check=cancel_check, timed=timed)
                        if offline or timed else nullcontext((address, "")))
            with provider as (endpoint, fixture_key):
                shared["MOONFIN_SAVED_SHOW_URL"] = seed["MOONFIN_SAVED_SHOW_URL"] = endpoint
                if options.details:
                    shared["MOONFIN_SAVED_SHOW_DETAILS_KEY"] = fixture_key
                if options.ipad_details:
                    shared["MOONFIN_SAVED_SHOW_IPAD_DETAILS_KEY"] = fixture_key
                    print(f"Owned iPad Details fixture container {container}, stock port {urlsplit(address).port}, "
                          f"relay port {urlsplit(endpoint).port}.", flush=True)
                if options.ipad_navigation:
                    shared["MOONFIN_SAVED_SHOW_IPAD_NAVIGATION_KEY"] = fixture_key
                    print(f"Owned iPad Downloads navigation fixture container {container}, stock port {urlsplit(address).port}, "
                          f"relay port {urlsplit(endpoint).port}.", flush=True)
                if deletes_season:
                    seed["MOONFIN_SAVED_SHOW_DELETION_KEY"] = fixture_key
                if options.ask_watched:
                    shared["MOONFIN_SAVED_SHOW_ASK_KEY"] = seed["MOONFIN_SAVED_SHOW_ASK_KEY"] = fixture_key
                if options.delete_season:
                    shared["MOONFIN_SAVED_SHOW_DELETION_KEY"] = fixture_key
                if options.ipad_actions:
                    shared["MOONFIN_SAVED_SHOW_IPAD_ACTIONS_KEY"] = seed["MOONFIN_SAVED_SHOW_UNWATCHED_KEY"] = fixture_key
                    print(f"Owned iPad actions fixture container {container}, stock port {urlsplit(address).port}, "
                          f"relay port {urlsplit(endpoint).port}.", flush=True)
                if options.timed_watched:
                    shared["MOONFIN_SAVED_SHOW_TIMED_KEY"] = seed["MOONFIN_SAVED_SHOW_TIMED_KEY"] = fixture_key
                    seed["MOONFIN_SAVED_SHOW_TIMED_ENABLED"] = (now - timedelta(days=12)).isoformat()
                if options.episode_queue:
                    shared["MOONFIN_SAVED_SHOW_QUEUE_KEY"] = seed["MOONFIN_SAVED_SHOW_QUEUE_KEY"] = fixture_key
                if options.next_unwatched:
                    shared["MOONFIN_SAVED_SHOW_UNWATCHED_KEY"] = seed["MOONFIN_SAVED_SHOW_UNWATCHED_KEY"] = fixture_key
                STOCK["run_hosted_test"](options.device, options.xctestrun.resolve(), options.seed_result.resolve(), seed, SEED)
                if options.timed_watched:
                    watched = prepare_timed_stock(options.device, viewer, owner_id, episode_ids, now)
                if deletes_season or options.ask_watched or options.timed_watched:
                    before = snapshot_deletion(options.device, endpoint, owner_id, foreign_id, episode_ids)
                environment = os.environ | {"TEST_RUNNER_" + key: value for key, value in shared.items()}
                test = (TIMED_WATCHED if options.timed_watched else ASK_WATCHED if options.ask_watched
                        else NEXT_UNWATCHED if options.next_unwatched
                        else EPISODE_QUEUE if options.episode_queue
                        else DELETE_SEASON if options.delete_season
                        else IPAD_ACTIONS if options.ipad_actions else IPAD_DETAILS if options.ipad_details
                        else IPAD_NAVIGATION if options.ipad_navigation else DETAILS if options.details else SCREEN)
                try:
                    run("xcodebuild", "test-without-building", "-xctestrun", str(options.xctestrun.resolve()),
                        "-destination", f"id={options.device}", "-parallel-testing-enabled", "NO",
                        f"-only-testing:{test}", "-resultBundlePath", str(options.result.resolve()), environment=environment)
                except subprocess.CalledProcessError:
                    if options.timed_watched:
                        request = Request(endpoint + "/fixture/timed-state", headers={"X-Moonfin-Fixture-Key": fixture_key})
                        with urlopen(request, timeout=10) as result:
                            print(json.dumps(json.load(result), sort_keys=True), flush=True)
                    raise
                if options.ipad_navigation:
                    verify_played_originals(options.device, endpoint, owner_id, foreign_id, episode_ids,
                                            root / "media", {"secondResume": (240_000_000,)})
                    request = Request(endpoint + "/fixture/details-receipt", headers={"X-Moonfin-Fixture-Key": fixture_key})
                    with urlopen(request, timeout=10) as result:
                        observed = json.load(result)
                    assert observed["offline"] and observed["episodeReads"] == observed["bookmarkReads"]
                    assert observed["videoReads"] == observed["artworkReads"] == observed["deletionRequests"] == 0
                    receipt = dict(version=version, stockOriginalsAndBookmarksUnchanged=True,
                                   fixtureContainer=container, fixtureStockPort=urlsplit(address).port,
                                   fixtureRelayPort=urlsplit(endpoint).port, **observed)
                    if options.receipt:
                        options.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
                    print("Owned and peer stock Originals and their exact bookmarks stayed unchanged.", flush=True)
                if options.timed_watched:
                    receipt = verify_timed_stock(options.device, endpoint, fixture_key, owner_id, foreign_id, episode_ids,
                                                 before, watched, version)
                    if options.receipt:
                        options.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
                    print("Stock timestamps cleared only expired manual files. Protected and stale Originals/captions kept their hashes.", flush=True)
                if options.ask_watched:
                    receipt = verify_watched_prompt(options.device, endpoint, fixture_key, owner_id, foreign_id, episode_ids, before)
                    receipt["version"] = version
                    if options.receipt:
                        options.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
                    print("Only the exact selected Original and its caption were removed. Keep, Not Now, the automatic file and the peer were preserved.", flush=True)
                if options.ipad_actions:
                    verify_deletion(options.device, endpoint, owner_id, episode_ids, before, retained_positions=(320_000_000,))
                elif options.delete_season:
                    verify_deletion(options.device, endpoint, owner_id, episode_ids, before)
                if options.episode_queue:
                    positions = {"secondStart": range(240_000_001, 600_000_000), "secondResume": range(1, 240_000_000)}
                    verify_played_originals(options.device, endpoint, owner_id, foreign_id, episode_ids, root / "media", positions)
                    print("Both owned same-season Originals played and advanced their own offline bookmarks. All six files still match stock bytes.",
                          flush=True)
                if options.next_unwatched:
                    positions = {"special": range(180_000_001, 600_000_000), "first": (320_000_000,),
                                 "secondStart": range(1, 180_000_000), "secondResume": range(1, 180_000_000)}
                    verify_played_originals(options.device, endpoint, owner_id, foreign_id, episode_ids, root / "media", positions)
                    print("Both unstarted Originals and the first episode's fallback bookmark advanced locally. Other bookmarks and all six stock Originals were preserved.",
                          flush=True)
        finally:
            run("docker", "stop", container, capture=True)


if __name__ == "__main__":
    main()
