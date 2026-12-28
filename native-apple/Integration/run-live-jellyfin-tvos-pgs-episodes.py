#!/usr/bin/env python3
"""Verify stock Jellyfin PGS handoff through Episodes and Next Up."""

import argparse
from hashlib import sha256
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
from threading import Event, Lock, Thread
from time import sleep
from urllib.parse import urlencode, urlsplit
from zipfile import ZipFile


NATIVE = Path(__file__).resolve().parents[1]
DIAGNOSTICS = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-playback-info.py"))
DVR = DIAGNOSTICS["DVR"]
BITMAP = runpy.run_path(str(NATIVE / "Integration/run-silo-bitmap-subtitle-fixture.py"))["write_bitmap"]
SERIES = "PGS Handoff Series"
LIBRARY = "PGS Handoff Library"
VIEWER = "PGS Handoff Viewer"
IMAGE = "ghcr.io/jellyfin/jellyfin:12.4"
SEED = "MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVStockJellyfinPreplaySubtitleViewer"
IPHONE_TESTS = {
    "episodes": "testStockJellyfinIPhoneEpisodesCarriesExactExternalPGSAfterAcceptedStop",
    "embedded-episodes": "testStockJellyfinIPhoneEpisodesCarriesExactEmbeddedPGSAfterAcceptedStop",
    "embedded-next-up": "testStockJellyfinIPhoneTerminalNextUpCarriesExactEmbeddedPGS",
    "embedded-autoplay": "testStockJellyfinIPhoneTerminalAutoplayCarriesExactEmbeddedPGS",
    "embedded-early-next-up": "testStockJellyfinIPhoneCreditsNextUpCarriesExactEmbeddedPGS",
    "embedded-early-autoplay": "testStockJellyfinIPhoneTimedCreditsNextUpCarriesExactEmbeddedPGS",
    "embedded-early-back": "testStockJellyfinIPhoneCreditsNextUpBackKeepsEmbeddedPGS",
    "embedded-early-default": "testStockJellyfinIPhoneCreditsStillOffersSkipWithEmbeddedPGS",
    "next-up": "testStockJellyfinIPhoneNextUpCarriesExactExternalPGSAfterAcceptedStop",
    "autoplay": "testStockJellyfinIPhoneTimedNextUpCarriesExactExternalPGSAfterAcceptedStop",
    "early-next-up": "testStockJellyfinIPhoneCreditsNextUpCarriesExactExternalPGSAfterAcceptedStop",
    "early-autoplay": "testStockJellyfinIPhoneTimedCreditsNextUpCarriesExactExternalPGSAfterAcceptedStop",
    "early-back": "testStockJellyfinIPhoneCreditsNextUpBackPreservesExternalPGS",
    "early-default": "testStockJellyfinIPhoneCreditsStillOffersSkipWithExternalPGSByDefault",
}
TESTS = {
    "episodes": "testStockJellyfinEpisodesCarryTheExactExternalPGSAfterAcceptedStop",
    "embedded-episodes": "testStockJellyfinEpisodesCarryTheExactEmbeddedPGSAfterAcceptedStop",
    "embedded-next-up": "testStockJellyfinTerminalNextUpCarriesTheExactEmbeddedPGS",
    "embedded-autoplay": "testStockJellyfinTerminalAutoplayCarriesTheExactEmbeddedPGS",
    "embedded-early-next-up": "testStockJellyfinCreditsNextUpCarriesTheExactEmbeddedPGS",
    "embedded-early-autoplay": "testStockJellyfinCreditsAutoplayCarriesTheExactEmbeddedPGS",
    "embedded-early-back": "testStockJellyfinCreditsNextUpBackKeepsTheOriginalEmbeddedPGS",
    "embedded-early-default": "testStockJellyfinCreditsOffersSkipWithEmbeddedPGSByDefault",
    "next-up": "testStockJellyfinNextUpCarriesTheExactExternalPGSAfterAcceptedStop",
    "autoplay": "testStockJellyfinTimedNextUpCarriesTheExactExternalPGSAfterAcceptedStop",
}


