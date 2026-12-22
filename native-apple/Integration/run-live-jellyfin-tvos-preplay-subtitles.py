#!/usr/bin/env python3
"""Serve two stock Jellyfin editions and a deterministic pre-play subtitle provider for signed Apple TV tests."""

import argparse
from array import array
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import re
from pathlib import Path
from runpy import run_path
import secrets
import shutil
import subprocess
import sys
import signal
import tempfile
import time
from urllib.parse import urlencode


NATIVE = Path(__file__).resolve().parents[1]
SHARED = run_path(NATIVE / "Integration/run-live-jellyfin.py")
RUN = SHARED["run"]
JELLYFIN = SHARED["Jellyfin"]
TITLE = SHARED["EDL_TITLE"]
VIEWER = "subtitle-viewer"
PHONE_GUEST = "subtitle-guest"
PHONE_OTHER_SERIES = "Moonfin Subtitle Decoy Series"
PHONE_OTHER_LIBRARY = "Moonfin Other TV"
DEVICE = "fixture-preplay-remote-subtitles-tv"


def build_plugin(source, destination, command):
    RUN("docker", "run", "--rm", "--mount", f"type=bind,source={source},target=/source,readonly",
        "--mount", f"type=bind,source={destination},target=/out",
        "mcr.microsoft.com/dotnet/sdk:10.0", "sh", "-c", command)


def prepare_media(media, french_default, without_alternate_subtitles, without_alternate_language_metadata, series_primary):
    SHARED["fixture_media"](media, series_primary, False)
    folder = media / f"movies/{TITLE} (2025)"
    original = folder / folder.name
    editions = [folder / f"{folder.name} - {name}" for name in ("A Theatrical", "Z Extended")]
    for edition in editions:
        for suffix in [".nfo", ".mp4", ".en.srt", ".fr.srt"]:
            shutil.copyfile(str(original) + suffix, str(edition) + suffix)
        (folder / "edl" / f"{edition.name}.edl").write_text(SHARED["EDL"])
    selected = editions[1]
    if french_default or without_alternate_subtitles:
        Path(str(selected) + ".en.srt").unlink()
    if without_alternate_subtitles:
        Path(str(selected) + ".fr.srt").unlink()
    with_audio = folder / "two-tracks.mp4"
    selected_streams = ["-map", "0:v", "-map", "0:a"] if without_alternate_subtitles else ["-map", "0"]
    selected_audio_language = "und" if without_alternate_language_metadata else "jpn"
    RUN("ffmpeg", "-nostdin", "-loglevel", "error", "-i", str(selected) + ".mp4",
        "-f", "lavfi", "-i", "sine=frequency=880:duration=24", *selected_streams, "-map", "1:a",
        "-c", "copy", "-c:a:1", "aac", "-metadata:s:a:1", f"language={selected_audio_language}",
        "-disposition:a:1", "0", "-movflags", "+faststart", str(with_audio))
    with_audio.replace(str(selected) + ".mp4")
    for suffix in [".nfo", ".mp4", ".en.srt", ".fr.srt"]:
        Path(str(original) + suffix).unlink()
    return folder, selected


