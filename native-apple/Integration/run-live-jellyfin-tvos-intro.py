#!/usr/bin/env python3
"""Verify Apple TV Intro and Credits markers with the stock Jellyfin Chapter Segments and EDL providers."""

import argparse
from contextlib import closing, contextmanager
from hashlib import sha256
from http.client import HTTPConnection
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
NEXT_TITLE = "Evening Watch"
LONG_NEXT_TITLE = ("Evening Watch: The Lighthouse Keeper Returns Across "
                   "the Northern Passage Before Morning")
MARKER_START = 40_000_000
MEDIA_END = 650_000_000
COUNTDOWN_CUT = (18, 26)
REPLACEMENT_CUT = (14, 17)
REPLACEMENT_INTRO_END = 16
TYPED_MARKER_EDIT = (19, 21)
TYPED_MARKERS = {"Recap": (4, 19), "Commercial": (19, 31), "Preview": (33, 55)}
SUCCESSOR_PREVIEW = (4, 18)
MANUAL_SEEK_EDIT = (15, 18)
MANUAL_SEEK_INTRO = (12, 34)
MANUAL_SEEK_OUTRO = (41, 50)


def edl_rows(edl_start, extra_cut):
    opening = f"0 {edl_start} 0"
    return [opening, f"{extra_cut[0]} {extra_cut[1]} 0"] if extra_cut else [opening]


def write_marker_chapters(path, chapters):
    rows = [f"[CHAPTER]\nTIMEBASE=1/1000\nSTART={start * 1000}\nEND={end * 1000}\ntitle={title}"
            for title, start, end in chapters]
    path.write_text(";FFMETADATA1\n" + "\n".join(rows) + "\n")


def media(folder, credits, terminal, has_next, extra_cut=None, adjacent_markers=False, next_title=NEXT_TITLE,
          pause_description=False, successor_edl_start=None, typed_markers=False, seek_markers=False):
    show = folder / "shows" / SERIES
    season = show / "Season 01"
    (season / "edl").mkdir(parents=True)
    stem = season / f"{SERIES} S01E01"
    (show / "tvshow.nfo").write_text(f"<tvshow><title>{SERIES}</title><year>2026</year></tvshow>\n")
    overview = "<plot>A quiet night at Anchor House.</plot>" if pause_description else ""
    stem.with_suffix(".nfo").write_text(
        f"<episodedetails><title>{TITLE}</title><season>1</season><episode>1</episode>{overview}</episodedetails>\n")
    edl_start = 56 if terminal else 6
    (season / "edl" / f"{stem.name}.edl").write_text("\n".join(edl_rows(edl_start, extra_cut)) + "\n")
    chapters = folder / "chapters.txt"
    marker_title = "Credits" if credits else "Intro"
    marker_end = 65000 if terminal else 36000
    tail = "" if terminal else """[CHAPTER]
TIMEBASE=1/1000
START=36000
END=65000
title=Main Episode
"""
    if adjacent_markers:
        marker_end = REPLACEMENT_INTRO_END * 1000
        tail = f"""[CHAPTER]
TIMEBASE=1/1000
START={marker_end}
END=36000
title=Credits
""" + tail
    chapters.write_text(f""";FFMETADATA1
[CHAPTER]
TIMEBASE=1/1000
START=0
END=4000
title=Cold Open
[CHAPTER]
TIMEBASE=1/1000
START=4000
END={marker_end}
title={marker_title}
{tail}""")
    if seek_markers:
        intro_start, intro_end = MANUAL_SEEK_INTRO
        outro_start, outro_end = MANUAL_SEEK_OUTRO
        write_marker_chapters(chapters, [("Cold Open", 0, intro_start), ("Intro", intro_start, intro_end),
                                        ("Story", intro_end, outro_start), ("Credits", outro_start, outro_end),
                                        ("Final Scene", outro_end, 65)])
    if typed_markers:
        authored = [(title, *times) for title, times in TYPED_MARKERS.items()]
        write_marker_chapters(chapters, [("Cold Open", 0, 4), *authored[:2], ("Story", 31, 33),
                                        authored[2], ("Final Scene", 55, 65)])
    RUN("ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi",
        "-i", "testsrc2=size=320x180:rate=24:duration=65", "-f", "lavfi", "-i", "sine=frequency=477:duration=65",
        "-f", "ffmetadata", "-i", str(chapters), "-map_chapters", "2", "-c:v", "libx264", "-preset", "ultrafast",
        "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart", str(stem.with_suffix(".mp4")))
    chapters.unlink()
    if has_next:
        next_stem = season / f"{SERIES} S01E02"
        next_stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{next_title}</title><season>1</season><episode>2</episode></episodedetails>\n")
        layout = []
        if typed_markers:
            start, end = SUCCESSOR_PREVIEW
            write_marker_chapters(chapters, [("Cold Open", 0, start), ("Preview", start, end), ("Story", end, 65)])
            layout = ["-f", "ffmetadata", "-i", str(chapters), "-map_chapters", "2"]
        RUN("ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi",
            "-i", "color=blue:size=320x180:rate=24:duration=65", "-f", "lavfi",
            "-i", "sine=frequency=625:duration=65", *layout, "-c:v", "libx264", "-preset", "ultrafast",
            "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart", str(next_stem.with_suffix(".mp4")))
        if typed_markers:
            chapters.unlink()
        if successor_edl_start is not None:
            (season / "edl" / f"{next_stem.name}.edl").write_text(f"0 {successor_edl_start} 0\n")


