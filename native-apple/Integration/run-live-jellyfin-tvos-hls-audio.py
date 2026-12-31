#!/usr/bin/env python3
"""Verify native audio selection on one rendition of an authorized stock Jellyfin encode."""

import argparse
from array import array
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from http.client import HTTPConnection
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import shutil
import socket
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
from time import sleep
from urllib.parse import parse_qs, urlencode, urljoin, urlsplit
from zipfile import ZipFile

NATIVE = Path(__file__).resolve().parents[1]
DIAGNOSTICS = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-playback-info.py"))
DVR = DIAGNOSTICS["DVR"]
LIBRARY = "HLS Audio Stock Library"
TITLE = "HLS Audio Stock Feature"
VIEWER = "HLS Audio Stock Viewer"
EDITION = "01 Verified Audio"
DECOY = "02 Other Audio"
CAPTION = "Authorized edition caption"
DECOY_CAPTION = "Other edition caption"
NEXT_CAPTION = "Authorized successor sidecar"
EMBEDDED_SRT_DECOY = "Embedded subtitle must stay hidden"
EMBEDDED_PGS = "Exact Embedded Audio Switch Bitmap"
FORCED_PGS = "Forced Audio Switch Bitmap"
EDL = "0 4 0\n14 16 0\n"
EPISODE_EDL = "0 7 0\n14 16 0\n"
SERIES = "HLS Audio Stock Series"
EPISODE = "HLS Audio Stock Episode"
OTHER_EPISODE_EDITION = "HLS Audio Stock Alternate Episode Edition"
SIBLING = "HLS Audio Stock Neighbor"
SEED = DIAGNOSTICS["LIBRARY"]["TV_LIBRARY_CARD_PLAY_SEED"]
TEST = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockAppleTVChoosesCurrentJellyfinHLSServerAudio"
IPHONE_TEST = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneSwitchesHLSAudioOnTheSelectedEdition"
ENGLISH = ("eng", "English", "default")
JAPANESE = ("jpn", "Japanese", "0")
EARLY_CREDITS = (18, 36)
CHAPTER_SEGMENTS_SHA256 = "b8dc37e2f3522495e5a41d1d04d21506840f06d659ffe1189532d70e4aae5337"


def write_cut(stem, tones, nfo, edl, text="Caption decoy", end="00:00:36,000", *, seconds=96,
              tracks=(ENGLISH, JAPANESE), bitmaps=(), chapters=None, embedded_srt=None, video_codec="libx264"):
    assert len(tones) == len(tracks)
    subtitles = [(path, title, disposition, "sup", "spa") for path, title, disposition in bitmaps]
    if embedded_srt:
        subtitles.append((embedded_srt, "English", "0", "srt", "eng"))
    chapter_input = ["-f", "ffmetadata", "-i", str(chapters)] if chapters else []
    chapter_map = ["-map_chapters", str(1 + len(tones) + len(subtitles))] if chapters else []
    subprocess.run([
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-threads", "2",
        "-f", "lavfi", "-i", f"color=c=navy:s=640x360:r=24:d={seconds}",
        *(value for tone in tones for value in ("-f", "lavfi", "-i", f"sine=frequency={tone}:duration={seconds}")),
        *(value for path, _, _, codec, _ in subtitles for value in ("-f", codec, "-i", str(path))),
        *chapter_input,
        "-map", "0:v:0",
        *(value for number in range(1, len(tones) + 1) for value in ("-map", f"{number}:a:0")),
        *(value for index, (_, title, disposition, _, language) in enumerate(subtitles) for value in (
            "-map", f"{len(tones) + index + 1}:s:0", f"-metadata:s:s:{index}", f"language={language}",
            f"-metadata:s:s:{index}", f"title={title}", f"-disposition:s:{index}", disposition,
        )),
        *(value for index, (language, name, disposition) in enumerate(tracks) for value in (
            f"-metadata:s:a:{index}", f"language={language}", f"-metadata:s:a:{index}", f"title={name} Signal",
            f"-disposition:a:{index}", disposition,
        )),
        *chapter_map,
        "-c:v", video_codec, "-pix_fmt", "yuv420p",
        *(("-preset", "ultrafast") if video_codec == "libx264" else ("-q:v", "6")),
        "-c:a", "aac", "-c:s", "copy",
        str(stem.with_suffix(".mkv")),
    ], check=True)
    stem.with_suffix(".nfo").write_text(nfo + "\n")
    if not bitmaps and text is not None:
        stem.with_suffix(".en.srt").write_text(f"1\n00:00:04,000 --> {end}\n{text}\n")
    (stem.parent / "edl" / (stem.name + ".edl")).write_text(edl)


def write_switch_bitmaps(root):
    write_bitmap = runpy.run_path(str(NATIVE / "Integration/run-silo-bitmap-subtitle-fixture.py"))["write_bitmap"]
    selected, other, forced = (root / name for name in ("selected.sup", "other.sup", "forced.sup"))
    yellow, green = root / "before-cut.sup", root / "after-cut.sup"
    write_bitmap(yellow, display_times=(3.6, 6, 8, 10, 12), clear_time=13.9)
    write_bitmap(green, display_times=(15.8, 18, 20, 22, 24), clear_time=40, color=(145, 34, 54))
    selected.write_bytes(yellow.read_bytes() + green.read_bytes())
    write_bitmap(other, display_times=(3.7,), clear_time=18, color=(114, 210, 225))
    write_bitmap(forced, display_times=(3.8,), clear_time=13, color=(145, 34, 54))
    forced_track = (forced, FORCED_PGS, "forced")
    return {
        EDITION: ((selected, EMBEDDED_PGS, "0"), forced_track),
        DECOY: ((other, EMBEDDED_PGS, "0"), forced_track),
    }


def create_media(root, with_srt=False, *, with_pgs=False):
    folder = root / "media" / f"{TITLE} (2025)"
    (folder / "edl").mkdir(parents=True)
    bitmaps = write_switch_bitmaps(root) if with_pgs else {}
    for edition, tones in ((EDITION, (440, 880)), (DECOY, (620, 1040))):
        text = (CAPTION if edition == EDITION else DECOY_CAPTION) if with_srt else "Caption decoy"
        end = "00:00:13,000" if with_srt else "00:00:36,000"
        write_cut(folder / f"{folder.name} - {edition}", tones,
                  f"<movie><title>{TITLE}</title><year>2025</year></movie>", EDL, text, end,
                  bitmaps=bitmaps.get(edition, ()))