def prepare_primary_series(media, player_primary):
    series = SHARED["SMART_SERIES"]
    season = media / "television" / f"{series} (2025)" / "Season 01"
    (season / "edl").mkdir()
    for episode in (1, 2):
        stem = season / f"{series} S01E{episode:02d}"
        (season / "edl" / f"{stem.name}.edl").write_text("0 9 0\n" if episode == 2 else "0 6 0\n")
        if episode == 2:
            Path(str(stem) + ".de.srt").write_text("1\n00:00:05,000 --> 00:00:21,000\nSeries German decoy 2\n")
        for suffix, cue in [(".en.srt", f"Series full caption {episode}"), (".en.forced.srt", f"Series forced decoy {episode}")]:
            Path(str(stem) + suffix).write_text(f"1\n00:00:05,000 --> 00:00:21,000\n{cue}\n")
        if player_primary:
            media_file = stem.with_suffix(".mp4")
            native_text = season / "native-french.srt"
            native_text.write_text(f"1\n00:00:05,000 --> 00:00:21,000\nSeries native French {episode}\n")
            with_caption = season / "with-native-caption.mp4"
            RUN("ffmpeg", "-nostdin", "-loglevel", "error", "-i", str(media_file), "-i", str(native_text),
                "-map", "0", "-map", "1:0", "-c", "copy", "-c:s", "mov_text",
                "-metadata:s:s:0", "language=fra", "-metadata:s:s:0", "handler_name=French",
                "-disposition:s:0", "0", "-movflags", "+faststart", str(with_caption))
            with_caption.replace(media_file)
            native_text.unlink()
        if episode == 2:
            media_file = stem.with_suffix(".mp4")
            with_audio = season / "second-audio.mp4"
            RUN("ffmpeg", "-nostdin", "-loglevel", "error", "-i", str(media_file),
                "-f", "lavfi", "-i", "sine=frequency=880:duration=24", "-map", "0", "-map", "1:a",
                "-c", "copy", "-c:a:1", "aac", "-metadata:s:a:1", "language=jpn",
                "-disposition:a:1", "0", "-movflags", "+faststart", str(with_audio))
            with_audio.replace(media_file)


def extend_phone_series_playback(media):
    series = SHARED["SMART_SERIES"]
    season = media / "television" / f"{series} (2025)" / "Season 01"
    for episode in (1, 2):
        stem = season / f"{series} S01E{episode:02d}"
        original = stem.with_suffix(".mp4")
        extended = season / "extended-phone-episode.mp4"
        # Keep iPhone menu interaction within the selected episode on busy simulators.
        RUN("ffmpeg", "-nostdin", "-loglevel", "error", "-stream_loop", "-1", "-i", str(original),
            "-t", "120", "-map", "0", "-c", "copy", "-movflags", "+faststart", str(extended))
        extended.replace(original)
        for sidecar in season.glob(f"{stem.name}.*.srt"):
            cues = sidecar.read_text()
            sidecar.write_text(cues.replace("00:00:21,000", "00:01:55,000"))


def prepare_series_audio(media):
    season = media / "television" / f"{SHARED['SMART_SERIES']} (2025)" / "Season 01"
    for episode in (1, 2):
        file = (season / f"{SHARED['SMART_SERIES']} S01E{episode:02d}").with_suffix(".mp4")
        replacement = season / "series-audio.mp4"
        choices = [("eng", 440), ("jpn", 880)]
        if episode == 2:
            choices.insert(1, ("deu", 660))
        args = ["-stream_loop", "-1", "-i", str(file)]
        for _, frequency in choices:
            args.extend(["-f", "lavfi", "-i", f"sine=frequency={frequency}:duration=90"])
        args.extend(["-map", "0:v", "-c:v", "copy"])
        for index, (language, _) in enumerate(choices):
            args.extend(["-map", f"{index + 1}:a", f"-metadata:s:a:{index}", f"language={language}",
                         f"-disposition:a:{index}", "default" if index == 0 else "0"])
        RUN("ffmpeg", "-nostdin", "-loglevel", "error", *args, "-c:a", "aac", "-t", "90",
            "-movflags", "+faststart", str(replacement))
        replacement.replace(file)
        for language, frequency in choices:
            exact_file_audio(file, language, frequency)


def prepare_phone_embedded_captions(media):
    series = SHARED["SMART_SERIES"]
    season = media / "television" / f"{series} (2025)" / "Season 01"
    for episode in (1, 2):
        stem = season / f"{series} S01E{episode:02d}"
        original = stem.with_suffix(".mp4")
        french = season / "authored-french.srt"
        german = season / "authored-german.srt"
        french.write_text(f"1\n00:00:05,000 --> 00:01:55,000\nNative French dialogue {episode}\n")
        german.write_text(f"1\n00:00:05,000 --> 00:01:55,000\nNative German decoy {episode}\n")
        embedded = season / "phone-embedded-episode.mp4"
        RUN("ffmpeg", "-nostdin", "-loglevel", "error", "-i", str(original), "-i", str(french), "-i", str(german),
            "-map", "0", "-map", "1:0", "-map", "2:0", "-c", "copy", "-c:s", "mov_text",
            "-metadata:s:s:0", "language=fra", "-metadata:s:s:0", "handler_name=French",
            "-metadata:s:s:1", "language=deu", "-metadata:s:s:1", "handler_name=German",
            "-disposition:s:0", "0", "-disposition:s:1", "default", "-movflags", "+faststart", str(embedded))
        embedded.replace(original)
        french.unlink()
        german.unlink()
        Path(str(stem) + ".fr.forced.srt").write_text(
            f"1\n00:00:05,000 --> 00:01:55,000\nForced French decoy {episode}\n")