def prepare(address, credits, terminal, has_next, holds_stop, extra_cut=None, adjacent_markers=False,
            next_title=NEXT_TITLE, typed_markers=False, seek_markers=False):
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
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Episode", "Fields": "MediaSources,Chapters"})
    required = {TITLE, next_title} if has_next else {TITLE}
    for _ in range(45):
        episodes = {item["Name"]: item for item in viewer.request(f"/Users/{viewer_id}/Items?{query}")["Items"]}
        if required <= episodes.keys() and episodes[TITLE].get("Chapters"):
            episode = episodes[TITLE]
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the exact episode and authored chapters.")
    episode_id = episode["Id"]
    source = episode["MediaSources"][0]["Id"]
    edl_start = 56 if terminal else 6
    actual_edl = viewer.request(f"/Plugins/Edl/ByItem/{episode_id}?" + urlencode({"mediaSourceId": source}))
    if actual_edl.decode().splitlines() != edl_rows(edl_start, extra_cut):
        raise RuntimeError("The real EDL plugin did not publish the authored cuts on the exact episode.")
    task = next((entry for entry in admin.request("/ScheduledTasks") if entry["Name"] == "Media Segment Scan"), None)
    if not task:
        raise RuntimeError("Stock Jellyfin did not expose its Media Segment Scan task.")
    admin.request(f"/ScheduledTasks/Running/{task['Id']}", "POST")
    marker_type = "Outro" if credits else "Intro"
    marker_start = MARKER_START
    marker_end = MEDIA_END if terminal else 360_000_000
    if seek_markers:
        marker_type = "Intro"
        marker_start, marker_end = (value * 10_000_000 for value in MANUAL_SEEK_INTRO)
    if typed_markers:
        marker_type = "Recap"
        marker_end = TYPED_MARKERS[marker_type][1] * 10_000_000
    if adjacent_markers:
        marker_end = REPLACEMENT_INTRO_END * 10_000_000
    successor = episodes.get(next_title)
    def exact_segment(items, kind, times, item):
        return any(segment.get("ItemId") == item and segment["Type"] == kind
                   and tuple(segment[key] for key in ("StartTicks", "EndTicks"))
                   == tuple(second * 10_000_000 for second in times) for segment in items)

    if typed_markers:
        successor_id = successor["Id"]
    for _ in range(45):
        segments = viewer.request(f"/MediaSegments/{episode_id}")["Items"]
        marker = next((segment for segment in segments if segment["Type"] == marker_type), None)
        following = next((segment for segment in segments if segment["Type"] == "Outro"), None)
        if marker and (not adjacent_markers or following):
            if seek_markers and not exact_segment(segments, "Outro", MANUAL_SEEK_OUTRO, episode_id):
                time.sleep(1)
                continue
            if not typed_markers:
                break
            successor_segments = viewer.request(f"/MediaSegments/{successor_id}")["Items"]
            if all(exact_segment(segments, kind, times, episode_id) for kind, times in TYPED_MARKERS.items()) \
                    and exact_segment(successor_segments, "Preview", SUCCESSOR_PREVIEW, successor_id):
                break
        time.sleep(1)
    else:
        raise RuntimeError(f"The Chapter Segments Provider did not publish {marker_type}: {episode['Chapters']}")
    if (marker["StartTicks"], marker["EndTicks"]) != (marker_start, marker_end):
        raise RuntimeError(f"The official provider did not preserve the {marker_type} chapter's original range.")
    if adjacent_markers and (following["StartTicks"], following["EndTicks"]) != (marker_end, 360_000_000):
        raise RuntimeError("The official provider did not publish the exact adjacent Credits range.")
    stock = {
        "version": version, "series": episode["SeriesId"], "season": episode["SeasonId"], "episode": episode_id,
        "source": source, "introStart": marker_start, "introEnd": marker_end, "edlStart": edl_start * 10_000_000,
        "markerType": marker_type, "runtime": MEDIA_END, "next": successor["Id"] if successor else None,
        "nextSource": successor["MediaSources"][0]["Id"] if successor else None,
        "nextTitle": successor["Name"] if successor else None, "holdsEpisodeStop": holds_stop,
    }
    if seek_markers:
        stock["typedMarkers"] = segments
        stock["markerEditEnd"] = MANUAL_SEEK_EDIT[1] * 10_000_000
    if typed_markers:
        stock["typedMarkers"] = segments
        stock["successorMarkers"] = successor_segments
        stock["markerEditEnd"] = TYPED_MARKER_EDIT[1] * 10_000_000
    return stock, password, admin, viewer_id