def create_episode_media(root, *, next_episode=False, ambiguous=False, ambiguous_bitmap=False, with_srt=False,
                         with_pgs=False, early_credits=False, missing_srt=False, canonical=False):
    show = root / "media" / SERIES
    season = show / "Season 01"
    (season / "edl").mkdir(parents=True)
    (show / "tvshow.nfo").write_text(f"<tvshow><title>{SERIES}</title></tvshow>\n")
    (season / "season.nfo").write_text("<season><seasonnumber>1</seasonnumber></season>\n")
    bitmaps = write_switch_bitmaps(root) if with_pgs else {}
    chapters = None
    if early_credits:
        chapters = root / "credits.ffmetadata"
        start, end = (seconds * 1000 for seconds in EARLY_CREDITS)
        chapters.write_text(f""";FFMETADATA1
[CHAPTER]
TIMEBASE=1/1000
START=0
END={start}
title=Main Episode
[CHAPTER]
TIMEBASE=1/1000
START={start}
END={end}
title=Credits
[CHAPTER]
TIMEBASE=1/1000
START={end}
END=96000
title=Epilogue
""")
    successor_bitmaps = ()
    embedded_srt = None
    if with_srt and next_episode:
        embedded_srt = root / "embedded-successor.srt"
        embedded_srt.write_text(f"1\n00:00:04,000 --> 00:01:15,000\n{EMBEDDED_SRT_DECOY}\n")
    if with_pgs and next_episode:
        write_bitmap = runpy.run_path(str(NATIVE / "Integration/run-silo-bitmap-subtitle-fixture.py"))["write_bitmap"]
        selected = root / "successor-selected.sup"
        forced = root / "successor-forced.sup"
        write_bitmap(selected, display_times=(8.6, 12, 15, 20, 25, 30), clear_time=75, color=(145, 34, 54))
        write_bitmap(forced, display_times=(8.8,), clear_time=75)
        successor_bitmaps = ((forced, FORCED_PGS, "forced"), (selected, EMBEDDED_PGS, "0"))
        if ambiguous_bitmap:
            competing = root / "successor-competing.sup"
            write_bitmap(competing, display_times=(8.7,), clear_time=75, color=(114, 210, 225))
            successor_bitmaps += ((competing, EMBEDDED_PGS, "0"),)
    for title, number, cut, tones, edl in (
        (EPISODE, 1, EDITION, (440, 880), EPISODE_EDL),
        (OTHER_EPISODE_EDITION, 1, DECOY, (620, 1040), "0 11 0\n"),
        (SIBLING, 2, "Neighbor", (330, 660), "0 13 0\n"),
    ):
        if canonical and cut == DECOY:
            continue
        stem = season / f"{SERIES} S01E{number:02d} - {cut}"
        nfo = f"<episodedetails><title>{title}</title><season>1</season><episode>{number}</episode></episodedetails>"
        successor = next_episode and number == 2
        if successor:
            tones = (960, 1040, 520) if ambiguous else (960, 520)
            tracks = (JAPANESE, JAPANESE, ENGLISH) if ambiguous else (JAPANESE, ENGLISH)
            text = (None if missing_srt else NEXT_CAPTION) if with_srt else "Caption decoy"
            end = "00:01:15,000" if with_srt else "00:00:36,000"
            write_cut(stem, tones, nfo, "0 9 0\n", text, end, tracks=tracks, bitmaps=successor_bitmaps,
                      embedded_srt=embedded_srt)
            if with_srt and missing_srt:
                stem.with_suffix(".fr.srt").write_text("1\n00:00:04,000 --> 00:01:15,000\nOther language sidecar\n")
        else:
            text = (CAPTION if cut == EDITION else DECOY_CAPTION) if with_srt else "Caption decoy"
            end = "00:00:13,000" if with_srt and not early_credits else "00:00:36,000"
            selected_chapters = chapters if cut == EDITION else None
            seconds = 30 if next_episode and not selected_chapters else 96
            write_cut(stem, tones, nfo, edl, text, end, seconds=seconds,
                      bitmaps=bitmaps.get(cut, ()), chapters=selected_chapters,
                      video_codec="mpeg4" if canonical else "libx264")


def exact_episode(viewer, owner, admin, *, canonical=False):
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Series", "SearchTerm": SERIES})

    def detail(item):
        return viewer.request(f"/Users/{owner}/Items/{item['Id']}?Fields=MediaSources")

    for _ in range(45):
        shows = viewer.request(f"/Users/{owner}/Items?{query}")["Items"]
        if len(shows) == 1:
            show, = shows
            episodes = viewer.request(f"/Shows/{show['Id']}/Episodes?UserId={owner}")["Items"]
            first = [row for row in episodes if row.get("IndexNumber") == 1]
            siblings = [row for row in episodes if row.get("IndexNumber") == 2]
            if first and len(siblings) == 1:
                if len(first) == 2 and not canonical:
                    selected, = [row for row in first if row["Name"] == EPISODE]
                    other, = [row for row in first if row["Name"] == OTHER_EPISODE_EDITION]
                    admin.request("/Videos/MergeVersions?" + urlencode([("ids", selected["Id"]), ("ids", other["Id"])]), "POST")
                    first = [selected]
                if len(first) == 1:
                    item = detail(first[0])
                    sibling = detail(siblings[0])
                    ids = {row["Id"] for row in item.get("MediaSources", [])}
                    if len(ids) == (1 if canonical else 2) and sibling.get("MediaSources"):
                        assert item["Type"] == sibling["Type"] == "Episode"
                        assert item["SeriesId"] == sibling["SeriesId"] == show["Id"]
                        assert item["SeasonId"] == sibling["SeasonId"]
                        assert item["Id"] != sibling["Id"] and ids.isdisjoint(row["Id"] for row in sibling["MediaSources"])
                        return item, {"title": item["Name"], "series": show["Id"], "season": item["SeasonId"],
                                      "sibling": sibling["Id"], "startTicks": 70_000_000}
        sleep(1)
    raise RuntimeError("Stock did not index the expected Episode 1 source and its same-season sibling.")