def prepare_phone_series_decoy(media, separate_library):
    original = media / "television" / f"{SHARED['SMART_SERIES']} (2025)" / "Season 01"
    other = media / ("other-television" if separate_library else "television") / f"{PHONE_OTHER_SERIES} (2025)"
    season = other / "Season 01"
    season.mkdir(parents=True)
    (other / "tvshow.nfo").write_text(f"<tvshow><title>{PHONE_OTHER_SERIES}</title><year>2025</year></tvshow>\n")
    first = original / f"{SHARED['SMART_SERIES']} S01E01"
    decoy = season / f"{PHONE_OTHER_SERIES} S01E01"
    for suffix in [".mp4", ".en.srt", ".en.forced.srt"]:
        shutil.copyfile(str(first) + suffix, str(decoy) + suffix)
    decoy.with_suffix(".nfo").write_text(
        "<episodedetails><title>Decoy Episode</title><season>1</season>"
        "<episode>1</episode><aired>2025-02-01</aired></episodedetails>\n"
    )


def phone_series_identity(administrator, address, viewer_id, details, separate_library):
    password = secrets.token_urlsafe(18)
    guest = administrator.request("/Users/New", "POST", {"Name": PHONE_GUEST, "Password": password})
    set_permission(administrator, guest["Id"], True)
    viewer = JELLYFIN(address)
    authenticated = viewer.request("/Users/AuthenticateByName", "POST", {"Username": PHONE_GUEST, "Pw": password})
    viewer.authorization += ', Token="' + authenticated["AccessToken"] + '"'
    if authenticated["User"]["Id"] == viewer_id:
        raise RuntimeError("The isolation fixture needs a distinct stock viewer.")
    second = exact_media(viewer, guest["Id"], details["second"]["id"])
    if second["SeriesId"] != details["series"] or second["MediaSources"][0]["Id"] != details["second"]["source"]:
        raise RuntimeError("Both stock viewers must see the same exact second episode and file.")
    query = urlencode(dict(Recursive="true", IncludeItemTypes="Series", SearchTerm=PHONE_OTHER_SERIES))
    library_id = None
    if separate_library:
        libraries = viewer.request(f"/Users/{guest['Id']}/Views")["Items"]
        library_id = next(row["Id"] for row in libraries if row["Name"] == PHONE_OTHER_LIBRARY)
        if library_id == details["library"]:
            raise RuntimeError("The audio scope probe requires a separate authorized library.")
        query += "&" + urlencode({"ParentId": library_id})
    user = urlencode({"userId": guest["Id"]})
    for _ in range(45):
        other = next((row for row in viewer.request(f"/Users/{guest['Id']}/Items?{query}")["Items"]
                      if row["Name"] == PHONE_OTHER_SERIES), None)
        if other:
            seasons = viewer.request(f"/Shows/{other['Id']}/Seasons?{user}")["Items"]
            episodes = viewer.request(f"/Shows/{other['Id']}/Episodes?{user}")["Items"]
            if seasons and episodes:
                break
        time.sleep(1)
    else:
        raise RuntimeError("The separately indexed decoy episodes did not become available.")
    first = exact_media(viewer, guest["Id"], episodes[0]["Id"])
    if first["SeriesId"] == details["series"] or not first["MediaSources"][0].get("MediaStreams"):
        raise RuntimeError("The other authorized series must offer its own exact file and captions.")
    return {
        "guest": {"user": PHONE_GUEST, "password": password, "id": guest["Id"]},
        "other": {"id": other["Id"], "title": PHONE_OTHER_SERIES, "season": seasons[0]["Id"], "episode": first["Id"],
                  "library": library_id},
    }