EARLY_CREDITS = (12, 36)
CHAPTER_SEGMENTS_SHA256 = "b8dc37e2f3522495e5a41d1d04d21506840f06d659ffe1189532d70e4aae5337"
EMBEDDED_NEXT_UP = {"embedded-next-up", "embedded-autoplay", "embedded-early-next-up", "embedded-early-autoplay"}
EARLY_DISMISSAL = {"early-back", "early-default", "embedded-early-back", "embedded-early-default"}


def has_early_credits(route):
    return route.startswith(("early-", "embedded-early-"))


def episode_edl(ordinal, route):
    if ordinal == 1 and route in {"next-up", "autoplay", "embedded-next-up", "embedded-autoplay"}:
        return "0 6 0\n27 101 0\n"
    return "0 6 0\n" if ordinal == 1 else "0 9 0\n"


def authored_media(root, mode, route):
    show = root / "media" / SERIES
    season = show / "Season 01"
    (season / "edl").mkdir(parents=True)
    (show / "tvshow.nfo").write_text(f"<tvshow><title>{SERIES}</title></tvshow>\n")
    for ordinal, name, cut in ((1, "First Signal", 6), (2, "Second Signal", 9)):
        stem = season / f"{SERIES} S01E0{ordinal}"
        file = stem.with_suffix(".mp4")
        DIAGNOSTICS["write_movie"](file, "libx264", "640x360", duration=100, color="navy", dual_audio=True)
        if ordinal == 2:
            reordered = season / "reordered.mp4"
            subprocess.run([
                "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-i", str(file),
                "-f", "lavfi", "-i", "sine=frequency=790:duration=100",
                "-map", "0:v:0", "-map", "0:a:0", "-map", "1:a:0", "-map", "0:a:1",
                "-c", "copy", "-c:a:1", "aac", "-metadata:s:a:0", "language=eng",
                "-metadata:s:a:1", "language=deu", "-metadata:s:a:2", "language=jpn",
                "-disposition:a:0", "default", "-disposition:a:1", "0", "-disposition:a:2", "0",
                "-movflags", "+faststart", str(reordered),
            ], check=True)
            reordered.replace(file)
        elif has_early_credits(route):
            chapters = root / "chapters.ffmetadata"
            start, end = (seconds * 1000 for seconds in EARLY_CREDITS)
            chapters.write_text(f""";FFMETADATA1
[CHAPTER]
TIMEBASE=1/1000
START=0
END={start}
title=Cold Open
[CHAPTER]
TIMEBASE=1/1000
START={start}
END={end}
title=Credits
[CHAPTER]
TIMEBASE=1/1000
START={end}
END=100000
title=Main Episode
""")
            chaptered = root / "chaptered.mp4"
            subprocess.run([
                "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-i", str(file),
                "-f", "ffmetadata", "-i", str(chapters), "-map", "0:v:0", "-map", "0:a", "-map_chapters", "1",
                "-c", "copy", "-movflags", "+faststart", str(chaptered),
            ], check=True)
            chaptered.replace(file)
        stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{name}</title><season>1</season><episode>{ordinal}</episode></episodedetails>\n")
        (season / "edl" / f"{stem.name}.edl").write_text(episode_edl(ordinal, route))
        if route.startswith("embedded-"):
            embedded_media(root, file, mode, ordinal, cut)
            continue
        suffix = ".spa.sup" if ordinal == 1 else ".spa.sdh.sup"
        color = (210, 146, 17) if ordinal == 1 else (145, 34, 54)
        BITMAP(Path(str(stem) + suffix), display_times=(cut - 0.1,), clear_time=93, color=color)
        if ordinal == 2:
            BITMAP(Path(str(stem) + ".spa.forced.sup"), display_times=(8.9,), clear_time=93, color=(170, 220, 220))
            Path(str(stem) + ".spa.srt").write_text("1\n00:00:08,000 --> 00:01:25,000\nWrong same-language text\n")
            if mode == "ambiguous":
                BITMAP(Path(str(stem) + ".es.sdh.sup"), display_times=(8.9,), clear_time=93, color=(175, 25, 170))
            alternate = season / f"{stem.name} - Alternate"
            DIAGNOSTICS["write_movie"](alternate.with_suffix(".mkv"), "mpeg4", "320x180", duration=30, color="purple")
            alternate.with_suffix(".nfo").write_text(
                "<episodedetails><title>Other Edition</title><season>1</season><episode>2</episode></episodedetails>\n")
            BITMAP(Path(str(alternate) + ".spa.sup"), display_times=(3,), color=(170, 220, 220))