def prepare(address, with_srt=False, *, with_pgs=False, episode=False, next_episode=False, ambiguous=False,
            ambiguous_bitmap=False, early_credits=False, missing_srt=False, canonical_episode=False):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    assert admin.request("/System/Info/Public")["Version"].startswith("12.4")
    admin.add_library(LIBRARY, "tvshows" if episode else "movies", "/media")
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    assert not login["User"]["Policy"]["IsAdministrator"]
    owner = login["User"]["Id"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    configuration = viewer.request("/Users/Me")["Configuration"]
    configuration.update(SubtitleMode="None", AudioLanguagePreference="eng")
    viewer.request("/Users/Configuration", "POST", configuration)
    assert viewer.request("/Users/Me")["Configuration"]["SubtitleMode"] == "None"
    admin.request("/Library/Refresh", "POST")
    scope = {}
    if episode:
        item, scope = exact_episode(viewer, owner, admin, canonical=canonical_episode)
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "SearchTerm": TITLE, "Fields": "MediaSources"})
    observed = []
    for _ in range(45):
        if not episode:
            titles = viewer.request(f"/Users/{owner}/Items?{query}")["Items"]
            if len(titles) != 1:
                sleep(1)
                continue
            item = viewer.request(f"/Users/{owner}/Items/{titles[0]['Id']}?Fields=MediaSources")
        editions = item.get("MediaSources", [])
        if canonical_episode:
            source = next((row for row in editions if row["Id"] == item["Id"]), None)
        else:
            source = next((row for row in editions if EDITION in row["Name"]), None)
        decoy = next((row for row in editions if DECOY in row["Name"]), None)
        if source and ((len(editions) == 1 and canonical_episode) or (len(editions) == 2 and decoy)):
            streams = source.get("MediaStreams", [])
            audio = sorted((row for row in streams if row["Type"] == "Audio"), key=lambda track: track["Index"])
            observed = [(track.get("Language"), track.get("Title"), track["IsDefault"]) for track in audio]
            if (observed == [("eng", "English Signal", True), ("jpn", "Japanese Signal", False)]
                    and any(row["Type"] == "Subtitle" for row in streams)):
                break
        if episode:
            item = viewer.request(f"/Users/{owner}/Items/{item['Id']}?Fields=MediaSources")
        sleep(1)
    else:
        raise RuntimeError(f"Stock Jellyfin did not finish indexing both exact MKV editions and audio metadata: {observed!r}.")
    assert source["Container"] == "mkv"
    if decoy:
        assert decoy["Container"] == "mkv" and source["Id"] != decoy["Id"]
    if canonical_episode:
        assert source["Id"] == item["Id"] and item["Type"] == "Episode"
        videos = [row for row in source["MediaStreams"] if row["Type"] == "Video"]
        assert len(videos) == 1 and videos[0]["Codec"] == "mpeg4"
        assert all(track["Codec"] == "aac" for track in audio)
    expected_edl = EPISODE_EDL if episode else EDL
    assert viewer.request(f"/Plugins/Edl/ByItem/{item['Id']}?mediaSourceId={source['Id']}").decode().splitlines() == expected_edl.splitlines()
    if next_episode:
        successor = viewer.request(f"/Users/{owner}/Items/{scope['sibling']}?Fields=MediaSources")
        next_source, = successor["MediaSources"]
        next_audio = sorted((row for row in next_source["MediaStreams"] if row["Type"] == "Audio"),
                            key=lambda track: track["Index"])
        expected = [("jpn", "Japanese Signal", False)] * (2 if ambiguous else 1) + [("eng", "English Signal", True)]
        assert [(row["Language"], row["Title"], row["IsDefault"]) for row in next_audio] == expected
        assert next_audio[0]["Index"] != audio[1]["Index"]
        assert viewer.request(
            f"/Plugins/Edl/ByItem/{successor['Id']}?mediaSourceId={next_source['Id']}"
        ).decode().splitlines() == ["0 9 0"]
        scope["next"] = {"item": successor["Id"], "title": successor["Name"], "source": next_source["Id"],
                         "audioIndex": None if ambiguous else next_audio[0]["Index"], "startTicks": 90_000_000,
                         "originalEnd": source["RunTimeTicks"]}
    caption = None
    decoy_caption_path = None
    if with_srt:
        sidecar, = [row for row in source["MediaStreams"] if row.get("IsExternal") and row.get("Type") == "Subtitle"
                    and row.get("Codec") in {"srt", "subrip"}]
        payload = viewer.request(f"/Videos/{item['Id']}/{source['Id']}/Subtitles/{sidecar['Index']}/Stream.js")
        rendered = payload.decode() if isinstance(payload, bytes) else json.dumps(payload)
        assert CAPTION in rendered and DECOY_CAPTION not in rendered
        other_sidecar, = [row for row in decoy["MediaStreams"] if row.get("IsExternal") and row.get("Type") == "Subtitle"
                          and row.get("Codec") in {"srt", "subrip"}]
        decoy_caption_path = other_sidecar["Path"]
        assert decoy_caption_path and sidecar["Path"] and decoy_caption_path != sidecar["Path"]
        assert other_sidecar["Index"] == sidecar["Index"]
        if episode:
            other = viewer.request(f"/Videos/{item['Id']}/{decoy['Id']}/Subtitles/{other_sidecar['Index']}/Stream.js")
            other_text = other.decode() if isinstance(other, bytes) else json.dumps(other)
            assert DECOY_CAPTION in other_text and CAPTION not in other_text
        caption_name = sidecar.get("DisplayTitle") or sidecar.get("Title")
        assert caption_name, "The selected stock SRT must have its advertised menu title."
        caption = {"index": sidecar["Index"], "text": CAPTION, "name": caption_name}
        if next_episode:
            next_subtitles = [row for row in next_source["MediaStreams"] if row.get("Type") == "Subtitle"]
            embedded, = [row for row in next_subtitles if row.get("IsExternal") is False]
            assert embedded["Codec"] in {"srt", "subrip"} and embedded["Language"] == sidecar["Language"]
            candidates = [row for row in next_subtitles if row.get("IsExternal") is True]
            if missing_srt:
                other, = candidates
                assert other["Codec"] == sidecar["Codec"] and other["Language"] != sidecar["Language"]
            else:
                match, = candidates
                assert match["Codec"] == sidecar["Codec"] and match["Language"] == sidecar["Language"]
                assert match.get("Title") == sidecar.get("Title") and match.get("DisplayTitle") == caption_name
                assert match["Index"] != embedded["Index"] and match["Path"] != sidecar["Path"]
                contents = viewer.request(
                    f"/Videos/{successor['Id']}/{next_source['Id']}/Subtitles/{match['Index']}/Stream.js"
                )
                cue = contents.decode() if isinstance(contents, bytes) else json.dumps(contents)
                assert NEXT_CAPTION in cue and EMBEDDED_SRT_DECOY not in cue
                scope["next"]["sidecar"] = {"index": match["Index"], "text": NEXT_CAPTION, "name": caption_name}
    bitmap = None
    if with_pgs:
        def exact_tracks(edition, title, forced, count=1):
            candidates = [row for row in edition["MediaStreams"] if row.get("Type") == "Subtitle"]
            matching = [row for row in candidates if row.get("Title") == title
                        and (row.get("Codec") or "").lower() == "pgssub"]
            assert len(matching) == count, [(row.get("Codec"), row.get("Title"), row.get("IsForced")) for row in candidates]
            assert all(track.get("IsExternal") is False and track.get("IsForced") == forced
                       and track["Language"] == "spa" for track in matching)
            return matching

        def extract(item_id, edition, track):
            data = viewer.request(f"/Videos/{item_id}/{edition['Id']}/Subtitles/{track['Index']}/0/Stream.pgssub")
            assert data.startswith(b"PG")
            return data

        exact, = exact_tracks(source, EMBEDDED_PGS, False)
        forced, = exact_tracks(source, FORCED_PGS, True)
        different, = exact_tracks(decoy, EMBEDDED_PGS, False)
        assert exact["Index"] == different["Index"] and exact["Index"] != forced["Index"]
        original_bitmaps = {extract(item["Id"], edition, track) for edition, track in
                            ((source, exact), (source, forced), (decoy, different))}
        assert len(original_bitmaps) == 3
        bitmap = {"index": exact["Index"], "name": exact["Title"], "decoyName": forced["Title"]}
        if next_episode:
            next_bitmaps = exact_tracks(next_source, EMBEDDED_PGS, False, count=2 if ambiguous_bitmap else 1)
            next_forced, = exact_tracks(next_source, FORCED_PGS, True)
            assert all(track["Index"] not in (exact["Index"], next_forced["Index"]) for track in next_bitmaps)
            assert len(original_bitmaps | {extract(successor["Id"], next_source, track)
                                           for track in (*next_bitmaps, next_forced)}) == 4 + len(next_bitmaps)
            scope["next"]["bitmapIndex"] = None if ambiguous_bitmap else next_bitmaps[0]["Index"]
    if early_credits:
        task = next(entry for entry in admin.request("/ScheduledTasks") if entry["Name"] == "Media Segment Scan")
        admin.request(f"/ScheduledTasks/Running/{task['Id']}", "POST")
        for _ in range(45):
            segments = viewer.request(f"/MediaSegments/{item['Id']}")["Items"]
            credits = next((segment for segment in segments if segment["Type"] == "Outro"), None)
            if credits:
                break
            sleep(1)
        else:
            raise RuntimeError("The authenticated stock Chapter Segments provider did not publish Credits.")
        assert (credits["StartTicks"], credits["EndTicks"]) == tuple(seconds * 10_000_000 for seconds in EARLY_CREDITS)
        scope["creditsStart"], scope["creditsEnd"] = credits["StartTicks"], credits["EndTicks"]
    library, = [row["Id"] for row in viewer.request(f"/Users/{owner}/Views")["Items"] if row["Name"] == LIBRARY]
    return {"owner": owner, "library": library, "item": item["Id"], "source": source["Id"],
            "edition": source["Name"], "decoy": decoy["Id"] if decoy else None, "audio": [track["Index"] for track in audio],
            "caption": caption, "bitmap": bitmap, "decoyCaptionPath": decoy_caption_path} | scope, password