def primary_series_details(viewer, viewer_id, player_primary, series_audio=False, phone_embedded=False):
    series, episodes = viewer.wait_for_smart_series(viewer_id)
    library = next(row for row in viewer.request(f"/Users/{viewer_id}/Views")["Items"] if row["Name"] == "Moonfin Smart TV")
    seasons = viewer.request(f"/Shows/{series['Id']}/Seasons?" + urlencode({"userId": viewer_id}))["Items"]
    fixture = {"library": library["Id"], "series": series["Id"], "season": seasons[0]["Id"]}
    for ordinal, key in [(1, "first"), (2, "second")]:
        episode = exact_media(viewer, viewer_id, episodes[ordinal]["Id"])
        if episode["SeriesId"] != series["Id"]:
            raise RuntimeError("The caption fixture must use two episodes in the same authorized series.")
        source = episode["MediaSources"][0]
        tracks = [track for track in source["MediaStreams"] if track["Type"] == "Subtitle"]
        complete = [track for track in tracks if track.get("IsForced") is not True and track.get("Language") in ("eng", "en")]
        forced = [track for track in tracks if track.get("IsForced") is True and track.get("Language") in ("eng", "en")]
        if len(complete) != 1 or len(forced) != 1:
            raise RuntimeError("Stock must expose one full and one forced English subtitle per episode.")
        requested = f"/Plugins/Edl/ByItem/{episode['Id']}?" + urlencode({"mediaSourceId": source["Id"]})
        if viewer.request(requested).decode().strip() != ("0 6 0" if ordinal == 1 else "0 9 0"):
            raise RuntimeError("Stock did not export the distinct authorized episode EDL.")
        fixture[key] = {"id": episode["Id"], "source": source["Id"], "fullIndex": complete[0]["Index"],
                        "fullName": complete[0]["DisplayTitle"], "forcedName": forced[0]["DisplayTitle"]}
        if series_audio:
            audio = [track for track in source["MediaStreams"] if track["Type"] == "Audio"]
            japanese = [track for track in audio if track.get("Language") == "jpn"]
            expected = ["eng", "jpn"] if ordinal == 1 else ["eng", "deu", "jpn"]
            languages = ["deu" if track.get("Language") == "ger" else track.get("Language") for track in audio]
            if len(japanese) != 1 or languages != expected or not audio[0].get("IsDefault"):
                raise RuntimeError("Stock must expose a default English tone and the reindexed exact Japanese tone.")
            fixture[key].update(audioIndex=japanese[0]["Index"], audioName=japanese[0]["DisplayTitle"])
        if player_primary or phone_embedded:
            native = [track for track in tracks if track.get("IsExternal") is False and track.get("Language") in ("fra", "fre", "fr")]
            if len(native) != 1:
                raise RuntimeError("Stock must expose one French embedded subtitle on both episodes.")
            fixture[key]["nativeName"] = native[0]["DisplayTitle"]
            fixture[key]["nativeIndex"] = native[0]["Index"]
            if phone_embedded:
                forced_french = [track for track in tracks if track.get("IsForced") is True
                                 and track.get("Language") in ("fra", "fre", "fr")]
                if len(forced_french) != 1:
                    raise RuntimeError("Stock must expose one same-language forced French decoy.")
                fixture[key]["nativeForcedName"] = forced_french[0]["DisplayTitle"]
    if phone_embedded and fixture["first"]["nativeIndex"] == fixture["second"]["nativeIndex"]:
        raise RuntimeError("The selected embedded French subtitle must move to another provider stream index.")
    if fixture["first"]["fullIndex"] == fixture["second"]["fullIndex"]:
        raise RuntimeError("The fresh episode must move the matching caption to a different ordinal.")
    if series_audio and fixture["first"]["audioIndex"] == fixture["second"]["audioIndex"]:
        raise RuntimeError("The fresh episode must reindex Japanese audio after inserting the German tone.")
    return fixture


