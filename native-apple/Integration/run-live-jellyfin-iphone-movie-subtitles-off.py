#!/usr/bin/env python3
"""Verify explicit pre-play Subtitles Off with a native MP4 and an incompatible MP4."""

import argparse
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

NATIVE = Path(__file__).resolve().parents[1]
DIAGNOSTICS = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-playback-info.py"))
DVR = DIAGNOSTICS["DVR"]
VIEWER = "Native Movie Subtitles Viewer"
LIBRARY = "Native Movie Subtitle Fixtures"
MOVIES = (
    {"title": "North Signal Test Feature", "codec": "h264", "encoder": "libx264", "start": 4},
    {"title": "West Signal Test Feature", "codec": "mpeg4", "encoder": "mpeg4", "start": 9},
)
AVKIT = "MoonfinNativeTests/PlaybackInformationTests/testStockJellyfinIPhoneMovieOffClearsTheExactNativeLegibleGroup"
UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneMovieDetailsOffKeepsTheExactNativeSource"
TV_SEED = DIAGNOSTICS["LIBRARY"]["TV_LIBRARY_CARD_PLAY_SEED"]
TV_AVKIT = "MoonfinNativeTVTests/PlaybackInformationTests/testStockJellyfinAppleTVMovieOffClearsTheExactNativeLegibleGroup"
TV_DIRECT = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinAppleTVMovieDetailsOffKeepsTheExactNativeSource"
TV_FALLBACK = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinAppleTVMovieDetailsOffKeepsTheExactServerFallback"
SRT_HOST = "MoonfinNativeTests/PlaybackInformationTests/testStockJellyfinIPhoneMovieSubRipKeepsTheExactNativeAudioAndCue"
SRT_UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneMovieDetailsSubRip"
TV_SRT_HOST = "MoonfinNativeTVTests/PlaybackInformationTests/testStockJellyfinAppleTVMovieSubRipKeepsTheExactNativeAudioAndCue"
TV_SRT_UI = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinAppleTVMovieDetailsSubRip"
SRT_MOVIES = (*MOVIES, {"title": "East Signal Test Feature", "codec": "h264", "encoder": "libx264", "start": 12})
SRT_CUE = "Original French signal"
WEBVTT_UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneMovieDetailsWebVTTUsesExactSource"
EPISODE_WEBVTT_UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneEpisodeDetailsWebVTTUsesExactSource"
EPISODE_AAC_WEBVTT_UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneEpisodeDetailsAACAndWebVTTUseExactSource"
EPISODE_SUBRIP_UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneEpisodeDetailsSubRipUsesExactSource"
EPISODE_AAC_WEBVTT_ITEMS = (SRT_MOVIES[0],
                           dict(SRT_MOVIES[1], codec="h264", encoder="libx264", ambiguous=True),
                           SRT_MOVIES[2])
WEBVTT_SERIES = "Signal Test Episodes"
EMBEDDED_MOVIES = (*MOVIES, {"title": "East Signal Test Feature", "codec": "h264", "encoder": "libx264", "start": 12,
                            "ambiguous": True})
EMBEDDED_CUE = "French mission dialogue"
EMBEDDED_GERMAN = "German wrong caption"
EMBEDDED_FORCED = "English forced decoy"
EMBEDDED_HOST = ("MoonfinNativeTests/PlaybackInformationTests/"
                 "testStockJellyfinIPhoneMovieEmbeddedTextKeepsExactNativeAudioAndOption")
EMBEDDED_UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneMovieEmbeddedText"
AUDIO_HOST = "MoonfinNativeTests/PlaybackInformationTests/testStockJellyfinIPhoneMovieAACDeliversTheExactNativeAudio"
AUDIO_UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneMovieDetailsAAC"
AAC_TEXT_MOVIES = (
    dict(MOVIES[0], text="embedded", variant="direct"),
    dict(MOVIES[1], text="subrip", variant="incompatible"),
    {"title": "East Signal Test Feature", "codec": "h264", "encoder": "libx264", "start": 12,
     "text": "subrip", "variant": "direct"},
    {"title": "South Signal Test Feature", "codec": "h264", "encoder": "libx264", "start": 13,
     "text": "embedded", "variant": "ambiguous"},
)
TV_AUDIO_HOST = "MoonfinNativeTVTests/PlaybackInformationTests/testStockJellyfinAppleTVMovieAACDeliversTheExactNativeAudio"
TV_AUDIO_UI = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinAppleTVMovieDetailsAAC"
AUDIO_TONES = (("eng", "English Dialogue", 440), ("jpn", "Japanese Dialogue", 880))
TV_EMBEDDED_HOST = ("MoonfinNativeTVTests/PlaybackInformationTests/"
                    "testStockJellyfinAppleTVMovieEmbeddedTextKeepsExactNativeAudioAndOption")