def frequency(segment):
    streams = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "a", "-show_entries", "stream=index", "-of", "json", "pipe:",
    ], input=segment, stderr=subprocess.DEVNULL))["streams"]
    if len(streams) != 1:
        raise ValueError("Expected one actual in-band audio stream.")
    samples = subprocess.check_output([
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-i", "pipe:",
        "-map", "0:a:0", "-t", "0.7", "-ac", "1", "-ar", "8000", "-f", "s16le", "pipe:",
    ], input=segment, stderr=subprocess.DEVNULL)
    pcm = array("h", samples)[800:]
    if len(pcm) < 1600 or max(map(abs, pcm)) < 250:
        raise ValueError("Expected enough decoded stock audio samples.")
    return round(8000 * sum(a <= 0 < b for a, b in zip(pcm, pcm[1:])) / len(pcm))


class AudioRelay(DIAGNOSTICS["DiagnosticRelay"]):
    def exchange(self):
        route = urlsplit(self.path).path
        if route in {"/fixture/release-next", "/fixture/release-next-encoder"}:
            if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            release = self.server.released_next if route == "/fixture/release-next" else self.server.released_next_encoder
            if release is None:
                return self.reply(404)
            release.set()
            with self.server.lock:
                body = json.dumps(self.server.receipt).encode()
            return self.reply(200, body)
        return super().exchange()

    do_GET = do_POST = exchange

    def viewer_token(self, query):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return token[1] if token else query.get("api_key") or query.get("apikey")

    def authorized(self, query):
        return self.viewer_token(query) in self.server.tokens

    def request_rejection(self, path, query, body):
        exact_plan = self.command == "POST" and path == f"/Items/{self.server.fixture_item}/PlaybackInfo"
        self.mismatches_caption = (self.server.mode == "mismatched-caption" and exact_plan and body and self.authorized(query)
                                   and json.loads(body).get("AudioStreamIndex") == self.server.stock["audio"][1])
        if (self.command == "DELETE" and path == "/Videos/ActiveEncodings" and self.authorized(query)
                and (self.server.mode == "release-refused" or self.server.released_next_encoder is not None)):
            with self.server.lock:
                terminal_session = self.server.next_stop_session
            if terminal_session is not None and terminal_session == query.get("playsessionid"):
                release = self.server.released_next_encoder
                if release is not None:
                    with self.server.lock:
                        stopped = next(row for row in self.server.receipt["events"]
                                       if row["event"] == "stop" and row["session"] == terminal_session and row["status"] == 204)
                        self.server.receipt["events"].append(dict(stopped, event="encoderPending"))
                if self.server.mode == "release-refused" or (release is not None and not release.wait(timeout=25)):
                    self.observe_response(path, query, body, 409)
                    return 409
        if (self.server.mode in {"held", "refused", "release-refused", "ambiguous", "ambiguous-bitmap", "missing-srt", "close-held"}
                and path == "/Sessions/Playing/Stopped"
                and body and self.authorized(query)):
            report = json.loads(body)
            with self.server.lock:
                first = next((row for row in self.server.receipt["events"] if row["event"] == "start"), None)
                switching = any(row["requestedAudioIndex"] == self.server.stock["audio"][1]
                                for row in self.server.receipt["events"] if row["event"] == "negotiate")
                held = (switching and first and not self.server.intercepted and report.get("ItemId") == first["item"]
                        and report.get("MediaSourceId") == first["source"] and report.get("PlaySessionId") == first["session"])
                if held:
                    self.server.intercepted = True
                    self.server.receipt["events"].append(dict(first, event="stopPending", ticks=report["PositionTicks"]))
            if held and (self.server.mode == "refused" and not self.server.stock.get("next")
                         or not self.server.released.wait(timeout=20)):
                self.observe_response(path, query, body, 409)
                return 409
            if self.server.stock.get("next"):
                with self.server.lock:
                    active = next((row for row in self.server.receipt["events"]
                                   if first and row["event"] == "start" and row["session"] != first["session"]
                                   and row["source"] == first["source"]), None)
                    waits_for_next = (active and self.server.next_stop_session is None
                                      and report.get("ItemId") == active["item"]
                                      and report.get("MediaSourceId") == active["source"]
                                      and report.get("PlaySessionId") == active["session"])
                    if waits_for_next:
                        self.server.next_stop_session = active["session"]
                        self.server.receipt["events"].append(dict(active, event="stopPending", ticks=report["PositionTicks"]))
                if waits_for_next:
                    self.server.released_next.wait(timeout=40)
                    if self.server.mode == "refused" or not self.server.released_next.is_set():
                        self.observe_response(path, query, body, 409)
                        return 409
        return super().request_rejection(path, query, body)

    def observe_response(self, path, query, body, status):
        if self.command in {"POST", "PATCH"} and path.lower().startswith("/users/") and path.lower().endswith("/configuration"):
            with self.server.lock:
                self.server.receipt["viewerConfigurationWrites"] += 1
        if self.server.released_next_encoder is not None and self.command == "GET" and path.startswith("/MediaSegments/"):
            with self.server.lock:
                self.server.receipt["events"].append({
                    "event": "segments", "item": path.rsplit("/", 1)[-1], "status": status,
                    "authorized": self.authorized(query),
                })
        if (successor := self.server.stock.get("next")) and self.command == "GET":
            if path == f"/Users/{self.server.viewer_id}/Items/{successor['item']}":
                with self.server.lock:
                    self.server.receipt["events"].append({
                        "event": "metadata", "item": successor["item"], "status": status,
                        "authorized": self.authorized(query),
                    })
        return super().observe_response(path, query, body, status)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
        server = self.server
        session, source = query.get("playsessionid"), query.get("mediasourceid")
        token = self.viewer_token(query)
        if status == 200 and route.path == f"/Items/{server.fixture_item}/PlaybackInfo" and self.command == "POST":
            plan = json.loads(body)
            if exact := next((row for row in plan.get("MediaSources", []) if row["Id"] == server.stock["source"]), None):
                if getattr(self, "mismatches_caption", False):
                    bitmap = server.stock["bitmap"]
                    selected = bitmap or getattr(self, "mismatched_caption_track", None) or server.stock["caption"]
                    caption, = [row for row in exact["MediaStreams"] if row.get("Type") == "Subtitle"
                                and row["Index"] == selected["index"] and row.get("IsExternal") == (bitmap is None)]
                    if bitmap:
                        decoy, = [row for row in exact["MediaStreams"] if row.get("Title") == FORCED_PGS]
                        assert caption["IsForced"] is False and decoy["IsForced"] is True
                        caption["IsForced"] = decoy["IsForced"]
                    else:
                        caption["Path"] = server.stock["decoyCaptionPath"]
                    body = json.dumps(plan).encode()
                    with server.lock:
                        server.receipt["mismatchedCaptions"] += 1
                with server.lock:
                    server.receipt["plans"].append({"session": plan.get("PlaySessionId"),
                                                    "source": exact["Id"], "defaultAudio": exact.get("DefaultAudioStreamIndex")})
        if status == 200 and body.startswith(b"#EXTM3U") and session and token in server.tokens:
            lines = body.decode().splitlines()
            with server.lock:
                server.receipt["playlists"].append({
                    "session": session, "source": source,
                    "audioGroups": sum(line.startswith("#EXT-X-MEDIA:") and "TYPE=AUDIO" in line for line in lines),
                    "audioIndex": query.get("audiostreamindex"), "subtitleIndex": query.get("subtitlestreamindex"),
                })
                media = []
                elapsed = 0.0
                duration = None
                for line in lines:
                    if line.startswith("#EXTINF:"):
                        duration = float(line.removeprefix("#EXTINF:").split(",", 1)[0])
                    elif duration is not None and line and not line.startswith("#"):
                        media.append((elapsed, line))
                        elapsed += duration
                        duration = None
                authorized_sources = {server.stock["source"], server.stock.get("next", {}).get("source")}
                if (source in authorized_sources and source and media and session not in server.sampled and not server.closing):
                    server.sampled.add(session)
                    init = next((match[1] for line in lines if line.startswith("#EXT-X-MAP:")
                                 and (match := re.search(r'URI="([^"]+)"', line))), None)
                    server.samples.submit(self.sample_rendition, self.path, session, source, token, init, media)
        return super().reply(status, body, content_type, headers)

    def sample_rendition(self, playlist, session, source, token, init, media):
        server = self.server

        def read(relative):
            target = urlsplit(urljoin(server.upstream.geturl() + playlist, relative))
            if target.scheme != "http" or target.netloc != server.upstream.netloc:
                raise ValueError("The stock fixture segment escaped its exact origin.")
            resource = target.path + ("?" + target.query if target.query else "")
            connection = HTTPConnection(target.hostname, target.port, timeout=8)
            try:
                connection.request("GET", resource, headers={"X-Emby-Token": token})
                response = connection.getresponse()
                if response.status != 200:
                    raise ValueError(f"Stock media segment returned HTTP {response.status}.")
                return response.read()
            finally:
                connection.close()

        start = None
        for _ in range(80):
            with server.lock:
                if server.closing:
                    return
                start = next((row for row in server.receipt["events"] if row["event"] == "start"
                              and row["session"] == session and row["source"] == source and row["authorized"]), None)
            if start:
                break
            sleep(0.15)
        if not start:
            return

        position = (start["ticks"] or 0) / 10_000_000
        current = max((index for index, (time, _) in enumerate(media) if time <= position), default=0)
        candidates = [uri for _, uri in media[current:current + 2]]
        if current:
            candidates.append(media[current - 1][1])
        last_error = "No stock media segment could be decoded."
        for _ in range(8):
            with server.lock:
                if server.closing:
                    return
            try:
                header = read(init) if init else b""
                for candidate in candidates:
                    try:
                        tone = frequency(header + read(candidate))
                    except (ValueError, OSError, subprocess.CalledProcessError) as error:
                        last_error = str(error)
                        continue
                    with server.lock:
                        server.receipt["signals"].append({"session": session, "source": source,
                                                          "frequency": tone, "authorized": True})
                    return
            except (OSError, ValueError) as error:
                last_error = str(error)
            sleep(0.4)
        with server.lock:
            server.receipt["sampleErrors"].append(last_error)