def exact_file_audio(file, language=None, expected_frequency=880):
    # Jellyfin's reported stream positions include its external sidecars. Verify the
    # actual source stream selected by FFmpeg using the original MP4 namespace.
    metadata = json.loads(RUN("ffprobe", "-v", "error", "-select_streams", "a",
                              "-show_entries", "stream=index:stream_tags=language", "-of", "json", str(file), capture=True))
    audio = (metadata["streams"][-1] if language is None else
             next(track for track in metadata["streams"] if track["tags"].get("language") == language))
    samples = array("h", subprocess.check_output([
        "ffmpeg", "-nostdin", "-v", "error", "-i", str(file), "-map", f"0:{audio['index']}",
        "-t", "2", "-ac", "1", "-ar", "8000", "-c:a", "pcm_s16le", "-f", "s16le", "pipe:1",
    ]))
    if sys.byteorder != "little":
        samples.byteswap()
    crossings = sum(left <= 0 < right for left, right in zip(samples, samples[1:]))
    frequency = round(crossings * 8000 / len(samples))
    if abs(frequency - expected_frequency) > 1:
        raise RuntimeError(f"The fixture audio decoded to {frequency} Hz instead of {expected_frequency} Hz.")
    return audio["index"], frequency


def set_permission(administrator, viewer_id, allowed):
    policy = administrator.request(f"/Users/{viewer_id}")["Policy"]
    policy.update(IsAdministrator=False, EnableSubtitleManagement=allowed)
    administrator.request(f"/Users/{viewer_id}/Policy", "POST", policy)


def exact_media(administrator, viewer_id, item_id):
    return administrator.request(f"/Users/{viewer_id}/Items/{item_id}?Fields=MediaSources,MediaStreams")


def subtitle_paths(media_source):
    return {stream["Path"] for stream in media_source.get("MediaStreams", [])
            if stream["Type"] == "Subtitle" and stream.get("Path")}