class IntroRelay(CINEMA["Relay"]):
    def do_DELETE(self):
        self.dispatch()

    def watched_state(self):
        def played(client, user, item):
            query = urlencode({"UserId": user})
            return client.request(f"/Items/{item}?{query}")["UserData"]["Played"]

        episode, successor = (self.server.stock[key] for key in ("episode", "next"))
        viewer, viewer_id, observer, observer_id = self.server.watched_viewers
        state = {"current": played(viewer, viewer_id, episode), "successor": played(viewer, viewer_id, successor),
                 "otherViewerCurrent": played(observer, observer_id, episode)}
        with self.server.lock:
            self.server.receipt["watchedReadbacks"].append(state)
        return state

    def dispatch(self):
        original = urlsplit(self.path)
        route = original.path
        if self.server.holds_auto_marker:
            if self.command == "POST" and route == "/fixture/release-auto-marker":
                self.server.release_auto_marker.set()
                return self.status(204)
            if self.command == "GET" and route == f"/MediaSegments/{self.server.stock['episode']}":
                with self.server.lock:
                    self.server.receipt["transport"].append({"kind": "segments-held", "item": self.server.stock["episode"],
                                                             "source": "", "status": None})
                if not self.server.release_auto_marker.wait(45):
                    return self.status(503)
        if self.server.refuses_watched and self.command == "POST":
            if route == "/fixture/release-credits-watched":
                self.server.release_watched.set()
                return self.status(204)
            if route.startswith("/UserPlayedItems/"):
                return self.refuse_watched(original)
        if self.command == "GET" and route == "/fixture/credits-watched" and self.server.watched_viewers:
            return self.status(200, json.dumps(self.watched_state()).encode())
        if self.command == "POST" and route == "/fixture/release-marker-stop":
            if self.server.refuses_stop:
                viewer = self.server.administrator.request(f"/Users/{self.server.viewer_id}")
                policy = viewer["Policy"]
                policy["IsDisabled"] = True
                self.server.administrator.request(f"/Users/{self.server.viewer_id}/Policy", "POST", policy)
            self.server.release_stop.set()
            return self.status(204)
        if self.command == "GET" and route == "/fixture/intro-episode":
            return self.status(200, json.dumps(self.server.stock).encode())
        if self.command == "GET" and route == "/fixture/intro-transport":
            with self.server.lock:
                return self.status(200, json.dumps(self.server.receipt).encode())
        return super().dispatch()

    def refuse_watched(self, original):
        event = self.event(original, {})
        with self.server.lock:
            self.server.receipt["transport"].append({**event, "kind": "watched-request", "status": None})
        if not self.server.release_watched.wait(30):
            return self.status(503)
        # Preserve the incoming viewer identity in the receipt, then test Jellyfin's genuine refusal.
        with closing(HTTPConnection("127.0.0.1", self.server.stock_port, timeout=20)) as stock:
            stock.request("POST", self.path)
            response = stock.getresponse()
            body = response.read()
        with self.server.lock:
            self.server.receipt["transport"].append({**event, "status": response.status})
        return self.status(response.status, body)

    def stop_hold_item(self):
        return self.server.stock["episode"] if self.server.stock["holdsEpisodeStop"] else None

    def event(self, original, details):
        route = original.path.strip("/").split("/")
        if self.command in ("POST", "DELETE") and route[:1] == ["UserPlayedItems"] and len(route) == 2:
            viewer_id = None
            authorization = self.headers.get("Authorization")
            if authorization:
                client = JELLYFIN(f"http://127.0.0.1:{self.server.stock_port}")
                client.authorization = authorization
                try:
                    viewer_id = client.request("/Users/Me")["Id"]
                except (OSError, RuntimeError):
                    pass
            return {"kind": "watched", "item": route[-1], "source": "", "viewer": viewer_id, "verb": self.command}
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
        typed_markers = options.case == "typed-phone-markers"
        seek_markers = options.case == "seek-phone-markers"
        tracks_watched_state = options.case.startswith("watched-") or options.case in ("early-iphone-auto-credits", "typed-phone-markers", "seek-phone-markers")
        is_phone_credits = options.case in ("skip-phone-progress", "skip-phone-none", "hide-phone-skip")
        credits = options.case.startswith(("credits-", "early-", "next-phone-")) or tracks_watched_state or is_phone_credits
        terminal = options.case in ("credits-next", "credits-refuse", "next-phone-terminal")
        has_next = typed_markers or (credits and options.case != "early-no-next")
        holds_stop = terminal or options.case in ("early-next", "early-refuse", "early-iphone-countdown",
                                                   "early-iphone-auto-credits",
                                                   "early-style-default", "early-style-timer", "early-style-none", "early-style-off",
                                                   "next-phone-default", "next-phone-timer", "next-phone-none", "next-phone-off")
        countdown_edit = options.case in ("countdown-edit", "early-style-default", "skip-phone-edit", "next-phone-default")
        adjacent_markers = options.case in ("autohide-replacement", "autohide-canceled", "hide-phone-replacement")
        extra_cut = REPLACEMENT_CUT if adjacent_markers else COUNTDOWN_CUT if countdown_edit else None
        if typed_markers:
            extra_cut = TYPED_MARKER_EDIT
        if seek_markers:
            extra_cut = MANUAL_SEEK_EDIT
        next_title = LONG_NEXT_TITLE if options.case in ("next-phone-default", "next-phone-timer") else NEXT_TITLE
        pause_description = options.case in ("hide-phone-settings", "hide-phone-off", "hide-phone-five",
                                            "hide-phone-dismiss", "hide-phone-replacement")
        successor_edl_start = 7 if options.case in ("early-iphone-auto-credits", "typed-phone-markers") else None
        media(library, credits, terminal, has_next, extra_cut=extra_cut, adjacent_markers=adjacent_markers,
              next_title=next_title, pause_description=pause_description, successor_edl_start=successor_edl_start,
              typed_markers=typed_markers, seek_markers=seek_markers)
        label = "iphone-seek-marker-precedence" if seek_markers else "stock-tvos-intro"
        container = RUN("docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
                        "--label", f"org.moonfin.fixture={label}",
                        "--mount", f"type=bind,source={config},target=/config",
                        "--mount", f"type=bind,source={cache},target=/cache",
                        "--mount", f"type=bind,source={library},target=/media,readonly", IMAGE, capture=True).strip()
        try:
            stock_port = int(RUN("docker", "port", container, "8096/tcp", capture=True).strip().rsplit(":", 1)[-1])
            stock_address = f"http://127.0.0.1:{stock_port}"
            stock, password, admin, viewer_id = prepare(stock_address, credits, terminal, has_next, holds_stop,
                                                       extra_cut=extra_cut, adjacent_markers=adjacent_markers,
                                                       next_title=next_title, typed_markers=typed_markers,
                                                       seek_markers=seek_markers)
            if successor_edl_start is not None:
                viewer, _ = AUTHENTICATE(stock_address, "viewer", password)
                query = urlencode({"mediaSourceId": stock["nextSource"]})
                actual_edl = viewer.request(f"/Plugins/Edl/ByItem/{stock['next']}?{query}")
                if actual_edl.decode().splitlines() != edl_rows(successor_edl_start, None):
                    raise RuntimeError("The real EDL plugin did not publish the exact successor cut.")
                stock["nextEdlStart"] = successor_edl_start * 10_000_000
            if countdown_edit:
                stock["countdownCutStart"], stock["countdownCutEnd"] = (seconds * 10_000_000 for seconds in COUNTDOWN_CUT)
            if adjacent_markers:
                stock["replacementCutEnd"] = REPLACEMENT_CUT[1] * 10_000_000
                stock["replacementMarkerEnd"] = 360_000_000
            watched_viewers = None
            if tracks_watched_state:
                configuration = admin.request("/System/Configuration")
                configuration.update({"MaxResumePct": 95, "MinResumeDurationSeconds": 0})
                admin.request("/System/Configuration", "POST", configuration)
                configuration = admin.request("/System/Configuration")
                stock["watchedThreshold"] = configuration["MaxResumePct"]
                observer_password = secrets.token_urlsafe(18)
                admin.request("/Users/New", "POST", {"Name": "credits-observer", "Password": observer_password})
                viewer, _ = AUTHENTICATE(stock_address, "viewer", password)
                observer, observer_id = AUTHENTICATE(stock_address, "credits-observer", observer_password)
                if observer.request("/Users/Me")["Policy"]["IsAdministrator"]:
                    raise RuntimeError("Expected an ordinary second viewer for watched isolation.")
                stock["watchedViewer"] = viewer_id
                watched_viewers = (viewer, viewer_id, observer, observer_id)
            with ThreadingHTTPServer(("127.0.0.1", 0), IntroRelay) as relay:
                relay.stock_port = stock_port
                relay.stock = stock
                relay.administrator = admin
                relay.viewer_id = viewer_id
                relay.refuses_stop = options.case in ("credits-refuse", "early-refuse", "early-style-timer", "next-phone-timer")
                relay.lock = Lock()
                relay.release_stop = Event()
                relay.watched_viewers = watched_viewers
                relay.refuses_watched = options.case in ("watched-refuse", "watched-auto-refuse")
                relay.release_watched = Event()
                relay.holds_auto_marker = options.case == "watched-auto-stale"
                relay.release_auto_marker = Event()
                relay.receipt = {"intros": [], "transport": [], "watchedReadbacks": []}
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
    parser.add_argument("--platform", choices=("appletv", "iphone"), default="appletv")
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--xctestrun", type=Path, help="Use an existing signed build-for-testing for the selected platform.")
    parser.add_argument("--result-bundle", type=Path)
    parser.add_argument("--case", choices=("activate", "cancel", "credits-activate", "credits-cancel",
                                             "credits-next", "credits-refuse", "early-next", "early-refuse",
                                             "early-back", "early-no-next", "early-settings",
                                             "early-dismiss", "early-off", "early-auto", "early-iphone-countdown",
                                             "early-iphone-auto-credits", "typed-phone-markers", "seek-phone-markers",
                                             "watched-activate", "watched-cancel", "watched-refuse",
                                             "watched-auto", "watched-auto-refuse", "watched-auto-off",
                                             "watched-auto-stale", "countdown-default", "credits-countdown-progress",
                                             "credits-countdown-none", "countdown-settings", "countdown-edit",
                                             "early-style-default", "early-style-timer", "early-style-progress",
                                             "early-style-none", "early-style-off", "early-style-disabled",
                                             "skip-phone-settings", "skip-phone-default", "skip-phone-progress",
                                             "skip-phone-none", "skip-phone-edit",
                                             "autohide-default", "credits-autohide-five", "autohide-settings",
                                             "autohide-replacement", "autohide-canceled", "credits-autohide-select",
                                             "early-autohide-next-up", "autohide-search",
                                             "next-phone-default", "next-phone-timer", "next-phone-progress",
                                             "next-phone-none", "next-phone-off", "next-phone-terminal",
                                             "hide-phone-settings", "hide-phone-off", "hide-phone-five",
                                             "hide-phone-skip", "hide-phone-dismiss", "hide-phone-replacement",
                                             "hide-phone-moving"), default="activate")
    parser.add_argument("--receipt", type=Path, required=True)
    options = parser.parse_args()
    if options.simulator and (options.result_bundle is None or (options.derived_data is None and options.xctestrun is None)):
        parser.error("--simulator requires --result-bundle and --derived-data or --xctestrun")
    if options.platform == "iphone" and (options.case.startswith(("early-style-", "early-autohide-"))
                                        or not (options.case in ("activate", "typed-phone-markers", "seek-phone-markers") or options.case.startswith(("early-", "watched-", "skip-phone-", "next-phone-", "hide-phone-")))):
        parser.error("The iPhone workflow supports the stock Intro, Credits watched, early Next Up, and Skip countdown cases.")
    test = {
        "activate": "testStockJellyfinIntroSelectSeeksToItsOriginalEndOnAppleTV",
        "cancel": "testStockJellyfinIntroBackHidesTheExactOfferWithoutSeekingOnAppleTV",
        "credits-activate": "testStockJellyfinCreditsSelectSeeksToThePostCreditsSceneOnAppleTV",
        "credits-cancel": "testStockJellyfinCreditsBackDismissesOnlyTheOfferOnAppleTV",
        "credits-next": "testStockJellyfinCreditsYieldToNextUpAfterTheExactAcceptedStopOnAppleTV",
        "credits-refuse": "testStockJellyfinCreditsNextUpBlocksAfterStockRefusesStopOnAppleTV",
        "early-next": "testStockJellyfinEarlyNextUpWaitsForAcceptedStopOnAppleTV",
        "early-refuse": "testStockJellyfinEarlyNextUpWaitsForRefusedStopOnAppleTV",
        "early-back": "testStockJellyfinEarlyNextUpBackKeepsTheOriginalSourceOnAppleTV",
        "early-no-next": "testStockJellyfinCreditsRemainWhenEarlyNextUpHasNoSuccessorOnAppleTV",
        "early-settings": "testStockJellyfinEarlyNextUpPersistsThroughAppleTVSettings",
        "watched-activate": "testStockJellyfinExplicitCreditsMarkOnlyTheCurrentViewerEpisodeWatchedOnAppleTV",
        "watched-cancel": "testStockJellyfinCreditsBackLeavesBothViewersUnwatchedOnAppleTV",
        "watched-refuse": "testStockJellyfinRefusedWatchedUpdateDoesNotBlockExplicitCreditsSeekOnAppleTV",
        "watched-auto": "testStockJellyfinAutomaticCreditsMarkOnlyTheExactEpisodeWatchedOnAppleTV",
        "watched-auto-refuse": "testStockJellyfinAutomaticCreditsSeekWhileWatchedUpdateIsHeldOnAppleTV",
        "watched-auto-off": "testStockJellyfinDisabledCreditsLeaveTheOriginalUnplayedOnAppleTV",
        "watched-auto-stale": "testStockJellyfinDelayedAutomaticCreditsCannotMarkOrSeekAnotherEpisodeOnAppleTV",
        "countdown-default": "testStockJellyfinIntroCountdownUsesTheDefaultSourceClockOnAppleTV",
        "credits-countdown-progress": "testStockJellyfinCreditsCanShowOnlyCountdownProgressOnAppleTV",
        "credits-countdown-none": "testStockJellyfinCreditsCanHideTheCountdownOnAppleTV",
        "countdown-settings": "testStockJellyfinCountdownChoicesPersistThroughAppleTVSettings",
        "countdown-edit": "testStockJellyfinIntroCountdownJumpsAcrossAnEditOnAppleTV",
        "early-style-default": "testStockJellyfinNextUpDefaultCountdownKeepsItsDeadlineWhilePausedOnAppleTV",
        "early-style-timer": "testStockJellyfinNextUpUsesTheSavedTimerInMinimalViewAndRefusesStopOnAppleTV",
        "early-style-progress": "testStockJellyfinNextUpProgressOnlyCanBeDismissedOnAppleTV",
        "early-style-none": "testStockJellyfinNextUpStyleNoneLeavesAutoplayTimingOnAppleTV",
        "early-style-off": "testStockJellyfinNextUpTimeoutOffKeepsTheManualCardOnAppleTV",
        "early-style-disabled": "testStockJellyfinNextUpDisabledLeavesTheCreditsOfferOnAppleTV",
        "autohide-default": "testStockJellyfinSkipAutoHideOffKeepsThePausedIntroOnAppleTV",
        "credits-autohide-five": "testStockJellyfinCreditsAutoHideAtFiveSecondsOnAppleTV",
        "autohide-settings": "testStockJellyfinSkipAutoHideSavesTenSecondsInAppleTVSettings",
        "autohide-search": "testStockJellyfinSkipAutoHideSearchOpensTheAppleTVPicker",
        "autohide-replacement": "testStockJellyfinSkipAutoHideFollowsTheReplacementOfferOnAppleTV",
        "autohide-canceled": "testStockJellyfinCanceledAutoHideCannotDismissTheNextOfferOnAppleTV",
        "credits-autohide-select": "testStockJellyfinSelectsTheExactCreditsBeforeAutoHideOnAppleTV",
        "early-autohide-next-up": "testStockJellyfinEarlyNextUpOutlivesTheSkipAutoHideChoiceOnAppleTV",
    }.get(options.case)
    if options.platform == "appletv" and test is None:
        parser.error("This case uses the iPhone workflow.")
    with server(options) as (relay, password):
        print(json.dumps(relay.stock), flush=True)
        result = 0
        if options.simulator:
            if options.platform == "iphone":
                early = options.case.startswith("early-")
                if options.case.startswith("hide-phone-"):
                    prefix = "MOONFIN_IPHONE_SKIP_AUTO_HIDE"
                    iphone_test = "testStockJellyfinSkipAutoHideOnIPhone"
                elif options.case.startswith("next-phone-"):
                    prefix = "MOONFIN_IPHONE_NEXT_UP_STYLE"
                    iphone_test = "testStockJellyfinNextUpCountdownStyleOnIPhone"
                elif options.case.startswith("skip-phone-"):
                    prefix = "MOONFIN_IPHONE_SKIP_COUNTDOWN"
                    iphone_test = "testStockJellyfinSkipCountdownOnIPhone"
                elif options.case == "seek-phone-markers":
                    prefix = "MOONFIN_IPHONE_SEEK_MARKERS"
                    iphone_test = "testStockJellyfinManualSeeksFenceAskMarkersButKeepAutomaticCredits"
                elif options.case == "typed-phone-markers":
                    prefix = "MOONFIN_IPHONE_TYPED_MARKERS"
                    iphone_test = "testStockJellyfinRecapCommercialAndPreviewActionsOnIPhone"
                elif options.case == "early-iphone-auto-credits":
                    prefix = "MOONFIN_IPHONE_EARLY_NEXT"
                    iphone_test = "testStockJellyfinAutomaticCreditsSeekThenOfferNextUpOnIPhone"
                elif early:
                    prefix = "MOONFIN_IPHONE_EARLY_NEXT"
                    iphone_test = "testStockJellyfinEarlyNextUpOnIPhone"
                else:
                    prefix = "MOONFIN_IPHONE_CREDITS"
                    iphone_test = "testStockJellyfinCreditsWatchedOnIPhone"
                scheme, simulator_platform = "MoonfinNative", "iOS Simulator"
                tests = ["-only-testing:MoonfinNativeUITests/PlaybackEpisodeBrowserUITests/" + iphone_test,
                         "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO"]
            else:
                prefix = "MOONFIN_TV_INTRO"
                scheme, simulator_platform = "MoonfinNativeTV", "tvOS Simulator"
                tests = [
                    "-only-testing:MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVStockJellyfinIntroViewer",
                    "-only-testing:MoonfinNativeTVUITests/PlaybackEpisodeBrowserUITests/" + test,
                ]
            env = {
                **os.environ,
                f"TEST_RUNNER_{prefix}_URL": f"http://127.0.0.1:{relay.server_port}",
                f"TEST_RUNNER_{prefix}_PASSWORD": password,
                f"TEST_RUNNER_{prefix}_CASE": options.case,
            }
            if options.platform == "appletv":
                env["TEST_RUNNER_MOONFIN_TV_INTRO_SEED"] = "1"
            if options.xctestrun:
                command = ["xcodebuild", "test-without-building", "-xctestrun", str(options.xctestrun.resolve())]
            else:
                command = ["xcodebuild", "test", "-project", str(SCRIPTS.parent / "MoonfinNative.xcodeproj"),
                           "-scheme", scheme, "-derivedDataPath", str(options.derived_data)]
            result = subprocess.run(command + [
                "-destination", f"platform={simulator_platform},id={options.simulator}",
                "-resultBundlePath", str(options.result_bundle),
                "-parallel-testing-enabled", "NO", "-jobs", "3", *tests,
            ], env=env).returncode
        options.receipt.write_text(json.dumps({"stock": relay.stock, **relay.receipt}, indent=2) + "\n")
        return result


if __name__ == "__main__":
    raise SystemExit(main())