TV_EMBEDDED_UI = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinAppleTVMovieEmbeddedText"


class NativeMovieRelay(DIAGNOSTICS["DiagnosticRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def exchange(self):
        route = urlsplit(self.path)
        refused = getattr(self.server, "refused_subtitle", None)
        if self.command == "GET" and refused:
            path = f"/Videos/{refused['item']}/{refused['source']}/Subtitles/{refused['track']}/Stream.js"
            if route.path == path:
                self.observe_response(route.path, {}, b"", 302)
                location = "/fixture/unexpected-subtitle" if getattr(self.server, "text_approval_event", None) else (
                    f"http://localhost:{self.server.server_port}/fixture/unexpected-subtitle"
                )
                self.send_response(302)
                self.send_header("Location", location)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            if route.path == "/fixture/unexpected-subtitle":
                with self.server.lock:
                    self.server.receipt["events"].append(dict(event="redirect", item=refused["item"], status=404,
                                                              authorized=False))
                return self.reply(404)
        return super().exchange()

    do_GET = exchange

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if getattr(self.server, "records_webvtt", False) and self.command == "GET" and query.get("fields") == "MediaSources":
            fields = path.strip("/").split("/")
            if (len(fields) == 4 and fields[:3] == ["Users", self.server.viewer_id, "Items"]
                    and fields[3] in self.server.webvtt_movies):
                token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
                with self.server.lock:
                    self.server.receipt["events"].append(dict(
                        event=getattr(self.server, "text_approval_event", "webvttApproval"), item=fields[3], status=status,
                        authorized=bool(token and token[1] in self.server.tokens),
                    ))
        if getattr(self.server, "records_subtitle_route", False) and path.endswith(".m3u8") and "playsessionid" in query:
            with self.server.lock:
                event = next((row for row in reversed(self.server.receipt["events"])
                              if row["event"] == "hls" and row["session"] == query["playsessionid"]
                              and "hlsSubtitleMethod" not in row), None)
                if event:
                    event["hlsSubtitleMethod"] = query.get("subtitlemethod")
                    event["hlsSubtitleIndex"] = int(query.get("subtitlestreamindex", "-1"))
                    if getattr(self.server, "embedded_audio", False) or getattr(self.server, "episode_aac_sidecar", False):
                        event["hlsAudioIndex"] = int(query.get("audiostreamindex", "-1"))
        records_owner = (getattr(self.server, "embedded_text", False) or getattr(self.server, "embedded_audio", False)
                         or getattr(self.server, "records_webvtt", False))
        if records_owner and path == "/Videos/ActiveEncodings" and self.command == "DELETE":
            with self.server.lock:
                matching = [row for row in self.server.receipt["events"] if row.get("session") == query.get("playsessionid")]
                owner = next((row["item"] for row in matching if row["event"] == "negotiate"), None)
                release = next((row for row in reversed(matching) if row["event"] == "encoderRelease"), None)
                if owner and release:
                    release["item"] = owner

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        fields = urlsplit(self.path).path.strip("/").split("/")
        if status == 200 and self.command == "POST" and len(fields) == 3 and fields[0] == "Items" and fields[2] == "PlaybackInfo":
            info = json.loads(body)
            with self.server.lock:
                for event in reversed(self.server.receipt["events"]):
                    if event["event"] == "negotiate" and event["item"] == fields[1] and event["session"] is None:
                        event["session"] = info.get("PlaySessionId")
                        if getattr(self.server, "records_webvtt", False):
                            source = next((row for row in info.get("MediaSources", [])
                                           if row["Id"].casefold() == (event["source"] or "").casefold()), {})
                            event["offeredAutomaticAudioIndex"] = source.get("DefaultAudioStreamIndex")
                            event["reportedContainer"] = source.get("Container")
                        break
        super().reply(status, body, content_type, headers)


def write_embedded_movie(root, plain, output, ambiguous, replace_subtitles=False):
    captions = [("fra", "Selected French", EMBEDDED_CUE, "0"), ("deu", "Default German", EMBEDDED_GERMAN, "default"),
                ("eng", "Forced English", EMBEDDED_FORCED, "forced")]
    if ambiguous:
        captions.append(("fra", "Competing French", "French competing line", "0"))
    inputs, maps, metadata = [], [], []
    for index, (language, title, cue, disposition) in enumerate(captions):
        file = root / f"embedded-{index}.srt"
        file.write_text(f"1\n00:00:03,000 --> 00:00:35,000\n{cue}\n")
        inputs += ["-i", str(file)]
        maps += ["-map", f"{index + 1}:0"]
        metadata += [f"-metadata:s:s:{index}", f"language={language}", f"-metadata:s:s:{index}", f"handler_name={title}",
                     f"-disposition:s:{index}", disposition]
    base_tracks = ["-map", "0:v", "-map", "0:a"] if replace_subtitles else ["-map", "0"]
    subprocess.run([
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-i", str(plain), *inputs, *base_tracks, *maps,
        "-c", "copy", "-c:s", "mov_text", *metadata, "-movflags", "+faststart", str(output),
    ], check=True)
    actual = subprocess.check_output([
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-i", str(output), "-map", "0:s:0", "-f", "srt", "pipe:1",
    ]).decode()
    assert EMBEDDED_CUE in actual


def write_aac_movie(root, movie, output):
    tracks = AUDIO_TONES + (("jpn", "Japanese Commentary", 1210),) if movie.get("ambiguous") else AUDIO_TONES
    captions = root / "automatic.srt"
    captions.write_text("1\n00:00:03,000 --> 00:00:35,000\nAutomatic English caption\n")
    inputs, maps, metadata = [], [], []
    for index, (language, role, tone) in enumerate(tracks):
        inputs += ["-f", "lavfi", "-i", f"sine=frequency={tone}:duration=42"]
        maps += ["-map", f"{index + 1}:a:0"]
        metadata += [f"-metadata:s:a:{index}", f"language={language}", f"-metadata:s:a:{index}", f"handler_name={role}",
                     f"-disposition:a:{index}", "default" if index == 0 else "0"]
    # The compatible fallback can copy video. Give it seekable segment boundaries.
    segment_keyframes = ["-g", "24", "-keyint_min", "24", "-sc_threshold", "0"] if movie.get("ambiguous") or movie.get("variant") == "ambiguous" else []
    subprocess.run([
        "ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=navy:s=640x360:r=24:d=42",
        *inputs, "-i", str(captions), "-map", "0:v:0", *maps, "-map", f"{len(tracks) + 1}:s:0",
        "-c:v", movie["encoder"], *segment_keyframes, "-pix_fmt", "yuv420p", "-c:a", "aac", "-c:s", "mov_text", *metadata,
        "-metadata:s:s:0", "language=eng", "-disposition:s:0", "default+forced", "-movflags", "+faststart", str(output),
    ], check=True)
    captions.unlink()


def media_destination(root, title, episode_number=None):
    if episode_number is None:
        stem = f"{title} (2025)"
        return root / "media" / stem, stem
    return root / "media" / WEBVTT_SERIES / "Season 01", f"{WEBVTT_SERIES} S01E{episode_number:02}"


def write_movies(root, forced, external_subrip=False, embedded_text=False, embedded_audio=False, combined_text=False,
                 episode_webvtt=False, episode_aac_webvtt=False, episode_subrip=False):
    movies = EPISODE_AAC_WEBVTT_ITEMS if episode_aac_webvtt else AAC_TEXT_MOVIES if combined_text else (
        EMBEDDED_MOVIES if embedded_text or embedded_audio else SRT_MOVIES if external_subrip else MOVIES
    )
    for number, movie in enumerate(movies, 1):
        folder, stem = media_destination(root, movie["title"], number if episode_webvtt else None)
        (folder / "edl").mkdir(parents=True, exist_ok=episode_webvtt)
        plain = root / "plain.mp4"
        captions = root / "embedded.srt"
        output = folder / f"{stem}.mp4"
        if not embedded_audio and not episode_aac_webvtt:
            DIAGNOSTICS["write_movie"](plain, movie["encoder"], "640x360", duration=42, color="navy", dual_audio=True)
        if combined_text and movie["text"] == "embedded":
            write_aac_movie(root, movie, plain)
            write_embedded_movie(root, plain, output, movie["variant"] == "ambiguous", replace_subtitles=True)
        elif embedded_audio:
            write_aac_movie(root, movie, output)
        elif episode_aac_webvtt:
            write_aac_movie(root, movie, output)
            (folder / f"{stem}.de.srt").write_text("1\n00:00:03,000 --> 00:00:35,000\nExternal decoy cue\n")
        elif embedded_text:
            write_embedded_movie(root, plain, output, movie.get("ambiguous", False))
        else:
            captions.write_text("1\n00:00:03,000 --> 00:00:35,000\nAuthorized embedded movie caption\n")
            subprocess.run([
                "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-i", str(plain), "-i", str(captions),
                "-map", "0", "-map", "1:0", "-c", "copy", "-c:s", "mov_text",
                "-metadata:s:s:0", "language=eng", "-metadata:s:s:0", "handler_name=Movie English",
                "-disposition:s:0", "default+forced" if forced else "default", "-movflags", "+faststart", str(output),
            ], check=True)
            captions.unlink()
            (folder / f"{stem}.de.srt").write_text("1\n00:00:03,000 --> 00:00:35,000\nExternal decoy cue\n")
        plain.unlink(missing_ok=True)
        if episode_webvtt:
            if number == 1:
                (folder.parent / "tvshow.nfo").write_text(f"<tvshow><title>{WEBVTT_SERIES}</title><year>2025</year></tvshow>\n")
            metadata = (f"<episodedetails><title>{movie['title']}</title><season>1</season><episode>{number}</episode>"
                        f"<aired>2025-01-{number:02}</aired></episodedetails>\n")
        else:
            metadata = f"<movie><title>{movie['title']}</title><year>2025</year></movie>\n"
        (folder / f"{stem}.nfo").write_text(metadata)
        if external_subrip or (combined_text and movie["text"] == "subrip"):
            if combined_text:
                (folder / f"{stem}.de.srt").write_text("1\n00:00:03,000 --> 00:00:35,000\nExternal decoy cue\n")
            cue = episode_subrip_cue(movie["title"]) if episode_subrip else SRT_CUE
            (folder / f"{stem}.fr.srt").write_text(f"1\n00:00:03,000 --> 00:00:35,000\n{cue}\n")
        (folder / "edl" / f"{stem}.edl").write_text(f"0 {movie['start']} 0\n")


def prepare(address, forced, external_subrip=False, embedded_text=False, embedded_audio=False, combined_text=False,
            episode_webvtt=False, episode_aac_webvtt=False, episode_subrip=False):
    movies = EPISODE_AAC_WEBVTT_ITEMS if episode_aac_webvtt else AAC_TEXT_MOVIES if combined_text else (
        EMBEDDED_MOVIES if embedded_text or embedded_audio else SRT_MOVIES if external_subrip else MOVIES
    )
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    assert admin.request("/System/Info/Public")["Version"].startswith("12.4")
    admin.add_library(LIBRARY, "tvshows" if episode_webvtt else "movies", "/media")
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    user = login["User"]
    assert not user["Policy"]["IsAdministrator"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    user_id = user["Id"]
    sleep(2)
    admin.request("/Library/Refresh", "POST")
    item_type = "Episode" if episode_webvtt else "Movie"
    query = urlencode({"Recursive": "true", "IncludeItemTypes": item_type, "Fields": "MediaSources"})
    for _ in range(45):
        items = viewer.request(f"/Users/{user_id}/Items?{query}")["Items"]
        by_title = {row["Name"]: row for row in items if len(row.get("MediaSources", [])) == 1}
        if all(movie["title"] in by_title for movie in movies):
            break
        sleep(1)
    else:
        raise RuntimeError(f"The ordinary viewer did not receive the exact stock {item_type} fixtures.")
    candidates = []
    for movie in movies:
        item = by_title[movie["title"]]
        source, = item["MediaSources"]
        assert source["Id"].casefold() == item["Id"].casefold()
        assert source["Container"] == "mp4"
        assert any(track["Codec"] == movie["codec"] and track["Type"] == "Video" for track in source["MediaStreams"])
        embedded = [track for track in source["MediaStreams"] if track["Codec"] == "mov_text" and not track["IsExternal"]]
        selects_embedded = embedded_text or (combined_text and movie["text"] == "embedded")
        selects_subrip = external_subrip or (combined_text and movie["text"] == "subrip")
        if not selects_embedded:
            original_subtitle, = embedded
            if forced:
                assert original_subtitle["Language"] in ("eng", "en") and original_subtitle["IsForced"]
            if not embedded_audio:
                assert any(track["Codec"] in {"srt", "subrip"} and track["IsExternal"] for track in source["MediaStreams"])
        assert viewer.request(f"/Plugins/Edl/ByItem/{item['Id']}?mediaSourceId={source['Id']}").decode().strip() == f"0 {movie['start']} 0"
        candidate = dict(title=movie["title"], item=item["Id"], source=source["Id"], startTicks=movie["start"] * 10_000_000)
        if embedded_audio:
            audio = [track for track in source["MediaStreams"] if track["Type"] == "Audio"]
            assert all(track["Codec"] == "aac" and track["Profile"] == "LC" and track["Channels"] == 1
                       and track["IsExternal"] is False for track in audio)
            english, = [track for track in audio if track["Language"] in {"eng", "en"}]
            japanese = [track for track in audio if track["Language"] in {"jpn", "ja"}]
            assert english["IsDefault"] and len(japanese) == (2 if movie.get("ambiguous") else 1)
            selected, = [track for track in japanese if track["Title"] == "Japanese Dialogue"]
            assert not selected["IsDefault"]
            candidate.update(track=selected["Index"], audioName=selected["DisplayTitle"],
                             defaultTone=AUDIO_TONES[0][2], selectedTone=AUDIO_TONES[1][2])
        if episode_aac_webvtt:
            japanese = [track for track in source["MediaStreams"] if track["Type"] == "Audio" and track["Language"] == "jpn"]
            assert len(japanese) == (2 if movie.get("ambiguous") else 1)
            assert all(track["Codec"] == "aac" and track["Profile"] == "LC" and track["Channels"] == 1
                       and track["IsExternal"] is False and track["IsDefault"] is False for track in japanese)
            selected, = [track for track in japanese if track["Title"] == "Japanese Dialogue"]
            assert [track for track in source["MediaStreams"] if track["Index"] == selected["Index"]] == [selected]
            candidate.update(audioIndex=selected["Index"], audioName=selected["DisplayTitle"])
        if selects_embedded:
            french = [track for track in embedded if track["Language"] in {"fra", "fre", "fr"}]
            full = sorted((track for track in french if not track["IsForced"]), key=lambda track: track["Index"])
            assert len(full) == (2 if movie.get("ambiguous", False) or movie.get("variant") == "ambiguous" else 1)
            assert len([track for track in embedded if track["Language"] in {"eng", "en"} and track["IsForced"]]) == 1
            assert any(track["Language"] in {"deu", "ger", "de"} and track["IsDefault"] for track in embedded)
            assert len(embedded) == len(full) + 2 and not any(track["IsExternal"] for track in source["MediaStreams"])
            selected = full[0]
            name = selected["DisplayTitle"]
            if sum(track["DisplayTitle"] == name for track in embedded) > 1:
                name += f" (Track {selected['Index']})"
            caption = dict(captionName=name, cue=EMBEDDED_CUE,
                           decoys=[EMBEDDED_GERMAN, EMBEDDED_FORCED, "French competing line"])
            caption["captionTrack" if combined_text else "track"] = selected["Index"]
            candidate.update(caption)
        if selects_subrip:
            sidecar, = [track for track in source["MediaStreams"] if track["IsExternal"]
                        and track["Codec"] in {"srt", "subrip"} and track["Language"] in {"fra", "fre", "fr"}]
            assert sidecar["Path"].endswith(".fr.srt") and sidecar["DisplayTitle"]
            assert [track for track in source["MediaStreams"] if track["Index"] == sidecar["Index"]] == [sidecar]
            path = f"/Videos/{item['Id']}/{source['Id']}/Subtitles/{sidecar['Index']}/Stream.js"
            subtitle = viewer.request(path)
            subtitle_text = subtitle.decode() if isinstance(subtitle, bytes) else json.dumps(subtitle)
            cue = episode_subrip_cue(movie["title"]) if episode_subrip else SRT_CUE
            assert cue in subtitle_text
            caption = dict(captionName=sidecar["DisplayTitle"], cue=cue)
            caption["captionTrack" if combined_text else "track"] = sidecar["Index"]
            if combined_text:
                caption["decoys"] = ["Automatic English caption", "External decoy cue"]
            candidate.update(caption)
        if combined_text:
            candidate.update(textFormat=movie["text"], variant=movie["variant"])
        candidates.append(candidate)
    library, = [row["Id"] for row in viewer.request(f"/Users/{user_id}/Views")["Items"] if row["Name"] == LIBRARY]
    caption = "embedded English forced MOV_TEXT" if forced else "embedded MOV_TEXT"
    if embedded_audio:
        print("Verified canonical stock MP4 sources with exact Japanese and English AAC-LC roles, forced caption, and original EDL starts.", flush=True)
    elif embedded_text:
        print("Verified canonical stock MP4 sources, exact French and default/forced MOV_TEXT tracks, and original EDL starts.", flush=True)
    else:
        print(f"Verified canonical stock MP4 sources, actual {caption} and external SRT, and distinct real EDLs.", flush=True)
    return user_id, password, library, candidates



def webvtt_cue(title):
    return f"{title.split()[0]} WebVTT selected cue"


def episode_subrip_cue(title):
    return f"{title.split()[0]} SubRip selected cue"


def write_movie_webvtt(root, episode_webvtt=False):
    for number, movie in enumerate(SRT_MOVIES, 1):
        folder, stem = media_destination(root, movie["title"], number if episode_webvtt else None)
        (folder / f"{stem}.fr.vtt").write_text(
            f"WEBVTT\n\n00:03.000 --> 00:36.000\n{webvtt_cue(movie['title'])}\n"
        )


def prepare_movie_webvtt(address, viewer_id, password, candidates, episode_webvtt=False, episode_subrip=False):
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    assert login["User"]["Id"] == viewer_id and not login["User"]["Policy"]["IsAdministrator"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    verified = []
    series_ids = set()
    for movie in candidates:
        item = viewer.request(f"/Users/{viewer_id}/Items/{movie['item']}?Fields=MediaSources")
        source, = item["MediaSources"]
        assert item["Type"] == ("Episode" if episode_webvtt else "Movie") and source["Container"] == "mp4"
        if episode_webvtt:
            assert item["SeriesId"] and item["SeriesName"] == WEBVTT_SERIES
            series_ids.add(item["SeriesId"])
        assert item["Id"].casefold() == movie["item"].casefold() == source["Id"].casefold() == movie["source"].casefold()
        subtitle, = [track for track in source["MediaStreams"] if track["Type"] == "Subtitle"
                    and track["IsExternal"] is True and track["Codec"] in {"vtt", "webvtt"}
                    and track["Language"] in {"fra", "fre", "fr"}]
        same_language_decoy, = [track for track in source["MediaStreams"] if track["Index"] == movie["track"]
                                and track["Language"] == subtitle["Language"]]
        assert subtitle["Path"].endswith(".fr.vtt") and subtitle["DisplayTitle"] != same_language_decoy["DisplayTitle"]
        assert subtitle["Index"] != same_language_decoy["Index"]
        assert [track for track in source["MediaStreams"] if track["Index"] == subtitle["Index"]] == [subtitle]
        path = f"/Videos/{item['Id']}/{source['Id']}/Subtitles/{subtitle['Index']}/Stream.js"
        payload = viewer.request(path)
        cue, = (json.loads(payload) if isinstance(payload, bytes) else payload)["TrackEvents"]
        expected = webvtt_cue(movie["title"])
        assert cue["StartPositionTicks"] == 30_000_000 and cue["EndPositionTicks"] == 360_000_000
        assert cue["Text"] == expected and SRT_CUE not in cue["Text"]
        automatic_audio, = [track for track in source["MediaStreams"] if track["Type"] == "Audio" and track["IsDefault"]]
        verified_caption = dict(movie, automaticAudioIndex=automatic_audio["Index"])
        if not episode_subrip:
            verified_caption.update(track=subtitle["Index"], captionName=subtitle["DisplayTitle"], cue=expected)
        verified.append(verified_caption)
    if episode_webvtt:
        assert len(series_ids) == 1
    print("Verified each exact canonical MP4 WebVTT sidecar and its original cue time beside the same-language SubRip.", flush=True)
    return verified


def verify_aac_off_fallback(root, events):
    selections = {
        (entry["item"].replace("-", "").lower(), entry["requestedAudioIndex"])
        for entry in events if entry["event"] == "negotiate" and entry.get("requestedAudioIndex") is not None
        and entry.get("requestedSubtitleIndex") == -1
        and any(row["event"] == "hls" and row["session"] == entry["session"] and row["status"] == 200 for row in events)
    }
    for item, index in sorted(selections):
        logs = list((root / "config/log").glob(f"FFmpeg.*_{item}_*.log"))
        assert logs, f"Expected stock FFmpeg output for selected AAC track {index}"
        for path in logs:
            lines = path.read_text(errors="replace").splitlines()
            mappings = [line.strip() for line in lines if re.match(r"^\s*Stream #\d+:\d+.* -> #\d+:\d+", line)]
            assert len(mappings) == 2 and any(re.match(rf"^Stream #0:{index}\b.* -> #0:1 \(copy\)$", line)
                                              for line in mappings), mappings
            # Stock may retain SubtitleMethod=Encode with index -1, but it must not render a subtitle.
            commands = [line for line in lines if line.startswith("/usr/lib/jellyfin-ffmpeg/ffmpeg ")]
            assert commands and not any(re.search(r"\b(?:subtitles|ass|overlay)\s*=", command)
                                        for command in commands), "Stock FFmpeg received a subtitle filter"
            print(f"Stock AAC + Off FFmpeg selected {index} with no subtitle mapping or filter: {mappings}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--plugin-build", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--apple-tv", action="store_true", help="Use the signed Apple TV selectors and an embedded forced cue.")
    parser.add_argument("--external-subrip", action="store_true", help="Verify exact external SubRip startup and redirect refusal.")
    parser.add_argument("--external-webvtt", action="store_true",
                        help="Verify canonical iPhone WebVTT startup, exact fallback, and redirect refusal.")
    parser.add_argument("--episode-webvtt", action="store_true",
                        help="Verify the matching canonical iPhone Episode with an explicitly selected external WebVTT.")
    parser.add_argument("--episode-aac-webvtt", action="store_true",
                        help="Verify explicit canonical iPhone Episode AAC and WebVTT, ambiguous fallback and redirect refusal.")
    parser.add_argument("--episode-subrip", action="store_true",
                        help="Verify canonical iPhone Episode SubRip with Automatic and explicit AAC, fallback and redirect refusal.")
    parser.add_argument("--embedded-text", action="store_true", help="Verify embedded MOV_TEXT startup and exact fallbacks.")
    parser.add_argument("--embedded-aac", action="store_true", help="Verify explicit AAC startup and exact fallbacks.")
    parser.add_argument("--aac-text", action="store_true",
                        help="Verify explicit AAC with embedded MOV_TEXT or external SubRip.")
    parser.add_argument("--aac-subtitles-off", action="store_true",
                        help="Verify one explicit AAC selection together with explicit Subtitles Off.")
    parser.add_argument("--only-testing", action="append", metavar="SELECTOR",
                        help="Run a named selector from the selected fixture batch. Repeat for multiple selectors.")
    parser.add_argument("--fallback-only", action="store_true",
                        help="Check only the incompatible Movie’s exact server fallback.")
    args = parser.parse_args()
    if sum((args.embedded_text, args.embedded_aac, args.external_subrip, args.external_webvtt,
            args.episode_webvtt, args.episode_aac_webvtt, args.episode_subrip)) > 1:
        parser.error("Choose one track fixture per run")
    if args.aac_subtitles_off and (not args.embedded_aac or args.fallback_only):
        parser.error("--aac-subtitles-off requires the embedded AAC fixture and its combined selectors")
    if args.aac_text and (not args.embedded_aac or args.aac_subtitles_off or args.fallback_only):
        parser.error("--aac-text requires the embedded AAC fixture and its two caption formats")
    episode_aac_sidecar = args.episode_aac_webvtt or args.episode_subrip
    episode_webvtt = args.episode_webvtt or episode_aac_sidecar
    webvtt = args.external_webvtt or episode_webvtt
    if webvtt and (args.apple_tv or args.fallback_only):
        parser.error("The external WebVTT modes run one complete canonical iPhone workflow")
    if args.result_bundle.exists():
        parser.error("--result-bundle must be fresh")
    with TemporaryDirectory(prefix="moonfin-stock-movie-subtitles-off-") as temp:
        root = Path(temp)
        writes_sidecars = args.external_subrip or webvtt
        write_movies(root, forced=args.apple_tv or writes_sidecars or args.embedded_aac, external_subrip=writes_sidecars,
                     embedded_text=args.embedded_text, embedded_audio=args.embedded_aac, combined_text=args.aac_text,
                     episode_webvtt=episode_webvtt, episode_aac_webvtt=episode_aac_sidecar,
                     episode_subrip=args.episode_subrip)
        if webvtt:
            write_movie_webvtt(root, episode_webvtt=episode_webvtt)
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        (root / "cache").mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            viewer, password, library, candidates = prepare(
                address, forced=args.apple_tv or writes_sidecars or args.embedded_aac, external_subrip=writes_sidecars,
                embedded_text=args.embedded_text, embedded_audio=args.embedded_aac, combined_text=args.aac_text,
                episode_webvtt=episode_webvtt, episode_aac_webvtt=episode_aac_sidecar, episode_subrip=args.episode_subrip,
            )
            if webvtt:
                candidates = prepare_movie_webvtt(address, viewer, password, candidates, episode_webvtt=episode_webvtt,
                                                  episode_subrip=args.episode_subrip)
            with ThreadingHTTPServer(("127.0.0.1", 0), NativeMovieRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.viewer_id = viewer
                relay.fixture_item = candidates[1]["item"]
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.lock, relay.released = Lock(), Event()
                relay.receipt, relay.tokens = {"events": []}, set()
                relay.quality_stop = None
                relay.inline_scrub = None
                relay.inline_capture = None
                relay.recognizes_subtitle_reads = True
                relay.records_subtitle_route = writes_sidecars or args.embedded_text or args.embedded_aac
                relay.embedded_text = args.embedded_text
                relay.embedded_audio = args.embedded_aac
                relay.episode_aac_sidecar = episode_aac_sidecar
                relay.records_webvtt = webvtt
                if args.episode_subrip:
                    relay.text_approval_event = "episodeTextApproval"
                if webvtt:
                    relay.webvtt_movies = {movie["item"] for movie in candidates}
                if writes_sidecars:
                    relay.refused_subtitle = candidates[2]
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                env = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": VIEWER,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_IPHONE_MOVIE_SUBTITLES_OFF": json.dumps(candidates),
                    "TEST_RUNNER_MOONFIN_IPHONE_MOVIE_SUBTITLES_OFF_FALLBACK": "1" if args.fallback_only else "",
                })
                if args.apple_tv:
                    env["TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED"] = library
                if args.embedded_aac:
                    platform = "TV" if args.apple_tv else "IPHONE"
                    env[f"TEST_RUNNER_MOONFIN_{platform}_MOVIE_AAC"] = json.dumps(candidates)
                    host = TV_AUDIO_HOST if args.apple_tv else AUDIO_HOST
                    ui = TV_AUDIO_UI if args.apple_tv else AUDIO_UI
                    tests = (f"{ui}UsesExactIncompatibleFallback",) if args.fallback_only else (
                        host, *(f"{ui}{case}" for case in
                                ("KeepsExactDirectPlay", "UsesExactIncompatibleFallback", "UsesExactAmbiguousFallback"))
                    )
                    if args.aac_subtitles_off:
                        combined_host = host.replace("AACDeliversTheExactNativeAudio",
                                                     "AACAndOffDeliverExactNativeAudioWithoutCaptions")
                        fallback = "Incompatible" if args.apple_tv else "Ambiguous"
                        tests = (combined_host, f"{ui}AndOffKeepExactDirectPlay",
                                 f"{ui}AndOffUseExact{fallback}Fallback")
                    if args.aac_text:
                        combined_host = host.replace("AACDeliversTheExactNativeAudio", "AACWithTextDeliversExactNativeTracks")
                        fallback = "SubRipUsesExactIncompatibleFallback" if args.apple_tv else "EmbeddedUsesExactAmbiguousFallback"
                        tests = (combined_host, f"{ui}WithEmbeddedKeepsExactDirectPlay",
                                 f"{ui}WithSubRipKeepsExactDirectPlay", f"{ui}With{fallback}")
                    if args.apple_tv:
                        tests = (TV_SEED, *tests)
                elif args.embedded_text:
                    platform = "TV" if args.apple_tv else "IPHONE"
                    env[f"TEST_RUNNER_MOONFIN_{platform}_MOVIE_EMBEDDED_TEXT"] = json.dumps(candidates)
                    ui = TV_EMBEDDED_UI if args.apple_tv else EMBEDDED_UI
                    host = TV_EMBEDDED_HOST if args.apple_tv else EMBEDDED_HOST
                    cases = ("UsesExactIncompatibleFallback",) if args.fallback_only else (
                        "KeepsExactDirectPlay", "UsesExactIncompatibleFallback", "UsesExactAmbiguousFallback",
                    )
                    tests = (host,) if not args.fallback_only else ()
                    if args.apple_tv:
                        tests = (TV_SEED, *tests)
                    tests += tuple(f"{ui}{case}" for case in cases)
                elif args.episode_subrip:
                    env["TEST_RUNNER_MOONFIN_IPHONE_EPISODE_EXTERNAL_SUBRIP"] = json.dumps(candidates)
                    tests = (EPISODE_SUBRIP_UI,)
                elif webvtt:
                    if args.episode_aac_webvtt:
                        env["TEST_RUNNER_MOONFIN_IPHONE_EPISODE_AAC_WEBVTT"] = json.dumps(candidates)
                        tests = (EPISODE_AAC_WEBVTT_UI,)
                    else:
                        item_type = "EPISODE" if episode_webvtt else "MOVIE"
                        env[f"TEST_RUNNER_MOONFIN_IPHONE_{item_type}_EXTERNAL_WEBVTT"] = json.dumps(candidates)
                        tests = (EPISODE_WEBVTT_UI if episode_webvtt else WEBVTT_UI,)
                elif args.external_subrip:
                    platform = "TV" if args.apple_tv else "IPHONE"
                    env[f"TEST_RUNNER_MOONFIN_{platform}_MOVIE_EXTERNAL_SUBRIP"] = json.dumps(candidates)
                    ui = TV_SRT_UI if args.apple_tv else SRT_UI
                    host = TV_SRT_HOST if args.apple_tv else SRT_HOST
                    cases = ("UsesExactFallback",) if args.fallback_only else (
                        "KeepsExactDirectPlay", "UsesExactFallback", "RefusesRedirect",
                    )
                    tests = (host,) if not args.fallback_only else ()
                    if args.apple_tv:
                        tests = (TV_SEED, *tests)
                    tests += tuple(f"{ui}{case}" for case in cases)
                elif args.apple_tv:
                    env["TEST_RUNNER_MOONFIN_TV_MOVIE_SUBTITLES_OFF"] = json.dumps(candidates)
                    tests = (TV_SEED, TV_FALLBACK) if args.fallback_only else (TV_SEED, TV_AVKIT, TV_DIRECT, TV_FALLBACK)
                else:
                    tests = (UI,) if args.fallback_only else (AVKIT, UI)
                if args.only_testing:
                    if not set(args.only_testing).issubset(tests):
                        parser.error("--only-testing must identify selectors in the selected fixture batch")
                    tests = tuple(args.only_testing)
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", "MoonfinNativeTV" if args.apple_tv else "MoonfinNative", "-destination", f"id={args.device}",
                        "-derivedDataPath", str(args.derived_data), "-resultBundlePath", str(args.result_bundle),
                        "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", *(f"-only-testing:{test}" for test in tests),
                    ], env=env, check=True)
                    summary = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle),
                    ]))
                    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
                    if args.aac_subtitles_off:
                        verify_aac_off_fallback(root, relay.receipt["events"])
                finally:
                    relay.shutdown()
                    thread.join()
                    print(json.dumps(relay.receipt, sort_keys=True), flush=True)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