def embedded_media(root, video, mode, ordinal, cut):
    chosen = root / f"embedded-full-{ordinal}.sup"
    forced = root / "embedded-forced.sup"
    duplicate = root / "embedded-duplicate.sup"
    text = root / "embedded-text.srt"
    color = (210, 146, 17) if ordinal == 1 else (145, 34, 54)
    BITMAP(chosen, display_times=(cut - 0.1,), clear_time=93, color=color)
    BITMAP(forced, display_times=(cut - 0.1,), clear_time=93, color=(114, 210, 225))
    BITMAP(duplicate, display_times=(cut - 0.1,), clear_time=93, color=(150, 220, 190))
    text.write_text("1\n00:00:08,000 --> 00:01:26,000\nWrong same-language text\n")
    after = ordinal == 2
    subtitles = [(forced, "Forced Spanish", True)] if after else []
    if not after or mode != "forced-only":
        subtitles.append((chosen, "Spanish Full Captions" if after else "Spanish Complete", False))
    if after:
        subtitles.append((text, "Spanish Complete", False))
        if mode == "ambiguous":
            subtitles.append((duplicate, "Spanish Other Full Captions", False))

    def mux(output, captions):
        args = ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-copyts", "-i", str(video)]
        for caption, _, _ in captions:
            args += ["-i", str(caption)]
        args += ["-map", "0:v", "-map", "0:a", "-map_chapters", "0"]
        for index, (_, title, is_forced) in enumerate(captions):
            args += ["-map", f"{index + 1}:s:0", f"-metadata:s:s:{index}", "language=spa",
                     f"-metadata:s:s:{index}", f"title={title}", f"-disposition:s:{index}", "forced" if is_forced else "0"]
        subprocess.run([*args, "-c", "copy", str(output)], check=True)

    mux(video.with_suffix(".mkv"), subtitles)
    if after:
        alternate = video.with_name(f"{video.stem} - Alternate.mkv")
        mux(alternate, [(forced, "Spanish Complete", False)])
        alternate.with_suffix(".nfo").write_text(
            "<episodedetails><title>Other Edition</title><season>1</season><episode>2</episode></episodedetails>\n")
    video.unlink()