class FixtureControl(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path == "/fixture/phone-series-state":
            if self.authorized(self.path) and hasattr(self.server, "phone_series_configurations"):
                self.phone_series_state()
            return
        if not self.authorized("/fixture/state"):
            return
        server = self.server
        media = exact_media(server.administrator, server.viewer_id, server.item)
        tracks = {source["Id"]: subtitle_paths(source) for source in media["MediaSources"]}
        changes = {source: sorted(Path(path).name for path in paths - server.initial_tracks[source])
                   for source, paths in tracks.items()}
        edition = next(source for source in media["MediaSources"] if source["Id"] == server.edition)
        audio_tracks = [track for track in edition["MediaStreams"] if track["Type"] == "Audio"]
        audio = next((track for track in audio_tracks if track.get("Language") == "jpn"), None)
        if server.without_alternate_language_metadata and audio_tracks:
            audio = audio_tracks[-1]
        sessions = server.administrator.request("/Sessions?" + urlencode({"DeviceId": DEVICE}))
        current = next((entry for entry in sessions if entry.get("NowPlayingItem")), None)
        play_state = current.get("PlayState", {}) if current else {}
        user = server.administrator.request(f"/Users/{server.viewer_id}")
        selected_item = exact_media(server.administrator, server.viewer_id, server.edition)
        delivered_audio_index = None
        if play_state.get("MediaSourceId") == server.edition:
            for log in sorted(server.transcode_logs.glob("FFmpeg.*.log"), reverse=True):
                for line in log.read_text(errors="replace").splitlines():
                    if " -i " in line and " - Z Extended.mp4" in line and re.search(r" -(?:codec|c):a(?:[:0-9]*) ", line):
                        maps = re.findall(r" -map 0:(\d+)(?=\s|$)", line)
                        if len(maps) >= 2:
                            delivered_audio_index = int(maps[1])
                            break
                if delivered_audio_index is not None:
                    break
        self.respond({
            "changedFiles": changes, "activeItem": current["NowPlayingItem"]["Id"] if current else None,
            "activeSource": play_state.get("MediaSourceId"), "positionTicks": play_state.get("PositionTicks"),
            "paused": play_state.get("IsPaused"),
            "playMethod": play_state.get("PlayMethod"),
            "preferencesUnchanged": user["Configuration"] == server.initial_preferences,
            "itemPositionTicks": selected_item.get("UserData", {}).get("PlaybackPositionTicks", 0),
            "originalAudioIndex": server.audio_index, "editionAudioIndex": audio["Index"] if audio else None,
            "configuredSubtitleLanguage": user["Configuration"].get("SubtitleLanguagePreference"),
            "deliveredAudioIndex": delivered_audio_index,
            "japaneseFileAudioIndex": server.japanese_file_audio_index,
            "deliveredJapaneseFrequency": server.japanese_file_audio_frequency
                if delivered_audio_index == server.japanese_file_audio_index else None,
        })

    def phone_series_state(self):
        server = self.server
        sessions = server.administrator.request("/Sessions?" + urlencode({"DeviceId": DEVICE}))
        current = next((entry for entry in sessions if entry.get("NowPlayingItem")), None)
        play_state = current.get("PlayState", {}) if current else {}
        preferences_unchanged = all(
            server.administrator.request(f"/Users/{viewer}")["Configuration"] == start
            for viewer, start in server.phone_series_configurations.items()
        )
        self.respond({
            "activeItem": current["NowPlayingItem"]["Id"] if current else None,
            "activeSource": play_state.get("MediaSourceId"),
            "positionTicks": play_state.get("PositionTicks"),
            "playMethod": play_state.get("PlayMethod"),
            "preferencesUnchanged": preferences_unchanged,
        })

    def do_POST(self):
        preferences = {"/fixture/prefer-german": " DeU ", "/fixture/prefer-french": "fr-CA",
                       "/fixture/prefer-auto": " AuTo ", "/fixture/prefer-none": " NoNe ",
                       "/fixture/prefer-invalid": "invalid-language", "/fixture/prefer-english": "eng"}
        if self.path in preferences:
            if not self.authorized(self.path):
                return
            server = self.server
            viewer = server.viewer
            config = viewer.request("/Users/Me")["Configuration"]
            config["SubtitleLanguagePreference"] = preferences[self.path]
            viewer.request("/Users/Configuration", "POST", config)
            server.initial_preferences = viewer.request("/Users/Me")["Configuration"]
            self.respond({"configuredSubtitleLanguage": server.initial_preferences.get("SubtitleLanguagePreference")})
            return
        allowed = {"/fixture/allow": True, "/fixture/revoke": False}.get(self.path)
        if allowed is None or not self.authorized(self.path):
            if allowed is None:
                self.send_error(404)
            return
        set_permission(self.server.administrator, self.server.viewer_id, allowed)
        self.respond({"allowed": allowed})

    def authorized(self, path):
        if self.path != path or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
            self.send_error(404)
            return False
        return True

    def respond(self, value):
        data = json.dumps(value).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def serve(root, environment_path, plugin_source, french_default, without_alternate_subtitles,
          without_alternate_language_metadata, series_primary, player_primary, phone_primary, series_audio,
          phone_embedded, phone_audio):
    phone_primary = phone_primary or phone_embedded or phone_audio
    series_audio = series_audio or phone_audio
    series_primary = series_primary or player_primary or phone_primary or series_audio
    config, cache, media = (root / name for name in ("config", "cache", "media"))
    edl, subtitles = config / "plugins/Edl", config / "plugins/SubtitleFixture"
    for directory in (cache, edl, subtitles):
        directory.mkdir(parents=True)
    without_alternate_subtitles = without_alternate_subtitles or without_alternate_language_metadata
    folder, selected_file = prepare_media(media, french_default, without_alternate_subtitles,
                                          without_alternate_language_metadata, series_primary)
    if series_primary:
        prepare_primary_series(media, player_primary)
    if series_audio:
        prepare_series_audio(media)
    if phone_primary:
        extend_phone_series_playback(media)
        if phone_embedded:
            prepare_phone_embedded_captions(media)
        prepare_phone_series_decoy(media, phone_audio)
    build_plugin(plugin_source, edl, "mkdir /build && cp -R /source/src /build/ && "
                 "dotnet publish /build/src/Jellyfin.Plugin.Edl/Jellyfin.Plugin.Edl.csproj -c Release -o /out")
    build_plugin(NATIVE / "Integration/RemoteSubtitleProvider", subtitles,
                 "cp -R /source /build && dotnet publish /build/TestSubtitles.csproj -c Release -o /out")
    container = RUN("docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
                    "--mount", f"type=bind,source={config},target=/config",
                    "--mount", f"type=bind,source={cache},target=/cache",
                    "--mount", f"type=bind,source={media},target=/media",
                    "ghcr.io/jellyfin/jellyfin:12.4", capture=True).strip()
    print(f"Disposable Jellyfin container {container}", flush=True)
    try:
        address = "http://" + RUN("docker", "port", container, "8096/tcp", capture=True).strip()
        administrator = JELLYFIN(address)
        administrator.setup(series_primary, False)
        if phone_audio:
            administrator.add_library(PHONE_OTHER_LIBRARY, "tvshows", "/media/other-television")
            administrator.request("/Library/Refresh", "POST")
        password = secrets.token_urlsafe(18)
        user = administrator.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
        set_permission(administrator, user["Id"], True)
        viewer = JELLYFIN(address)
        authenticated = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
        viewer.authorization += ', Token="' + authenticated["AccessToken"] + '"'
        viewer_id = authenticated["User"]["Id"]
        items = viewer.request(f"/Users/{viewer_id}/Items?" + urlencode(
            dict(Recursive="true", IncludeItemTypes="Movie", Fields="MediaSources", SearchTerm=TITLE)))["Items"]
        title = next(item for item in items if item["Name"] == TITLE)
        selected = next(source for source in title["MediaSources"] if source["Name"] == "Z Extended")
        target = exact_media(viewer, viewer_id, selected["Id"])
        if target["Id"] == title["Id"] or target["Id"] != target["MediaSources"][0]["Id"]:
            raise RuntimeError("Stock Jellyfin did not authorize the alternate edition as its own Video item.")
        matches = viewer.request(f"/Items/{selected['Id']}/RemoteSearch/Subtitles/eng")
        if len(matches) != 1 or matches[0]["ProviderName"] != "Moonfin Subtitle Fixture":
            raise RuntimeError("Stock Jellyfin did not expose the deterministic result for the alternate edition.")
        french = viewer.request(f"/Items/{selected['Id']}/RemoteSearch/Subtitles/fre")
        primary_french = viewer.request(f"/Items/{title['Id']}/RemoteSearch/Subtitles/fre")
        if [match["Name"] for match in french] != ["Moonfin integration French subtitle"] or primary_french:
            raise RuntimeError("The French subtitle must be offered only for the alternate edition.")
        german = viewer.request(f"/Items/{selected['Id']}/RemoteSearch/Subtitles/ger")
        if [match["Name"] for match in german] != ["Moonfin integration German subtitle"]:
            raise RuntimeError("The alternate edition must expose the deterministic German preference result.")
        if without_alternate_subtitles and any(track["Type"] == "Subtitle" for track in selected["MediaStreams"]):
            raise RuntimeError("The signed empty-subtitle case requires no existing subtitle on the alternate edition.")
        if french_default:
            primary = title["MediaSources"][0]
            first_subtitles = tuple(next(track["Language"] for track in source["MediaStreams"] if track["Type"] == "Subtitle")
                                    for source in (primary, selected))
            if first_subtitles != ("eng", "fra"):
                raise RuntimeError("The stock primary and alternate editions must start with different subtitle languages.")
        (folder / "edl" / f"{selected_file.name}.edl").write_text("0 7 0\n")
        item_id, source_id = title["Id"], selected["Id"]
        exported = viewer.request(f"/Plugins/Edl/ByItem/{item_id}?mediaSourceId={source_id}")
        if exported.decode().strip() != "0 7 0":
            raise RuntimeError("Stock Jellyfin did not expose the distinct alternate edition EDL.")
        audio_tracks = [track for track in selected["MediaStreams"] if track["Type"] == "Audio"]
        if without_alternate_language_metadata:
            if any(track.get("Language") not in (None, "", "und") for track in audio_tracks):
                raise RuntimeError("The English fallback case requires no alternate audio language metadata.")
            audio = audio_tracks[-1]
        else:
            audio = next(track for track in audio_tracks if track.get("Language") == "jpn")
        with ThreadingHTTPServer(("127.0.0.1", 0), FixtureControl) as control:
            control.administrator, control.viewer, control.item, control.viewer_id = administrator, viewer, item_id, viewer_id
            control.edition, control.audio_index = source_id, audio["Index"]
            control.transcode_logs = config / "log"
            control.japanese_file_audio_index, control.japanese_file_audio_frequency = exact_file_audio(
                Path(str(selected_file) + ".mp4"))
            control.without_alternate_language_metadata = without_alternate_language_metadata
            control.fixture_key = secrets.token_urlsafe(18)
            control.initial_tracks = {source["Id"]: subtitle_paths(source) for source in title["MediaSources"]}
            control.initial_preferences = administrator.request(f"/Users/{viewer_id}")["Configuration"]
            environment = dict(url=address, user=VIEWER, password=password, userID=viewer_id, item=item_id,
                               source=source_id, name=selected["Name"], audio=audio["DisplayTitle"],
                               control=f"http://127.0.0.1:{control.server_port}", key=control.fixture_key)
            if series_primary:
                environment["primarySeries"] = primary_series_details(viewer, viewer_id, player_primary, series_audio, phone_embedded)
            if phone_primary:
                phones = phone_series_identity(administrator, address, viewer_id, environment["primarySeries"], phone_audio)
                environment["primarySeries"].update(phones)
                control.phone_series_configurations = {
                    identity: administrator.request(f"/Users/{identity}")["Configuration"]
                    for identity in [viewer_id, phones["guest"]["id"]]
                }
            descriptor = os.open(environment_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(descriptor, "w") as output:
                json.dump(environment, output)
            print("Stock Jellyfin exact alternate edition and viewer are ready.", flush=True)
            control.serve_forever()
    finally:
        RUN("docker", "stop", container, capture=True)
        print(f"Retired disposable Jellyfin container {container}", flush=True)


def main():
    arguments = argparse.ArgumentParser(description=__doc__)
    arguments.add_argument("--environment-file", required=True, type=Path)
    arguments.add_argument("--plugin-source", type=Path, default=NATIVE.parents[1] / "jellyfin-edl")
    subtitles = arguments.add_mutually_exclusive_group()
    subtitles.add_argument("--french-default", action="store_true", help="Give the exact alternate edition French-first subtitle metadata.")
    subtitles.add_argument("--without-alternate-subtitles", action="store_true", help="Start the exact alternate edition without subtitle tracks.")
    subtitles.add_argument("--without-alternate-language-metadata", action="store_true",
                           help="Start the exact alternate with no subtitle or recognized audio language metadata.")
    subtitles.add_argument("--series-primary-subtitles", action="store_true",
                           help="Add two real episodes with distinct source EDLs and moved primary subtitle ordinals.")
    subtitles.add_argument("--series-player-primary-subtitles", action="store_true",
                           help="Add two episodes with real external and AVKit-selectable primary subtitles.")
    subtitles.add_argument("--iphone-series-primary-subtitles", action="store_true",
                           help="Add two exact phone episode choices, a different series and a different ordinary viewer.")
    subtitles.add_argument("--tvos-series-audio", action="store_true",
                           help="Add two episodes with EDL and independently decoded alternate audio tones.")
    subtitles.add_argument("--iphone-series-embedded-primary", action="store_true",
                           help="Add two real iPhone episodes with renumbered MOV_TEXT French and a forced French decoy.")
    subtitles.add_argument("--iphone-series-audio", action="store_true",
                           help="Add reindexed native audio and separate ordinary iPhone viewer and series identities.")
    options = arguments.parse_args()
    def finish(_signal, _frame):
        raise SystemExit(0)
    signal.signal(signal.SIGTERM, finish)
    with tempfile.TemporaryDirectory(prefix="moonfin-live-tvos-preplay-subtitles-") as temporary:
        serve(Path(temporary), options.environment_file, options.plugin_source, options.french_default,
              options.without_alternate_subtitles, options.without_alternate_language_metadata,
              options.series_primary_subtitles, options.series_player_primary_subtitles,
              options.iphone_series_primary_subtitles, options.tvos_series_audio,
              options.iphone_series_embedded_primary, options.iphone_series_audio)


if __name__ == "__main__":
    main()
