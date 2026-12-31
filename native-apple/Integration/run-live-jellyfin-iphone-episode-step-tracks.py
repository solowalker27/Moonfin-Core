#!/usr/bin/env python3
"""Check stock iPhone and Apple TV Direct Play track carry through deliberate Episode transport."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
from hashlib import sha256
from http.client import HTTPConnection
from http.server import ThreadingHTTPServer
import json
import os
import re
from pathlib import Path
import runpy
import secrets
import shutil
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
from time import sleep
from urllib.parse import parse_qs, urlencode, urljoin, urlsplit
from zipfile import ZipFile

NATIVE = Path(__file__).resolve().parents[1]
STEPS = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-episode-steps.py"))
DVR = STEPS["DVR"]
IPHONE_HLS_SELECTOR = "MoonfinNativeUITests/PlaybackInformationUITests/testStockIPhoneJellyfinHLSEpisodeStepsCarryAuthorizedAudioAndPrimaryOff"
IPHONE_TEXT_SELECTORS = [
    "MoonfinNativeTests/PlaybackInformationTests/testStockIPhoneJellyfinNativeTextEpisodeStepCarryRendersExactNativeAAC",
    "MoonfinNativeUITests/PlaybackInformationUITests/testStockIPhoneJellyfinNativeTextEpisodeStepsCarryExplicitAudioAndPrimarySubtitle",
]
IPHONE_BROWSER_WEBVTT_SELECTOR = "MoonfinNativeUITests/PlaybackInformationUITests/testStockIPhoneJellyfinEpisodeBrowserCarriesExactWebVTT"
IPHONE_DIRECT_WEBVTT_SELECTOR = "MoonfinNativeUITests/PlaybackInformationUITests/testStockIPhoneJellyfinDirectEpisodeStepsCarryExactWebVTT"
IPHONE_TERMINAL_WEBVTT_SELECTOR = "MoonfinNativeUITests/PlaybackInformationUITests/testStockIPhoneJellyfinTerminalAutoplayCarriesExactWebVTT"
IPHONE_EARLY_WEBVTT_SELECTOR = "MoonfinNativeUITests/PlaybackInformationUITests/testStockIPhoneJellyfinEarlyCreditsNextUpCarriesExactWebVTT"
CHAPTER_SEGMENTS_SHA = "b8dc37e2f3522495e5a41d1d04d21506840f06d659ffe1189532d70e4aae5337"
IPHONE_HLS_SUBRIP_SELECTOR = "MoonfinNativeUITests/PlaybackInformationUITests/testStockIPhoneJellyfinHLSEpisodeStepsCarryAuthorizedAudioAndPrimarySubRip"
APPLE_TV_HLS_PGS_SELECTOR = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockAppleTVJellyfinHLSEpisodeStepsCarryAuthorizedAudioAndPrimaryPGS"
IPHONE_HLS_PGS_SELECTOR = "MoonfinNativeUITests/PlaybackInformationUITests/testStockIPhoneJellyfinHLSEpisodeStepsCarryAuthorizedAudioAndPrimaryPGS"
APPLE_TV_HLS_SUBRIP_SELECTOR = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockAppleTVJellyfinHLSEpisodeStepsCarryAuthorizedAudioAndPrimarySubRip"
APPLE_TV_HLS_SELECTOR = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockAppleTVJellyfinHLSEpisodeStepsCarryAuthorizedAudioAndPrimaryOff"
APPLE_TV_TEXT_SELECTORS = [
    STEPS["TV_SEED"],
    "MoonfinNativeTVTests/PlaybackInformationTests/testStockAppleTVJellyfinNativeTextEpisodeStepCarryRendersExactNativeAAC",
    "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockAppleTVJellyfinNativeTextEpisodeStepsCarryExplicitAudioAndPrimarySubtitle",
]
SERIES = "Carried Signals"
LIBRARY = "Episode Track Carry"
VIEWER = "episode-track-viewer"
METER_DEVICES = ("iphone-episode-step-pcm", "appletv-episode-step-pcm")
IPHONE_SELECTORS = [
    "MoonfinNativeTests/PlaybackInformationTests/testStockIPhoneJellyfinEpisodeStepCarryRendersExactNativePCMAndPrimaryOff",
    "MoonfinNativeUITests/PlaybackInformationUITests/testStockIPhoneJellyfinEpisodeStepsCarryExplicitAudioAndPrimaryOff",
]
APPLE_TV_SELECTORS = [
    STEPS["TV_SEED"],
    "MoonfinNativeTVTests/PlaybackInformationTests/testStockAppleTVJellyfinEpisodeStepCarryRendersExactNativePCMAndPrimaryOff",
    "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockAppleTVJellyfinEpisodeStepsCarryExplicitAudioAndPrimaryOff",
]
EPISODES = (
    ("Carrier One", 4, (("eng", 440, "English"), ("jpn", 720, "Japanese")), True),
    ("Carrier Two", 1, (("eng", 440, "English"), ("deu", 585, "German"), ("jpn", 910, "Japanese")), False),
    ("Carrier Three", 9, (("eng", 520, "English"), ("jpn", 980, "Japanese One"), ("jpn", 1150, "Japanese Two")), False),
)


NATIVE_TEXT_EPISODES = EPISODES[:2] + (
    ("Carrier Three", 9, (("eng", 520, "English"), ("jpn", 980, "Japanese"), ("nld", 1150, "Dutch")), False),
)
NATIVE_TEXT = (
    (("eng", "English Story", "default", "DEFAULT ENGLISH FIRST"),
     ("fra", "French Forced", "forced", "FORCED FRENCH FIRST"),
     ("spa", "Spanish Coverage", "0", "AUTHORIZED SPANISH FIRST")),
    (("spa", "Spanish Coverage", "0", "AUTHORIZED SPANISH SECOND"),
     ("eng", "English Story", "default", "DEFAULT ENGLISH SECOND"),
     ("fra", "French Forced", "forced", "FORCED FRENCH SECOND")),
    (("eng", "English Story", "default", "DEFAULT ENGLISH THIRD"),
     ("spa", "Spanish Coverage One", "0", "AMBIGUOUS SPANISH ONE"),
     ("spa", "Spanish Coverage Two", "0", "AMBIGUOUS SPANISH TWO")),
)


HLS_SUBRIP = (
    {"spa": "AUTHORIZED RIP FIRST", "fra.forced": "FORCED RIP FIRST"},
    {"spa": "AUTHORIZED RIP SECOND", "fra.forced": "FORCED RIP SECOND", "ita": "ITALIAN RIP DECOY"},
    {"spa": "AMBIGUOUS RIP ONE", "es": "AMBIGUOUS RIP TWO"},
)


DIRECT_WEBVTT = (
    {"spa.vtt": "AUTHORIZED WEBVTT FIRST", "spa.srt": "SPANISH RIP DECOY FIRST"},
    {"deu.srt": "GERMAN RIP DECOY SECOND", "eng.srt": "ENGLISH RIP DECOY SECOND",
     "spa.vtt": "AUTHORIZED WEBVTT SECOND", "spa.srt": "SPANISH RIP DECOY SECOND"},
    {"spa.vtt": "AMBIGUOUS WEBVTT A", "es.vtt": "AMBIGUOUS WEBVTT B", "spa.srt": "SPANISH RIP DECOY THIRD"},
)

DIRECT_SUBRIP = (
    {"spa.srt": "AUTHORIZED SUBRIP FIRST", "spa.vtt": "SPANISH WEBVTT DECOY FIRST"},
    {"deu.vtt": "GERMAN WEBVTT DECOY SECOND", "eng.vtt": "ENGLISH WEBVTT DECOY SECOND",
     "spa.srt": "AUTHORIZED SUBRIP SECOND", "spa.vtt": "SPANISH WEBVTT DECOY SECOND"},
    {"spa.srt": "AMBIGUOUS SUBRIP A", "es.srt": "AMBIGUOUS SUBRIP B", "spa.vtt": "SPANISH WEBVTT DECOY THIRD"},
)


HLS_PGS_TITLE = "Exact Embedded Step Bitmap"
HLS_PGS_FORCED = "Forced Episode Step Bitmap"
HLS_PGS_YELLOW = (210, 146, 17)
HLS_PGS_GREEN = (145, 34, 54)
HLS_PGS_DECOY = (114, 210, 225)
HLS_PGS = (
    ((HLS_PGS_TITLE, "0", HLS_PGS_YELLOW), (HLS_PGS_FORCED, "forced", HLS_PGS_DECOY)),
    ((HLS_PGS_FORCED, "forced", HLS_PGS_DECOY), (HLS_PGS_TITLE, "0", HLS_PGS_GREEN)),
    ((HLS_PGS_TITLE, "0", HLS_PGS_YELLOW), (HLS_PGS_TITLE, "0", HLS_PGS_GREEN)),
)


def write_media(root, *, hls=False, native_text=False, hls_subrip=False, hls_pgs=False, direct_caption=None,
                browser=False, terminal=False, credits=False):
    series = root / "media" / SERIES
    season = series / "Season 01"
    (season / "edl").mkdir(parents=True)
    (series / "tvshow.nfo").write_text(f"<tvshow><title>{SERIES}</title><year>2025</year></tvshow>\n")
    chapters = root / "chapters.txt"
    chapter_text = (
        ";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=20000\ntitle=Opening Carrier\n"
        "[CHAPTER]\nTIMEBASE=1/1000\nSTART=20000\nEND=90000\ntitle=Closing Carrier\n"
    )
    if terminal:
        chapter_text = chapter_text.replace("END=90000", "END=88000")
        chapter_text += "[CHAPTER]\nTIMEBASE=1/1000\nSTART=88000\nEND=90000\ntitle=Terminal Carrier\n"
    elif credits:
        chapter_text = chapter_text.replace("END=90000\ntitle=Closing Carrier", "END=40000\ntitle=Credits")
        chapter_text += "[CHAPTER]\nTIMEBASE=1/1000\nSTART=40000\nEND=90000\ntitle=Final Scene\n"
    chapters.write_text(chapter_text)
    caption = root / "forced.srt"
    caption.write_text("1\n00:00:00,200 --> 00:01:27,000\nAUTOMATIC CARRIER CAPTION\n")
    episodes = NATIVE_TEXT_EPISODES if native_text or hls_subrip or hls_pgs or direct_caption else EPISODES
    sidecars = DIRECT_SUBRIP if direct_caption == "subrip" else DIRECT_WEBVTT
    if browser:
        episodes = (episodes[0], episodes[2], episodes[1])
        sidecars = (sidecars[0], sidecars[2], sidecars[1])
    if hls_pgs:
        write_bitmap = runpy.run_path(str(NATIVE / "Integration/run-silo-bitmap-subtitle-fixture.py"))["write_bitmap"]
    for ordinal, (title, opening, audio, has_chapters) in enumerate(episodes, 1):
        stem = season / f"{SERIES} S01E{ordinal:02}"
        source = ["-f", "lavfi", "-i", f"color=c=0x{(23 * ordinal):02x}262f:size=320x180:rate=24:duration=90"]
        mapping = ["-map", "0:v"]
        tracks = []
        for offset, (language, frequency, name) in enumerate(audio):
            source += ["-f", "lavfi", "-i", f"sine=frequency={frequency}:sample_rate=48000:duration=90"]
            mapping += ["-map", f"{offset + 1}:a"]
            tracks += [f"-metadata:s:a:{offset}", f"language={language}", f"-metadata:s:a:{offset}", f"handler_name={name}",
                       f"-disposition:a:{offset}", "default" if offset == 0 else "0"]
            if hls:
                tracks += [f"-metadata:s:a:{offset}", f"title={name}"]
        caption_input = len(audio) + 1
        caption_options = []
        if native_text:
            rows = NATIVE_TEXT[ordinal - 1]
            for index, (language, name, disposition, cue) in enumerate(rows):
                native_caption = root / f"episode-{ordinal}-caption-{index}.srt"
                native_caption.write_text(f"1\n00:00:00,200 --> 00:01:27,000\n{cue}\n")
                source += ["-i", str(native_caption)]
                mapping += ["-map", f"{caption_input + index}:s"]
                caption_options += [f"-metadata:s:s:{index}", f"language={language}", f"-metadata:s:s:{index}",
                                    f"handler_name={name}", f"-disposition:s:{index}", disposition]
            chapter_input = caption_input + len(rows)
        elif hls_pgs:
            rows = HLS_PGS[ordinal - 1]
            for index, (name, disposition, color) in enumerate(rows):
                bitmap = root / f"episode-{ordinal}-bitmap-{index}.sup"
                write_bitmap(bitmap, display_times=(0.25, 3, 8, 15, 20, 26, 35), clear_time=86, color=color)
                source += ["-f", "sup", "-i", str(bitmap)]
                mapping += ["-map", f"{caption_input + index}:s"]
                caption_options += [f"-metadata:s:s:{index}", "language=spa", f"-metadata:s:s:{index}",
                                    f"title={name}", f"-disposition:s:{index}", disposition]
            chapter_input = caption_input + len(rows)
        else:
            source += ["-i", str(caption)]
            mapping += ["-map", f"{caption_input}:s"]
            caption_options = ["-metadata:s:s:0", "language=eng", "-metadata:s:s:0", "handler_name=Automatic English",
                               "-disposition:s:0", "default+forced"]
            chapter_input = caption_input + 1
        if has_chapters:
            source += ["-f", "ffmetadata", "-i", str(chapters)]
        subprocess.run([
            "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", *source, *mapping,
            "-map_chapters", str(chapter_input) if has_chapters else "-1",
            "-c:v", "mpeg4" if hls else "libx264", *([] if hls else ["-preset", "ultrafast"]), "-g", "24", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-c:s", "copy" if hls_pgs else ("srt" if hls else "mov_text"), *tracks, *caption_options,
            *([] if hls else ["-movflags", "+faststart"]), str(stem.with_suffix(".mkv" if hls else ".mp4")),
        ], check=True)
        stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{title}</title><season>1</season><episode>{ordinal}</episode>"
            f"<aired>2025-01-{ordinal:02}</aired></episodedetails>\n")
        (season / "edl" / f"{stem.name}.edl").write_text(f"0 {opening} 0\n" + ("14 19 0\n" if has_chapters else ""))
        if hls_subrip:
            for extension, cue in HLS_SUBRIP[ordinal - 1].items():
                (season / f"{stem.name}.{extension}.srt").write_text(f"1\n00:00:00,200 --> 00:01:27,000\n{cue}\n")
        if direct_caption:
            for suffix, cue in sidecars[ordinal - 1].items():
                if suffix.endswith(".vtt"):
                    text = f"WEBVTT\n\n00:00.200 --> 01:27.000\n{cue}\n"
                else:
                    text = f"1\n00:00:00,200 --> 00:01:27,000\n{cue}\n"
                (season / f"{stem.name}.{suffix}").write_text(text)


def prepare(address, *, hls=False, native_text=False, hls_subrip=False, hls_pgs=False, direct_caption=None,
            browser=False, terminal=False, credits=False):
    administrator = DVR["Jellyfin"](address)
    DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
    version = administrator.request("/System/Info/Public")["Version"]
    assert version.startswith("12.4.")
    password = secrets.token_urlsafe(18)
    administrator.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    assert not login["User"]["Policy"]["IsAdministrator"]
    owner = login["User"]["Id"]
    viewer.authorization += f', Token="{login["AccessToken"]}"'
    if hls:
        config = viewer.request("/Users/Me")["Configuration"]
        config.update(AudioLanguagePreference="eng")
        viewer.request("/Users/Configuration", "POST", config)
    administrator.add_library(LIBRARY, "tvshows", "/media")
    administrator.request("/Library/Refresh", "POST")
    for _ in range(45):
        indexed = viewer.request(f"/Users/{owner}/Items?Recursive=true&IncludeItemTypes=Episode&Fields=MediaSources")
        episodes = {row["IndexNumber"]: row for row in indexed["Items"]
                    if row.get("SeriesName") == SERIES and isinstance(row.get("IndexNumber"), int)}
        if set(episodes) == {1, 2, 3} and all(row.get("MediaSources") for row in episodes.values()):
            break
        sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index all three authored episodes.")
    records = []
    fixture_episodes = NATIVE_TEXT_EPISODES if native_text or hls_subrip or hls_pgs or direct_caption else EPISODES
    sidecars = DIRECT_SUBRIP if direct_caption == "subrip" else DIRECT_WEBVTT
    if browser:
        fixture_episodes = (fixture_episodes[0], fixture_episodes[2], fixture_episodes[1])
        sidecars = (sidecars[0], sidecars[2], sidecars[1])
    for ordinal, (title, opening, audio, has_chapters) in enumerate(fixture_episodes, 1):
        item = episodes[ordinal]["Id"]
        detail = viewer.request(f"/Users/{owner}/Items/{item}?Fields=MediaSources,Chapters")
        source, = detail["MediaSources"]
        assert detail["Id"] == source["Id"] == item and detail["Type"] == "Episode" and detail["Name"] == title
        tracks = [row for row in source["MediaStreams"] if row.get("Type") == "Audio"]
        assert source["Container"] == ("mkv" if hls else "mp4")
        assert [row["Language"] for row in tracks] == [language for language, _, _ in audio]
        assert all(row["Codec"] == "aac" and row["Profile"] == "LC" and row.get("IsExternal") is False for row in tracks)
        subtitle_codecs = {"pgssub", "pgs", "hdmv_pgs_subtitle"} if hls_pgs else ({"srt", "subrip"} if hls else {"mov_text"})
        captions = [row for row in source["MediaStreams"] if row.get("Type") == "Subtitle"
                    and (row.get("Codec") or "").lower() in subtitle_codecs]
        if native_text:
            assert all(caption.get("IsExternal") is False for caption in captions)
            expected = NATIVE_TEXT[ordinal - 1]
            assert [(caption.get("Language"), caption.get("Title"), caption.get("IsForced")) for caption in captions] == [
                (language, name, disposition == "forced") for language, name, disposition, _ in expected
            ]
            caption = next(row for row in captions if row["IsDefault"] is True)
        elif hls_subrip:
            caption, = (row for row in captions if row["IsExternal"] is False)
            external = [row for row in captions if row["IsExternal"] is True]
            spanish = [row for row in external if row["Language"] == "spa" and not row["IsForced"]]
            assert len(external) == len(HLS_SUBRIP[ordinal - 1]) and len(spanish) == (2 if ordinal == 3 else 1)
        elif hls_pgs:
            assert all(row.get("Language") == "spa" and row.get("IsExternal") is False for row in captions)
            assert [(row.get("Title"), row.get("IsForced")) for row in captions] == [
                (name, disposition == "forced") for name, disposition, _ in HLS_PGS[ordinal - 1]
            ], [(row.get("Index"), row.get("Type"), row.get("Codec"), row.get("Title"), row.get("IsForced")) for row in source["MediaStreams"]]
            full = [row for row in captions if not row["IsForced"]]
            assert len(full) == (2 if ordinal == 3 else 1)
            caption = full[0]
        else:
            caption, = captions
            assert caption.get("IsExternal") is False and caption.get("IsDefault") is True
        expected_chapters = [0, 200_000_000] if has_chapters else []
        if terminal and has_chapters:
            expected_chapters.append(880_000_000)
        if credits and has_chapters:
            expected_chapters.append(400_000_000)
        assert [row["StartPositionTicks"] for row in (detail.get("Chapters") or [])] == expected_chapters
        edl = viewer.request(f"/Plugins/Edl/ByItem/{item}?" + urlencode({"mediaSourceId": source["Id"]}))
        assert edl.decode().splitlines() == [f"0 {opening} 0"] + (["14 19 0"] if has_chapters else [])
        records.append({"item": item, "source": source["Id"], "title": title, "opening": opening * 10_000_000,
                        "primary": caption["Index"], "audio": [{"index": row["Index"], "language": language,
                        "name": row["DisplayTitle"], "tone": frequency} for row, (language, frequency, _) in zip(tracks, audio)]})
        if terminal or credits:
            records[-1]["runtime"] = detail["RunTimeTicks"]
        if hls_subrip:
            records[-1]["subRipIndices"] = [row["Index"] for row in spanish]
        if hls_pgs:
            records[-1]["bitmapIndices"] = [row["Index"] for row in full]
        if direct_caption:
            spanish = [track for track in source["MediaStreams"] if track["Type"] == "Subtitle"
                       and track["IsExternal"] is True and track["Language"] == "spa" and not track["IsForced"]]
            subrip = direct_caption == "subrip"
            codecs = {"srt", "subrip"} if subrip else {"vtt", "webvtt"}
            decoy_codecs = {"vtt", "webvtt"} if subrip else {"srt", "subrip"}
            matches = [track for track in spanish if track["Codec"] in codecs]
            decoy, = [track for track in spanish if track["Codec"] in decoy_codecs]
            ambiguous_ordinal = 2 if browser else 3
            assert len(matches) == (2 if ordinal == ambiguous_ordinal else 1)
            for track in matches:
                index = track["Index"]
                assert index != decoy["Index"] and track["Path"].endswith(".srt" if subrip else ".vtt")
                assert [row for row in source["MediaStreams"] if row["Index"] == index] == [track]
                payload = viewer.request(f"/Videos/{item}/{item}/Subtitles/{index}/Stream.js")
                cue, = (json.loads(payload) if isinstance(payload, bytes) else payload)["TrackEvents"]
                assert cue["StartPositionTicks"] == 2_000_000 and cue["EndPositionTicks"] == 870_000_000
                assert cue["Text"] in sidecars[ordinal - 1].values() and "DECOY" not in cue["Text"]
            prefix = "subRip" if subrip else "webVTT"
            records[-1][prefix + "Indices"] = [row["Index"] for row in matches]
            records[-1][prefix + "Title"] = matches[0]["DisplayTitle"]
    if credits:
        task, = (entry for entry in administrator.request("/ScheduledTasks") if entry["Name"] == "Media Segment Scan")
        administrator.request(f"/ScheduledTasks/Running/{task['Id']}", "POST")
        first = records[0]
        for _ in range(45):
            markers = viewer.request(f"/MediaSegments/{first['item']}")["Items"]
            outros = [row for row in markers if row["Type"] == "Outro" and row["ItemId"] == first["item"]]
            if outros:
                break
            sleep(1)
        else:
            raise RuntimeError("Chapter Segments did not publish the exact first episode’s Outro.")
        marker, = outros
        assert (marker["StartTicks"], marker["EndTicks"]) == (200_000_000, 400_000_000)
        first.update(creditsStart=marker["StartTicks"], creditsEnd=marker["EndTicks"])
    if direct_caption:
        successor = records[2 if browser else 1]
        prefix = "subRip" if direct_caption == "subrip" else "webVTT"
        assert records[0][prefix + "Indices"] != successor[prefix + "Indices"]
        assert records[0][prefix + "Title"] == successor[prefix + "Title"]
    assert records[0]["audio"][-1]["index"] != records[1]["audio"][-1]["index"]
    series, = {row["SeriesId"] for row in episodes.values()}
    library, = [entry["Id"] for entry in viewer.request(f"/Users/{owner}/Views")["Items"] if entry["Name"] == LIBRARY]
    seasons = viewer.request(f"/Shows/{series}/Seasons?UserId={owner}")["Items"]
    season, = [entry["Id"] for entry in seasons if entry.get("IndexNumber") == 1]
    return {"viewer": owner, "title": SERIES, "series": series, "season": season, "library": library,
            "episodes": records, "version": version}, password


class CarryRelay(STEPS["EpisodeStepRelay"]):
    def is_meter(self, query):
        authorization = self.headers.get("Authorization", "")
        return any(query.get("deviceid") == device or f'DeviceId="{device}"' in authorization for device in METER_DEVICES)

    def request_rejection(self, path, query, body):
        if self.is_meter(query):
            return None
        return super().request_rejection(path, query, body)

    def observe_response(self, path, query, body, status):
        server = self.server
        meter = self.is_meter(query)
        parts = path.strip("/").split("/")
        entry = None
        if self.command == "GET" and len(parts) == 4 and parts[:3] == ["Users", server.viewer_id, "Items"]:
            if query.get("fields", "").lower() == "mediasources":
                entry = {"event": "approval", "item": parts[-1]}
        if meter:
            if self.command == "POST" and path in {"/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"}:
                report = json.loads(body)
                entry = {"event": {"/Sessions/Playing": "start", "/Sessions/Playing/Progress": "progress",
                                   "/Sessions/Playing/Stopped": "stop"}[path],
                         "item": report.get("ItemId"), "source": report.get("MediaSourceId"),
                         "session": report.get("PlaySessionId"), "position": report.get("PositionTicks"),
                         "method": report.get("PlayMethod")}
            if self.command == "GET" and parts[:3] == ["Plugins", "Edl", "ByItem"]:
                entry = {"event": "edl", "item": parts[-1], "source": query.get("mediasourceid")}
            if len(parts) == 3 and parts[0] == "Items" and parts[-1] == "PlaybackInfo":
                entry = {"event": "negotiate", "item": parts[1], "audio": json.loads(body).get("AudioStreamIndex")}
            if self.command == "GET" and len(parts) >= 3 and parts[0].lower() == "videos":
                entry = {"event": "stream", "item": parts[1]}
        if entry is not None:
            with server.lock:
                server.receipt["meter" if meter else "transport"].append(
                    dict(entry, authorized=self.authenticated(query), status=status))
        if not meter and entry is None:
            super().observe_response(path, query, body, status)


class NativeTextCarryRelay(CarryRelay):
    def observe_response(self, path, query, body, status):
        parts = path.strip("/").split("/")
        if self.command == "GET" and len(parts) in (6, 7) and parts[0].lower() == "videos" and parts[3].lower() == "subtitles":
            with self.server.lock:
                self.server.receipt["transport"].append(dict(
                    event="subtitleRead", item=parts[1], source=parts[2], subtitleIndex=int(parts[4]),
                    subtitleRoute=parts[-1], status=status, authorized=self.authenticated(query),
                ))
            return
        super().observe_response(path, query, body, status)


class TerminalWebVTTCarryRelay(NativeTextCarryRelay):
    refuses_first_stop = True

    def request_rejection(self, path, query, body):
        if self.command != "POST" or path != "/Sessions/Playing/Stopped" or not self.authenticated(query):
            return None
        server = self.server
        first = server.stock["episodes"][0]
        report = json.loads(body)
        if (report["ItemId"], report["MediaSourceId"]) != (first["item"], first["source"]):
            return None
        with server.lock:
            original = next((event for event in server.receipt["transport"] if event["event"] == "start"
                             and event["session"] == report["PlaySessionId"] and event["item"] == first["item"]), None)
            if original is None or server.attempts >= 2:
                return None
            server.attempts += 1
            attempt = server.attempts
            server.released.clear()
            server.receipt["transport"].append(dict(original, event="stopPending", status=0, position=report["PositionTicks"]))
        if not server.released.wait(timeout=40) or (self.refuses_first_stop and attempt == 1):
            self.observe_response(path, query, body, 409)
            return 409
        return None


class EarlyCreditsWebVTTCarryRelay(TerminalWebVTTCarryRelay):
    refuses_first_stop = False


class HLSCarryRelay(CarryRelay):
    def request_rejection(self, path, query, body):
        if not self.authenticated(query):
            return None
        server = self.server
        first = server.stock["episodes"][0]
        with server.lock:
            originals = [row for row in server.receipt["transport"] if row["event"] == "start" and row["item"] == first["item"]]
            original = originals[1] if len(originals) > 1 else None
        if not original:
            return None
        if self.command == "POST" and path == "/Sessions/Playing/Stopped":
            report = json.loads(body)
            if (report["ItemId"], report["MediaSourceId"], report["PlaySessionId"]) != (first["item"], first["source"], original["session"]):
                return None
            with server.lock:
                server.attempts += 1
                attempt = server.attempts
                if attempt == 2:
                    server.receipt["transport"].append(dict(original, event="stopPending", status=0, position=report["PositionTicks"]))
            if attempt == 1 or (attempt == 2 and not server.released.wait(timeout=24)):
                self.observe_response(path, query, body, 409)
                return 409
        if self.command == "DELETE" and path == "/Videos/ActiveEncodings" and query.get("playsessionid") == original["session"]:
            with server.lock:
                server.receipt["transport"].append(dict(original, event="encoderPending", status=0))
            if not server.encoder_released.wait(timeout=24):
                self.observe_response(path, query, body, 409)
                return 409
        return None

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
        source, session = query.get("mediasourceid"), query.get("playsessionid")
        server = self.server
        if status == 200 and body.startswith(b"#EXTM3U") and source and session and self.authenticated(query):
            episode = next((row for row in server.stock["episodes"] if row["source"] == source), None)
            if episode:
                lines = body.decode().splitlines()
                segments = []
                elapsed, duration = 0.0, None
                for line in lines:
                    if line.startswith("#EXTINF:"):
                        duration = float(line.removeprefix("#EXTINF:").split(",", 1)[0])
                    elif duration is not None and line and not line.startswith("#"):
                        segments.append((elapsed, line))
                        elapsed += duration
                        duration = None
                if segments:
                    event = dict(event="rendition", item=episode["item"], source=source, session=session, authorized=True,
                                 status=status, audioIndex=int(query.get("audiostreamindex", "-1")),
                                 subtitleIndex=int(query.get("subtitlestreamindex", "0")),
                                 encodesSubtitles=query.get("subtitlemethod", "").lower() == "encode",
                                 alternateGroups=sum(line.startswith("#EXT-X-MEDIA:") and "TYPE=AUDIO" in line for line in lines))
                    with server.lock:
                        if session not in server.sampled:
                            server.sampled.add(session)
                            server.receipt["transport"].append(event)
                            init = next((match[1] for line in lines if line.startswith("#EXT-X-MAP:")
                                         and (match := re.search(r'URI="([^"]+)"', line))), None)
                            authorization = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
                            token = authorization[1] if authorization else query["api_key"]
                            server.samples.submit(self.sample, self.path, event, token, init, segments)
        return super().reply(status, body, content_type, headers)

    def sample(self, playlist, event, token, init, segments):
        server = self.server

        def read(relative):
            target = urlsplit(urljoin(server.upstream.geturl() + playlist, relative))
            if (target.scheme, target.netloc) != (server.upstream.scheme, server.upstream.netloc):
                raise ValueError("Stock HLS segment escaped its exact origin.")
            connection = HTTPConnection(target.hostname, target.port, timeout=8)
            try:
                connection.request("GET", target.path + ("?" + target.query if target.query else ""), headers={"X-Emby-Token": token})
                response = connection.getresponse()
                if response.status != 200:
                    raise ValueError("Stock did not deliver the exact authored HLS segment.")
                return response.read()
            finally:
                connection.close()

        start = None
        for _ in range(80):
            with server.lock:
                start = next((row for row in server.receipt["transport"] if row["event"] == "start"
                              and row["session"] == event["session"] and row["source"] == event["source"] and row["authorized"]), None)
            if start:
                break
            sleep(0.15)
        if not start:
            return
        position = (start["position"] or 0) / 10_000_000
        current = max((index for index, (time, _) in enumerate(segments) if time <= position), default=0)
        for attempt in range(server.pcm_sample_attempts):
            if attempt:
                sleep(0.3)
            try:
                header = read(init) if init else b""
            except (OSError, ValueError, subprocess.CalledProcessError):
                continue
            for _, segment in segments[current:current + 2 + attempt]:
                try:
                    frequency = server.frequency(header + read(segment))
                except (OSError, ValueError, subprocess.CalledProcessError):
                    continue
                with server.lock:
                    server.receipt["transport"].append(dict(event, event="pcm", frequency=frequency))
                return
        if server.pcm_sample_attempts > 1:
            print(f"Stock audio sample unavailable at {position:.3f}s for exact audio index {event['audioIndex']}.", flush=True)


class HLSCaptionCarryRelay(HLSCarryRelay):
    def observe_response(self, path, query, body, status):
        parts = path.strip("/").split("/")
        if self.command == "GET" and len(parts) in (6, 7) and parts[0].lower() == "videos" and parts[3].lower() == "subtitles":
            with self.server.lock:
                self.server.receipt["transport"].append(dict(
                    event="subtitleRead", item=parts[1], source=parts[2], subtitleIndex=int(parts[4]),
                    status=status, authorized=self.authenticated(query),
                ))
            return
        super().observe_response(path, query, body, status)


def verify(args, address, stock, password):
    if args.early_webvtt or args.direct_subrip == "credits":
        relay_type = EarlyCreditsWebVTTCarryRelay
    elif args.terminal_webvtt or args.direct_subrip == "terminal":
        relay_type = TerminalWebVTTCarryRelay
    elif args.hls_subrip or args.hls_pgs:
        relay_type = HLSCaptionCarryRelay
    elif args.hls:
        relay_type = HLSCarryRelay
    elif args.native_text or args.direct_webvtt or args.browser_webvtt or args.direct_subrip:
        relay_type = NativeTextCarryRelay
    else:
        relay_type = CarryRelay
    with ExitStack() as cleanup:
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), relay_type))
        if args.hls:
            relay.frequency = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-hls-audio.py"))["frequency"]
            relay.samples = cleanup.enter_context(ThreadPoolExecutor(max_workers=2))
            relay.sampled = set()
            # A parked Apple TV replacement can publish its playlist before all neighboring segments are readable.
            relay.pcm_sample_attempts = 3 if args.apple_tv and args.hls_pgs else 1

        relay.upstream, relay.viewer_id, relay.stock = urlsplit(address), stock["viewer"], stock
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens, relay.lock, relay.released, relay.encoder_released = set(), Lock(), Event(), Event()
        relay.attempts = 0
        relay.receipt = {"transport": [], "meter": [], "stock": {key: value for key, value in stock.items() if key != "viewer"}}
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        if args.apple_tv and args.hls_pgs:
            selectors = [STEPS["TV_SEED"], APPLE_TV_HLS_PGS_SELECTOR]
            fixture_key = "MOONFIN_TV_HLS_PGS_EPISODE_STEP_CARRY"
        elif args.apple_tv and args.hls_subrip:
            selectors = [STEPS["TV_SEED"], APPLE_TV_HLS_SUBRIP_SELECTOR]
            fixture_key = "MOONFIN_TV_HLS_SUBRIP_EPISODE_STEP_CARRY"
        elif args.apple_tv and args.native_text:
            selectors = APPLE_TV_TEXT_SELECTORS
            fixture_key = "MOONFIN_TV_NATIVE_TEXT_EPISODE_STEP_CARRY"
        elif args.apple_tv:
            selectors = [STEPS["TV_SEED"], APPLE_TV_HLS_SELECTOR] if args.hls else APPLE_TV_SELECTORS
            fixture_key = "MOONFIN_TV_HLS_EPISODE_STEP_CARRY" if args.hls else "MOONFIN_TV_EPISODE_STEP_CARRY"
        elif args.hls_pgs:
            selectors = [IPHONE_HLS_PGS_SELECTOR]
            fixture_key = "MOONFIN_IPHONE_HLS_PGS_EPISODE_STEP_CARRY"
        elif args.hls_subrip:
            selectors = [IPHONE_HLS_SUBRIP_SELECTOR]
            fixture_key = "MOONFIN_IPHONE_HLS_SUBRIP_EPISODE_STEP_CARRY"
        elif args.direct_subrip:
            suffix = {"steps": "EpisodeSteps", "browser": "EpisodesPicker", "terminal": "TerminalNextUp",
                      "credits": "CreditsNextUp"}[args.direct_subrip]
            selectors = [f"MoonfinNativeUITests/PlaybackInformationUITests/testStockIPhoneJellyfinDirectSubRip{suffix}"]
            fixture_key = "MOONFIN_IPHONE_DIRECT_SUBRIP_CARRY"
        elif args.early_webvtt:
            selectors = [IPHONE_EARLY_WEBVTT_SELECTOR]
            fixture_key = "MOONFIN_IPHONE_DIRECT_WEBVTT_EARLY_CREDITS"
        elif args.terminal_webvtt:
            selectors = [IPHONE_TERMINAL_WEBVTT_SELECTOR]
            fixture_key = "MOONFIN_IPHONE_DIRECT_WEBVTT_TERMINAL_AUTOPLAY"
        elif args.browser_webvtt:
            selectors = [IPHONE_BROWSER_WEBVTT_SELECTOR]
            fixture_key = "MOONFIN_IPHONE_DIRECT_WEBVTT_EPISODE_BROWSER"
        elif args.direct_webvtt:
            selectors = [IPHONE_DIRECT_WEBVTT_SELECTOR]
            fixture_key = "MOONFIN_IPHONE_DIRECT_WEBVTT_EPISODE_STEP_CARRY"
        elif args.native_text:
            selectors = IPHONE_TEXT_SELECTORS
            fixture_key = "MOONFIN_IPHONE_NATIVE_TEXT_EPISODE_STEP_CARRY"
        else:
            selectors = [IPHONE_HLS_SELECTOR] if args.hls else IPHONE_SELECTORS
            fixture_key = "MOONFIN_IPHONE_HLS_EPISODE_STEP_CARRY" if args.hls else "MOONFIN_IPHONE_EPISODE_STEP_CARRY"
        scheme = "MoonfinNativeTV" if args.apple_tv else "MoonfinNative"
        env = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": f"http://127.0.0.1:{relay.server_port}",
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": VIEWER,
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_KEY": relay.fixture_key,
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED": stock["library"],
            "TEST_RUNNER_" + fixture_key: json.dumps(relay.receipt["stock"]),
        })
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                "-destination", f"id={args.device}", "-jobs", "3", "-parallel-testing-enabled", "NO",
                "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-derivedDataPath", str(args.derived_data), "-resultBundlePath", str(args.result_bundle),
                *("-only-testing:" + selector for selector in selectors),
            ], env=env, check=True)
            result = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle),
            ]))
            assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (len(selectors), 0, 0)
        finally:
            relay.released.set()
            relay.encoder_released.set()
            relay.shutdown()
            thread.join()
            args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", nargs="?")
    parser.add_argument("--apple-tv", action="store_true")
    parser.add_argument("--hls", action="store_true")
    parser.add_argument("--native-text", action="store_true")
    captions = parser.add_mutually_exclusive_group()
    captions.add_argument("--hls-subrip", action="store_true")
    captions.add_argument("--hls-pgs", action="store_true")
    captions.add_argument("--direct-webvtt", action="store_true")
    captions.add_argument("--browser-webvtt", action="store_true")
    captions.add_argument("--terminal-webvtt", action="store_true")
    captions.add_argument("--early-webvtt", action="store_true")
    captions.add_argument("--direct-subrip", choices=("steps", "browser", "terminal", "credits"))
    parser.add_argument("--chapter-segments", type=Path)
    parser.add_argument("--plugin-build", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    parser.add_argument("--receipt", type=Path)
    args = parser.parse_args()
    if args.hls_pgs and not args.hls:
        parser.error("Embedded PGS step carry uses clean HLS.")
    if args.hls_subrip and not args.hls:
        parser.error("External SubRip step carry uses clean HLS.")
    direct_webvtt = args.direct_webvtt or args.browser_webvtt or args.terminal_webvtt or args.early_webvtt
    direct_caption = "subrip" if args.direct_subrip else "webvtt" if direct_webvtt else None
    browser = args.browser_webvtt or args.direct_subrip == "browser"
    terminal = args.terminal_webvtt or args.direct_subrip == "terminal"
    credits = args.early_webvtt or args.direct_subrip == "credits"
    if direct_caption and (args.apple_tv or args.hls or args.native_text):
        parser.error("The selected external caption case covers only iPhone Direct Play.")
    if credits and (args.chapter_segments is None or not args.chapter_segments.is_file()
                             or sha256(args.chapter_segments.read_bytes()).hexdigest() != CHAPTER_SEGMENTS_SHA):
        parser.error("Credits cases require the official Chapter Segments Provider 5.0.0.0 archive.")
    if args.native_text and args.hls:
        parser.error("Native text step carry uses Direct Play.")
    if args.device and (not args.derived_data or not args.result_bundle or args.result_bundle.exists()
                        or not args.receipt or args.receipt.exists()):
        parser.error("The simulator requires DerivedData and fresh result and receipt paths.")
    with TemporaryDirectory(prefix="moonfin-stock-iphone-episode-step-tracks-") as temporary:
        root = Path(temporary)
        write_media(root, hls=args.hls, native_text=args.native_text, hls_subrip=args.hls_subrip,
                    hls_pgs=args.hls_pgs, direct_caption=direct_caption, browser=browser,
                    terminal=terminal, credits=credits)
        (root / "cache").mkdir()
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        if credits:
            directory = root / "config/plugins/chapter-segments"
            directory.mkdir()
            with ZipFile(args.chapter_segments) as archive:
                for filename in ("Jellyfin.Plugin.ChapterSegments.dll", "meta.json"):
                    (directory / filename).write_bytes(archive.read(filename))
        container = subprocess.check_output([
            "docker", "run", "--rm", "--detach", "--pull=never", "--publish", "127.0.0.1::8096",
            *(["--label", "org.moonfin.fixture=iphone-direct-subrip-carry"] if args.direct_subrip else
              ["--label", "org.moonfin.fixture=iphone-credits-webvtt"] if args.early_webvtt else []),
            *(argument for directory in ("media", "cache", "config") for argument in
              ("--mount", f"type=bind,source={root / directory},target=/{directory}")),
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = prepare(address, hls=args.hls, native_text=args.native_text, hls_subrip=args.hls_subrip,
                    hls_pgs=args.hls_pgs, direct_caption=direct_caption, browser=browser,
                    terminal=terminal, credits=credits)
            print(json.dumps({key: stock[key] for key in ("series", "version", "episodes")}, sort_keys=True), flush=True)
            if args.device:
                verify(args, address, stock, password)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