class IPhoneReconnectRelay(AudioRelay):
    """Interrupt only the authorized original rendition for each test phase."""

    def exchange(self):
        route = urlsplit(self.path)
        server = self.server
        prefix = "/fixture/reconnect/"
        if route.path.startswith(prefix):
            if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
                return self.reply(404)
            action = route.path.removeprefix(prefix)
            with server.lock:
                if action in {"resume", "refuse", "close"}:
                    server.reconnect_phase = action
                    server.reconnect_original = None
                    server.released.clear()
                    server.released_next.clear()
                elif action == "release-stop":
                    server.released.set()
                elif action == "release-encoder":
                    server.released_next.set()
                else:
                    return self.reply(404)
            return self.reply(200, b"{}")

        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
        fields = route.path.strip("/").split("/")
        original = query.get("mediasourceid", "").replace("-", "").lower()
        fixture = server.stock["source"].replace("-", "").lower()
        session = query.get("playsessionid")
        segment = re.fullmatch(r"(\d+)\.(ts|mp4)", fields[-1])
        if (self.command == "GET" and len(fields) >= 3 and fields[0].lower() == "videos"
                and fields[1].replace("-", "").lower() == fixture and original == fixture
                and session and self.authorized(query)):
            with server.lock:
                if server.reconnect_phase and fields[-1].lower() in {"master.m3u8", "main.m3u8"}:
                    if server.reconnect_original is None:
                        server.reconnect_original = session
                drops = (session == server.reconnect_original and segment and int(segment[1]) >= 4)
                if drops:
                    server.receipt["transportDrops"].append({"session": session, "segment": int(segment[1])})
            if drops:
                # No response is a severed connection. AVFoundation decides how long to retry.
                self.close_connection = True
                try:
                    self.connection.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                self.connection.close()
                return
        return super().exchange()

    do_GET = do_POST = exchange

    def request_rejection(self, path, query, body):
        server = self.server
        if self.command == "POST" and path == "/Sessions/Playing/Stopped" and body and self.authorized(query):
            report = json.loads(body)
            session = report.get("PlaySessionId")
            with server.lock:
                holds = (session and session == server.reconnect_original
                         and report.get("ItemId") == server.stock["item"]
                         and report.get("MediaSourceId") == server.stock["source"]
                         and not any(event["event"] == "stopPending" and event["session"] == session
                                     for event in server.receipt["events"]))
                if holds:
                    phase = server.reconnect_phase
                    original = next(event for event in server.receipt["events"]
                                    if event["event"] == "start" and event["session"] == session)
                    server.receipt["events"].append(dict(original, event="stopPending", ticks=report["PositionTicks"]))
            if holds:
                released = server.released.wait(timeout=22)
                if phase == "refuse" or not released:
                    self.observe_response(path, query, body, 409)
                    return 409
        if path == "/Videos/ActiveEncodings" and self.command == "DELETE" and self.authorized(query):
            session = query.get("playsessionid")
            with server.lock:
                holds = session and session == server.reconnect_original and server.reconnect_phase == "resume"
                if holds:
                    stopped = next(event for event in server.receipt["events"]
                                   if event["event"] == "stop" and event["session"] == session and event["status"] == 204)
                    server.receipt["events"].append(dict(stopped, event="encoderPending"))
            if holds and not server.released_next.wait(timeout=22):
                self.observe_response(path, query, body, 409)
                return 409
        return super().request_rejection(path, query, body)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--platform", choices=("tvos", "iphone"), default="tvos")
    parser.add_argument("--iphone-reconnect", action="store_true",
                        help="Verify a real terminal connection loss and exact iPhone HLS recovery ownership.")
    parser.add_argument("--iphone-reconnect-episode", action="store_true",
                        help="Recover one canonical clean-HLS Episode without advancing the Series queue.")
    parser.add_argument("--reconnect-close-only", action="store_true",
                        help="Run only the terminal recovery cancellation and exact candidate cleanup phase.")
    parser.add_argument("--iphone-episode", action="store_true", help="Use an exact iPhone Episode, alternate version and sibling.")
    parser.add_argument("--tv-episode", action="store_true", help="Use an exact Apple TV Episode, alternate version and sibling.")
    parser.add_argument("--tv-next-episode", action="store_true", help="Verify Episode HLS audio carries through Apple TV Next Up.")
    parser.add_argument("--iphone-next-episode", action="store_true", help="Verify Episode HLS audio carries through iPhone Next Up.")
    parser.add_argument("--iphone-terminal-autoplay", action="store_true",
                        help="Use the native terminal countdown for iPhone HLS audio and embedded PGS.")
    parser.add_argument("--chapter-segments", type=Path,
                        help="Use the pinned Chapter Segments archive to exercise the early Credits offer.")
    parser.add_argument("--iphone-credits-autoplay", action="store_true", help="Use the native iPhone Credits countdown.")
    parser.add_argument("--tv-credits-autoplay", action="store_true", help="Use the native Apple TV Credits countdown.")
    parser.add_argument("--tv-episodes-picker", action="store_true", help="Verify Episode HLS audio carries through the Apple TV Episodes picker.")
    parser.add_argument("--iphone-episodes-picker", action="store_true", help="Verify Episode HLS audio carries through the iPhone Episodes picker.")
    parser.add_argument("--plugin-build", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--mode", choices=("held", "refused", "mismatched-caption", "release-refused", "ambiguous",
                                           "ambiguous-bitmap", "missing-srt", "close-held"), default="held")
    parser.add_argument("--caption-srt", action="store_true", help="Select and retain the exact stock external SRT.")
    parser.add_argument("--info-active-tracks", action="store_true", help="Verify selected tracks in native Playback Info.")
    parser.add_argument("--tv-caption-pgs", action="store_true", help="Select and retain the exact embedded PGS on Apple TV.")
    parser.add_argument("--iphone-caption-pgs", action="store_true", help="Select and retain the exact embedded PGS on iPhone.")
    args = parser.parse_args()
    if args.info_active_tracks and (not args.caption_srt or args.mode != "held"
                                    or args.iphone_episode or args.iphone_next_episode or args.iphone_episodes_picker
                                    or args.tv_episode or args.tv_next_episode or args.tv_episodes_picker):
        parser.error("--info-active-tracks requires the held Movie with external SubRip.")
    if args.tv_caption_pgs and (args.platform != "tvos" or args.caption_srt):
        parser.error("--tv-caption-pgs requires the Apple TV HLS fixture")
    if args.iphone_caption_pgs and (args.platform != "iphone" or args.caption_srt):
        parser.error("--iphone-caption-pgs requires the iPhone HLS fixture")
    iphone_next_caption = args.iphone_next_episode and (args.iphone_caption_pgs or args.caption_srt)
    if args.iphone_terminal_autoplay and not iphone_next_caption:
        parser.error("--iphone-terminal-autoplay requires --iphone-next-episode with embedded PGS or external SRT")
    tv_next_caption = args.platform == "tvos" and args.tv_next_episode and (args.tv_caption_pgs or args.caption_srt)
    iphone_credits_caption = args.platform == "iphone" and iphone_next_caption and not args.iphone_terminal_autoplay
    early_credits = args.chapter_segments is not None
    if early_credits and not (iphone_credits_caption or tv_next_caption):
        parser.error("--chapter-segments requires an eligible iPhone or Apple TV early Next Up fixture")
    if args.iphone_credits_autoplay and not (early_credits and iphone_credits_caption):
        parser.error("--iphone-credits-autoplay requires the iPhone early Next Up fixture and --chapter-segments")
    if args.tv_credits_autoplay and not (early_credits and tv_next_caption):
        parser.error("--tv-credits-autoplay requires the Apple TV early Next Up fixture with PGS or SRT and --chapter-segments")
    if early_credits and sha256(args.chapter_segments.read_bytes()).hexdigest() != CHAPTER_SEGMENTS_SHA256:
        parser.error("Use the official ABI 12 Chapter Segments Provider 5.0.0.0 archive.")
    with_pgs = args.tv_caption_pgs or args.iphone_caption_pgs
    if args.mode == "mismatched-caption" and not (args.caption_srt or with_pgs):
        parser.error("mismatched-caption requires an SRT or embedded PGS fixture")
    if args.iphone_episode and args.platform != "iphone":
        parser.error("--iphone-episode requires --platform iphone")
    if args.tv_episode and args.platform != "tvos":
        parser.error("--tv-episode requires --platform tvos")
    if args.tv_next_episode and (args.platform != "tvos" or args.tv_episode):
        parser.error("--tv-next-episode requires tvos in place of --tv-episode")
    if args.iphone_next_episode and (args.platform != "iphone" or args.iphone_episode):
        parser.error("--iphone-next-episode requires iphone in place of --iphone-episode")
    if args.tv_episodes_picker and (args.platform != "tvos" or args.tv_episode or args.tv_next_episode):
        parser.error("--tv-episodes-picker requires tvos in place of other Episode modes")
    if args.iphone_episodes_picker and (args.platform != "iphone" or args.iphone_episode or args.iphone_next_episode):
        parser.error("--iphone-episodes-picker requires iphone in place of other Episode modes")
    missing_srt = args.mode == "missing-srt"
    if missing_srt and not (args.iphone_episodes_picker and args.caption_srt):
        parser.error("missing-srt requires the iPhone external SRT Episodes picker fixture")
    episode_picker = args.tv_episodes_picker or args.iphone_episodes_picker
    successor = args.tv_next_episode or args.iphone_next_episode or episode_picker
    successor_srt = successor and args.caption_srt
    if args.mode in {"release-refused", "ambiguous"} and not successor:
        parser.error(f"{args.mode} requires a successor Episode fixture")
    if args.mode == "close-held" and not episode_picker:
        parser.error("close-held requires an Episodes picker fixture")
    ambiguous = args.mode == "ambiguous"
    ambiguous_bitmap = args.mode == "ambiguous-bitmap"
    if ambiguous_bitmap and not (args.iphone_episodes_picker and args.iphone_caption_pgs):
        parser.error("ambiguous-bitmap requires the iPhone embedded PGS Episodes picker fixture")
    episode = args.iphone_episode or args.tv_episode or successor
    if args.reconnect_close_only and not args.iphone_reconnect:
        parser.error("--reconnect-close-only requires --iphone-reconnect")
    reconnect = args.iphone_reconnect or args.iphone_reconnect_episode
    if reconnect and (args.platform != "iphone" or episode or args.caption_srt
                      or with_pgs or args.info_active_tracks or args.mode != "held"):
        parser.error("The iPhone reconnect scenarios require a canonical Movie or Episode and clean HLS.")
    if args.iphone_reconnect and args.iphone_reconnect_episode:
        parser.error("Choose one iPhone reconnect scenario.")
    episode = episode or args.iphone_reconnect_episode
    if args.result_bundle.exists():
        parser.error("--result-bundle must be fresh")
    with TemporaryDirectory(prefix="moonfin-stock-hls-audio-") as temp:
        root = Path(temp)
        if episode:
            create_episode_media(root, next_episode=successor, ambiguous=ambiguous,
                                 ambiguous_bitmap=ambiguous_bitmap, with_srt=args.caption_srt, with_pgs=with_pgs,
                                 early_credits=early_credits, missing_srt=missing_srt,
                                 canonical=args.iphone_reconnect_episode)
        else:
            create_media(root, args.caption_srt, with_pgs=with_pgs)
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        if early_credits:
            plugin = root / "config/plugins/Chapter Segments"
            plugin.mkdir()
            with ZipFile(args.chapter_segments) as archive:
                for name in ("Jellyfin.Plugin.ChapterSegments.dll", "meta.json"):
                    (plugin / name).write_bytes(archive.read(name))
        (root / "cache").mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache", "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            owned = os.environ.get("MOONFIN_TEST_STOCK_CONTAINER_IDS")
            if owned:
                with Path(owned).open("a") as log:
                    log.write(f"{container} {root}\n")
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = prepare(address, args.caption_srt, with_pgs=with_pgs,
                                      episode=episode, next_episode=successor, ambiguous=ambiguous,
                                      ambiguous_bitmap=ambiguous_bitmap, early_credits=early_credits, missing_srt=missing_srt,
                                      canonical_episode=args.iphone_reconnect_episode)
            if args.info_active_tracks or reconnect:
                assert stock["item"].lower() == stock["source"].lower(), "This workflow requires the exact canonical source."
            print("Stock authorized the exact MKV source, audio indices and EDL.", flush=True)
            if early_credits:
                print("Stock Chapter Segments published the authenticated original Outro.", flush=True)
            if args.caption_srt:
                print("The ordinary viewer could read the exact edition's external SRT cue.", flush=True)
            if successor_srt:
                print("Stock verified the exact successor external SRT or its absence beside a same-language embedded decoy.", flush=True)
            if with_pgs:
                print("Stock authorized distinct embedded SUP data on the exact edition and its two decoys.", flush=True)
            relay_handler = IPhoneReconnectRelay if reconnect else AudioRelay
            with (ThreadingHTTPServer(("127.0.0.1", 0), relay_handler) as relay,
                  ThreadPoolExecutor(max_workers=2) as samples):
                relay.upstream, relay.viewer_id = urlsplit(address), stock["owner"]
                relay.fixture_item, relay.fixture_key = stock["item"], secrets.token_urlsafe(24)
                relay.lock, relay.released, relay.released_next = Lock(), Event(), Event()
                hold_caption_encoder = successor and (args.tv_caption_pgs or successor_srt) and args.mode != "close-held"
                relay.released_next_encoder = Event() if early_credits or hold_caption_encoder else None
                relay.stock, relay.mode, relay.samples = stock, args.mode, samples
                relay.sampled = set()
                episode_scope = {key: stock[key] for key in ("title", "series", "season", "sibling", "decoy", "startTicks")} if episode else None
                if successor:
                    episode_scope["next"] = stock["next"]
                if early_credits:
                    episode_scope.update(creditsStart=stock["creditsStart"], creditsEnd=stock["creditsEnd"])
                relay.receipt = {"events": [], "plans": [], "playlists": [], "signals": [], "sampleErrors": [],
                                 "audioIndices": stock["audio"], "caption": stock["caption"], "bitmap": stock["bitmap"],
                                 "episode": episode_scope, "mismatchedCaptions": 0,
                                 "viewerConfigurationWrites": 0}
                if reconnect:
                    relay.iphone_hls_reconnect = True
                    relay.reconnect_phase = relay.reconnect_original = None
                    relay.receipt["transportDrops"] = []
                relay.tokens, relay.intercepted, relay.closing = set(), False, False
                relay.next_stop_session = None
                relay.quality_stop = relay.inline_scrub = relay.inline_capture = None
                relay.recognizes_subtitle_reads = True
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                env = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": VIEWER,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED": stock["library"],
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_STANDALONE_STEPS": "hls-audio-" + (
                        "episode-picker-" if args.tv_episodes_picker else "episode-next-" if args.tv_next_episode
                        else "episode-" if args.tv_episode else ""
                    ) + ("srt-" if args.caption_srt else "pgs-" if args.tv_caption_pgs else "") + args.mode,
                    "TEST_RUNNER_MOONFIN_TV_PLAYBACK_INFO_ITEM": stock["item"],
                    "TEST_RUNNER_MOONFIN_TV_PLAYBACK_INFO_SOURCE": stock["source"],
                    "TEST_RUNNER_MOONFIN_TV_PLAYBACK_INFO_CUT": stock["edition"],
                })
                iphone = args.platform == "iphone"
                if iphone:
                    env["TEST_RUNNER_MOONFIN_IPHONE_JELLYFIN_HLS_AUDIO"] = args.mode
                    if args.info_active_tracks:
                        env["TEST_RUNNER_MOONFIN_IPHONE_HLS_INFO_ACTIVE_TRACKS"] = "1"
                    if args.caption_srt:
                        env["TEST_RUNNER_MOONFIN_IPHONE_JELLYFIN_HLS_SRT"] = "1"
                    if args.iphone_caption_pgs:
                        env["TEST_RUNNER_MOONFIN_IPHONE_JELLYFIN_HLS_PGS"] = "1"
                if not iphone and args.info_active_tracks:
                    env["TEST_RUNNER_MOONFIN_TV_HLS_INFO_ACTIVE_TRACKS"] = "1"
                if args.iphone_episodes_picker:
                    env["TEST_RUNNER_MOONFIN_IPHONE_HLS_MANUAL_EPISODE"] = "1"
                if args.iphone_terminal_autoplay:
                    env["TEST_RUNNER_MOONFIN_IPHONE_HLS_TERMINAL_AUTOPLAY"] = "1"
                if args.iphone_credits_autoplay:
                    env["TEST_RUNNER_MOONFIN_IPHONE_HLS_CREDITS_AUTOPLAY"] = "1"
                if args.tv_credits_autoplay:
                    env["TEST_RUNNER_MOONFIN_TV_HLS_CREDITS_AUTOPLAY"] = "1"
                if args.iphone_episode or args.iphone_next_episode or args.iphone_episodes_picker:
                    env["TEST_RUNNER_MOONFIN_IPHONE_HLS_AUDIO_EPISODE"] = json.dumps(episode_scope | {"seriesTitle": SERIES})
                scheme = "MoonfinNative" if iphone else "MoonfinNativeTV"
                tests = (IPHONE_TEST,) if iphone else (SEED, TEST)
                if reconnect:
                    env["TEST_RUNNER_MOONFIN_IPHONE_HLS_RECONNECT"] = "close" if args.reconnect_close_only else "all"
                    kind = "Episode" if args.iphone_reconnect_episode else "Movie"
                    tests = (f"MoonfinNativeUITests/PlaybackInformationUITests/"
                             f"testStockJellyfinIPhoneReconnectsExactHLS{kind}AfterTerminalNetworkLoss",)
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", scheme, "-destination", f"id={args.device}",
                        "-derivedDataPath", str(args.derived_data), "-resultBundlePath", str(args.result_bundle),
                        "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", *(f"-only-testing:{test}" for test in tests),
                    ], env=env, check=True)
                    summary = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle),
                    ]))
                    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
                finally:
                    with relay.lock:
                        relay.closing = True
                    relay.released.set()
                    relay.released_next.set()
                    if relay.released_next_encoder is not None:
                        relay.released_next_encoder.set()
                    relay.shutdown()
                    thread.join()
                    samples.shutdown(wait=True)
                    print(json.dumps(relay.receipt, sort_keys=True), flush=True)
                    print(json.dumps({"stockHLSVideoProcessing": DIAGNOSTICS["video_processing"](root / "config")}), flush=True)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