def prepare(address, root, mode, route):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    assert version.startswith("12.4"), version
    admin.add_library(LIBRARY, "tvshows", "/media")
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    assert not login["User"]["Policy"]["IsAdministrator"]
    user = login["User"]["Id"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    configuration = viewer.request("/Users/Me")["Configuration"]
    configuration["SubtitleMode"] = "None"
    viewer.request("/Users/Configuration", "POST", configuration)
    assert viewer.request("/Users/Me")["Configuration"]["SubtitleMode"] == "None"
    admin.request("/Library/Refresh", "POST")
    series_query = urlencode({"Recursive": "true", "IncludeItemTypes": "Series", "SearchTerm": SERIES})
    for _ in range(50):
        existing = viewer.request(f"/Users/{user}/Items?{series_query}")["Items"]
        if len(existing) == 1:
            series_id = existing[0]["Id"]
            episodes = viewer.request(f"/Shows/{series_id}/Episodes?UserId={user}")["Items"]
            if {row.get("IndexNumber") for row in episodes}.issuperset({1, 2}):
                first, = [row for row in episodes if row["IndexNumber"] == 1]
                second = [row for row in episodes if row["IndexNumber"] == 2]
                if len(second) >= 2 or any(len(viewer.request(f"/Users/{user}/Items/{row['Id']}?Fields=MediaSources").get("MediaSources", [])) >= 2 for row in second):
                    break
        sleep(1)
    else:
        raise RuntimeError("Stock did not index both episodes and the alternate edition.")
    if len(second) > 1:
        main, = [row for row in second if row["Name"] == "Second Signal"]
        alternate, = [row for row in second if row["Id"] != main["Id"]]
        admin.request("/Videos/MergeVersions?" + urlencode([("ids", main["Id"]), ("ids", alternate["Id"])]), "POST")
        second = [main]
    sequel, = second
    seasons = viewer.request(f"/Shows/{series_id}/Seasons?UserId={user}")["Items"]
    library = next(row["Id"] for row in viewer.request(f"/Users/{user}/Views")["Items"] if row["Name"] == LIBRARY)
    stock = {"version": version, "series": series_id, "season": seasons[0]["Id"], "library": library, "viewer": user}
    expected_labels = []
    for ordinal, key, episode in ((1, "first", first), (2, "second", sequel)):
        detail = viewer.request(f"/Users/{user}/Items/{episode['Id']}?Fields=MediaSources")
        embedded = route.startswith("embedded-")
        source, = [row for row in detail["MediaSources"]
                   if (row["Id"] == detail["Id"] if embedded else row["Container"] == "mp4")]
        if embedded:
            assert source["Container"] == "mkv"
        if ordinal == 2:
            alternative, = [row for row in detail["MediaSources"] if row["Id"] != source["Id"]]
            assert any(track["Type"] == "Subtitle" and track.get("IsExternal") is (not embedded)
                       for track in alternative["MediaStreams"])
            stock["otherSource"] = alternative["Id"]
        streams = source["MediaStreams"]
        spanish = [row for row in streams if row["Type"] == "Subtitle" and row.get("Language") in {"spa", "es"}]
        pgs = [row for row in spanish if row.get("IsExternal") is (not embedded) and row["Codec"].lower() in {"pgssub", "pgs"}]
        matching = [row for row in pgs if not row.get("IsForced")]
        expected_matches = {"ambiguous": 2, "forced-only": 0}.get(mode, 1) if ordinal == 2 else 1
        assert len(matching) == expected_matches, spanish
        expected_labels.append({row.get("Title") or row["DisplayTitle"] for row in spanish})
        if ordinal == 2:
            assert any(row.get("IsForced") for row in pgs)
            assert len(spanish) > len(pgs)
        if mode == "ambiguous" and ordinal == 2:
            assert all((row.get("Title") or row["DisplayTitle"]) != stock["first"]["bitmapTitle"] for row in matching)
            selected = next(row for row in matching if row["Index"] != stock["first"]["bitmap"])
        elif mode == "forced-only" and ordinal == 2:
            selected, = [row for row in pgs if row.get("IsForced")]
        else:
            selected = matching[0]
        exact_pgs_route = f"/Videos/{episode['Id']}/{source['Id']}/Subtitles/{selected['Index']}/0/Stream.pgssub"
        if embedded:
            extracted = viewer.request(exact_pgs_route)
            assert extracted.startswith(b"PG")
            assert int.from_bytes(extracted[2:6], "big") / 90_000 == (5.9 if ordinal == 1 else 8.9)
            if ordinal == 2:
                forced, = [row for row in pgs if row.get("IsForced")]
                decoy = viewer.request(f"/Videos/{episode['Id']}/{source['Id']}/Subtitles/{forced['Index']}/0/Stream.pgssub")
                if mode != "forced-only":
                    assert extracted != decoy
                stock["forcedBitmap"] = forced["Index"]
        elif mode != "ambiguous" or ordinal == 1:
            suffix = ".spa.sup" if ordinal == 1 else ".spa.sdh.sup"
            file, = (root / "media").glob(f"**/*S01E0{ordinal}{suffix}")
            assert viewer.request(exact_pgs_route) == file.read_bytes()
        japanese, = [row for row in streams if row["Type"] == "Audio" and row.get("Language") == "jpn"]
        start = 6 if ordinal == 1 else 9
        edl = f"/Plugins/Edl/ByItem/{episode['Id']}?" + urlencode({"mediaSourceId": source["Id"]})
        assert viewer.request(edl).decode().strip() == episode_edl(ordinal, route).strip()
        stock[key] = {"id": episode["Id"], "source": source["Id"], "start": start, "runtime": detail["RunTimeTicks"],
                      "bitmap": selected["Index"], "audio": japanese["Index"], "audioName": japanese["DisplayTitle"],
                      "title": detail["Name"], "bitmapName": selected["DisplayTitle"],
                      "bitmapTitle": selected.get("Title") or selected["DisplayTitle"]}
        if embedded:
            stock[key]["bitmapSHA256"] = sha256(extracted).hexdigest()
        if ordinal == 2:
            text, = [row for row in spanish if row["Codec"].lower() in {"subrip", "srt"}]
            stock[key]["textName"] = text["DisplayTitle"]
    assert stock["first"]["bitmap"] != stock["second"]["bitmap"] and stock["first"]["audio"] != stock["second"]["audio"]
    if mode == "accepted" and not embedded:
        assert stock["first"]["bitmapTitle"] not in expected_labels[1], expected_labels
    if has_early_credits(route):
        task = next(entry for entry in admin.request("/ScheduledTasks") if entry["Name"] == "Media Segment Scan")
        admin.request(f"/ScheduledTasks/Running/{task['Id']}", "POST")
        for _ in range(45):
            segments = viewer.request(f"/MediaSegments/{stock['first']['id']}")["Items"]
            credits = next((segment for segment in segments if segment["Type"] == "Outro"), None)
            if credits:
                break
            sleep(1)
        else:
            raise RuntimeError("Stock Chapter Segments did not publish the selected original Credits.")
        assert (credits["StartTicks"], credits["EndTicks"]) == tuple(seconds * 10_000_000 for seconds in EARLY_CREDITS)
        stock["creditsStart"], stock["creditsEnd"] = credits["StartTicks"], credits["EndTicks"]
    return stock, password, admin


class EpisodePGSRelay(DIAGNOSTICS["DiagnosticRelay"]):
    def exchange(self):
        if self.command == "POST" and urlsplit(self.path).path == "/fixture/release-encoder":
            if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            self.server.encoder_released.set()
            return self.reply(200, json.dumps(self.server.receipt).encode())
        return super().exchange()

    do_POST = exchange

    def request_rejection(self, path, query, body):
        server = self.server
        iphone_embedded_picker = server.platform == "iphone" and server.route == "embedded-episodes"
        holds_encoder = (server.route in EMBEDDED_NEXT_UP
                         or (iphone_embedded_picker and server.mode != "refused"))
        if holds_encoder and self.command == "DELETE" and path == "/Videos/ActiveEncodings":
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            with server.lock:
                original = next((event for event in server.receipt["events"]
                                 if event["event"] == "start" and event["item"] == server.stock["first"]["id"]), None)
                holds = original and token and token[1] in server.tokens and query.get("playsessionid") == original["session"]
                if holds:
                    server.receipt["events"].append(dict(original, event="encoderPending"))
            if holds and (not server.encoder_released.wait(timeout=13) or server.mode == "release-refused"):
                self.observe_response(path, query, body, 409)
                return 409
        if server.mode == "unavailable" and self.command == "GET":
            target = server.stock["second"]
            if path == f"/Videos/{target['id']}/{target['source']}/Subtitles/{target['bitmap']}/0/Stream.pgssub":
                self.observe_response(path, query, body, 404)
                return 404
        if path != "/Sessions/Playing/Stopped" or not body or server.route in EARLY_DISMISSAL:
            return None
        report = json.loads(body)
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with server.lock:
            active = next((entry for entry in server.receipt["events"]
                           if entry["event"] == "start" and entry["item"] == server.stock["first"]["id"]), None)
            if (server.intercepted_stop or not active or not token or token[1] not in server.tokens
                    or report.get("ItemId") != active["item"] or report.get("MediaSourceId") != active["source"]
                    or report.get("PlaySessionId") != active["session"]):
                return None
            server.intercepted_stop = True
            server.receipt["events"].append(dict(active, event="stopPending", ticks=report.get("PositionTicks")))
        if server.mode == "refused":
            if iphone_embedded_picker or server.route not in {"episodes", "embedded-episodes"}:
                released = server.released.wait(timeout=30)
                if released and server.route.startswith("early-"):
                    viewer_id = server.viewer_id
                    policy = server.administrator.request(f"/Users/{viewer_id}")["Policy"]
                    policy["IsDisabled"] = True
                    server.administrator.request(f"/Users/{viewer_id}/Policy", "POST", policy)
                    return None
        elif server.released.wait(timeout=30):
            return None
        self.observe_response(path, query, body, 409)
        return 409

    def observe_response(self, path, query, body, status):
        parts = path.strip("/").split("/")
        if has_early_credits(self.server.route) and len(parts) == 2 and parts[0] in {"MediaSegments", "UserPlayedItems"}:
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            with self.server.lock:
                self.server.receipt["events"].append({
                    "event": "segments" if parts[0] == "MediaSegments" else "watched", "item": parts[1],
                    "status": status, "authorized": bool(token and token[1] in self.server.tokens),
                })
            return
        super().observe_response(path, query, body, status)
        if self.server.route.startswith("embedded-") and status == 200 and path.lower().endswith(".m3u8"):
            rendition = {"source": query.get("mediasourceid"), "session": query.get("playsessionid"),
                         "audio": query.get("audiostreamindex"), "subtitle": query.get("subtitlestreamindex"),
                         "method": query.get("subtitlemethod")}
            with self.server.lock:
                if rendition not in self.server.receipt["captionRoutes"]:
                    self.server.receipt["captionRoutes"].append(rendition)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--mode", choices=("accepted", "refused", "release-refused", "off", "ambiguous", "forced-only", "unavailable"),
                        required=True)
    parser.add_argument("--route", choices=TESTS | IPHONE_TESTS, default="episodes")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="tvos")
    parser.add_argument("--plugin-build", type=Path, required=True)
    parser.add_argument("--chapter-segments", type=Path)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--probe-only", action="store_true", help="Verify stock media and EDL discovery without starting Xcode")
    args = parser.parse_args()
    iphone_embedded_picker = args.platform == "iphone" and args.route == "embedded-episodes"
    if args.platform == "iphone" and args.route not in IPHONE_TESTS:
        parser.error("This playback route requires the Apple TV fixture.")
    if args.platform == "tvos" and args.route not in TESTS:
        parser.error("This playback route requires the iPhone fixture.")
    if args.mode == "forced-only" and not (args.platform == "iphone" and args.route.startswith("embedded-")):
        parser.error("The forced-only successor check uses an iPhone embedded PGS route.")
    if args.mode == "unavailable" and not args.route.startswith("embedded-"):
        parser.error("The unavailable extraction check is for embedded PGS.")
    if args.mode == "release-refused" and not iphone_embedded_picker and args.route not in EMBEDDED_NEXT_UP:
        parser.error("The encoder release check uses iPhone embedded Episodes or embedded PGS Next Up.")
    early = has_early_credits(args.route)
    if args.route.startswith("early-") and args.platform != "iphone":
        parser.error("The external PGS early routes exercise iPhone playback.")
    if early and args.chapter_segments is None:
        parser.error("Early routes require --chapter-segments.")
    if args.route in EARLY_DISMISSAL and args.mode != "accepted":
        parser.error("Use --mode accepted for the Back and default routes.")
    if early and sha256(args.chapter_segments.read_bytes()).hexdigest() != CHAPTER_SEGMENTS_SHA256:
        parser.error("Use the official ABI 12 Chapter Segments Provider 5.0.0.0 archive.")
    with TemporaryDirectory(prefix="moonfin-stock-pgs-episodes-") as temporary:
        root = Path(temporary)
        authored_media(root, args.mode, args.route)
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        if early:
            plugin = root / "config/plugins/Chapter Segments"
            plugin.mkdir()
            with ZipFile(args.chapter_segments) as archive:
                for name in ("Jellyfin.Plugin.ChapterSegments.dll", "meta.json"):
                    (plugin / name).write_bytes(archive.read(name))
        (root / "cache").mkdir()
        container = subprocess.check_output([
            "docker", "run", "--rm", "--detach", "--publish", "127.0.0.1::8096",
            "--label", f"org.moonfin.fixture=stock-{args.platform}-pgs-episodes",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly", IMAGE,
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password, administrator = prepare(address, root, args.mode, args.route)
            print(json.dumps({"stock": stock, "mode": args.mode, "route": args.route}), flush=True)
            if args.probe_only:
                return
            with ThreadingHTTPServer(("127.0.0.1", 0), EpisodePGSRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.stock = stock
                relay.viewer_id = stock["viewer"]
                relay.fixture_item = stock["first"]["id"]
                relay.administrator = administrator
                relay.mode = args.mode
                relay.route = args.route
                relay.platform = args.platform
                relay.quality_stop = None
                relay.recognizes_subtitle_reads = True
                relay.intercepted_stop = False
                relay.inline_capture = None
                relay.inline_scrub = None
                relay.released = Event()
                relay.encoder_released = Event()
                relay.lock = Lock()
                relay.tokens = set()
                relay.receipt = {"events": [], "captionRoutes": []}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                environment = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_USER": VIEWER,
                    "TEST_RUNNER_MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_USER_ID": relay.viewer_id,
                    "TEST_RUNNER_MOONFIN_TV_PGS_EPISODES_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_PGS_EPISODES_STOCK": json.dumps(stock),
                    "TEST_RUNNER_MOONFIN_TV_PGS_EPISODES_MODE": args.mode,
                })
                if args.platform == "iphone":
                    environment.update({
                        "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": f"http://127.0.0.1:{relay.server_port}",
                        "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": VIEWER,
                        "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
                        "TEST_RUNNER_MOONFIN_IPHONE_PGS_EPISODES_KEY": relay.fixture_key,
                        "TEST_RUNNER_MOONFIN_IPHONE_PGS_EPISODES_STOCK": json.dumps(stock),
                        "TEST_RUNNER_MOONFIN_IPHONE_PGS_EPISODES_MODE": args.mode,
                    })
                    scheme = "MoonfinNative"
                    tests = ["MoonfinNativeUITests/PlaybackInformationUITests/" + IPHONE_TESTS[args.route]]
                else:
                    scheme = "MoonfinNativeTV"
                    tests = [SEED, "MoonfinNativeTVUITests/PlaybackInformationUITests/" + TESTS[args.route]]
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                        "-destination", f"id={args.device}", "-jobs", "3", "-parallel-testing-enabled", "NO",
                        "-derivedDataPath", str(args.derived_data), "-resultBundlePath", str(args.result_bundle),
                        "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", *("-only-testing:" + test for test in tests),
                    ], env=environment, check=True)
                    summary = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle),
                    ]))
                    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
                finally:
                    relay.released.set()
                    relay.encoder_released.set()
                    relay.shutdown()
                    thread.join()
                    print(json.dumps(relay.receipt, sort_keys=True), flush=True)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
