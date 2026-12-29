#!/usr/bin/env python3
"""Verify exact alternate Movie AAC Direct Play against disposable stock Jellyfin."""

import argparse
from pathlib import Path
import hashlib
import json
import os
import re
import runpy
import secrets
import shutil
import subprocess
import tempfile
import time
from http.server import ThreadingHTTPServer
from threading import Event, Lock, Thread
from urllib.parse import parse_qs, urlencode, urljoin, urlsplit
from urllib.request import Request, urlopen

NATIVE = Path(__file__).resolve().parents[1]
FIXTURE = runpy.run_path(str(NATIVE / "Integration/run-download-edition-fixture.py"))
Jellyfin = FIXTURE["Jellyfin"]
MOVIE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-movie-subtitles-off.py"))
TESTS = (
    "MoonfinNativeTests/PlaybackInformationTests/testStockJellyfinAlternateMovieAACUsesExactOriginalEdition",
    "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinAlternateMovieAACDirectPlaysAndResetsForPrimary",
    "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinAlternateMovieAACRetiresIncompatibleProbe",
)
TV_TESTS = (
    "MoonfinNativeTVTests/LiveTVChannelPickerTests/testSeedAppleTVJellyfinLibraryCardPlaybackViewer",
    "MoonfinNativeTVTests/PlaybackInformationTests/testStockJellyfinAppleTVAlternateMovieAACUsesExactOriginalEdition",
    "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinAppleTVAlternateMovieAACDirectPlaysAndResetsForPrimary",
    "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinAppleTVAlternateMovieAACRetiresIncompatibleProbe",
)
CAPTION_TESTS = (
    "MoonfinNativeTests/PlaybackInformationTests/testStockJellyfinIPhoneAlternateAACPreservesExactCaptionChoices",
    "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneAlternateAACWithOffDirectPlays",
    "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneAlternateAACWithEmbeddedDirectPlays",
    "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneAlternateAACWithSubRipDirectPlays",
    "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneAlternateAACWithOffUsesExactFallback",
)
TV_CAPTION_TESTS = (
    TV_TESTS[0],
    "MoonfinNativeTVTests/PlaybackInformationTests/testStockJellyfinAppleTVAlternateAACPreservesExactCaptionChoices",
    "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinAppleTVAlternateAACWithOffDirectPlays",
    "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinAppleTVAlternateAACWithEmbeddedDirectPlays",
    "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinAppleTVAlternateAACWithSubRipDirectPlays",
    "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinAppleTVAlternateAACWithSubRipUsesExactFallback",
)
AUTOMATIC_AUDIO_CAPTION_TESTS = (
    "MoonfinNativeTests/PlaybackInformationTests/testStockJellyfinIPhoneAlternateAutomaticAudioPreservesExactCaptionChoices",
    "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneAlternateAutomaticAudioWithOffDirectPlays",
    "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneAlternateAutomaticAudioWithEmbeddedDirectPlays",
    "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneAlternateAutomaticAudioWithSubRipDirectPlays",
    "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneAlternateAutomaticAudioWithEmbeddedUsesExactFallback",
)
TV_AUTOMATIC_AUDIO_CAPTION_TESTS = (
    TV_TESTS[0],
    "MoonfinNativeTVTests/PlaybackInformationTests/testStockJellyfinAppleTVAlternateAutomaticAudioPreservesExactCaptionChoices",
    "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinAppleTVAlternateAutomaticAudioWithOffDirectPlays",
    "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinAppleTVAlternateAutomaticAudioWithEmbeddedDirectPlays",
    "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinAppleTVAlternateAutomaticAudioWithSubRipDirectPlays",
    "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinAppleTVAlternateAutomaticAudioWithSubRipUsesExactFallback",
)
CHAPTER_TESTS = (
    "MoonfinNativeTests/TitleChapterTests/testVerifiedJellyfinEditionChaptersKeepTheExactOwnerAndOrdinal",
    "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneNouveauPlaysAnExactAlternateChapter",
)
TV_CHAPTER_TESTS = (
    TV_TESTS[0],
    "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinAppleTVNouveauPlaysAnExactAlternateChapter",
)
TV_ALTERNATE_PREVIEW_TESTS = (
    TV_TESTS[0],
    "MoonfinNativeTVTests/PlaybackInformationTests/testTVAlternateChapterPreviewsRequireExactAuthorizedEdition",
    "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockAppleTVAlternateDirectPlayChapterPreviews",
    "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockAppleTVAlternateHLSChapterPreviews",
)
HLS_CHAPTER_EDITION = "Z Incompatible Alternate"
HLS_EDITION_CHAPTERS = ((0, "Broadcast Opening", "orange"), (18, "Broadcast Turning Point", "blue"),
                        (29, "Broadcast Ending", "yellow"))
EDITION_CHAPTERS = {
    "A Primary": ((0, "Primary Opening", "blue"), (12, "Primary Turning Point", "red"), (27, "Primary Ending", "yellow")),
    "M Compatible Alternate": ((0, "Alternate Opening", "green"), (17, "Alternate Turning Point", "lime"), (29, "Alternate Ending", "cyan")),
}
LIBRARY = "Exact AAC Editions"
TITLE = "Moonfin Alternate AAC Versions"
STEM = f"{TITLE} (2025)"
EDITIONS = (
    ("A Primary", "libx264", "navy", (440, 660), 2),
    ("M Compatible Alternate", "libx264", "green", (440, 880), 7),
    ("Z Incompatible Alternate", "mpeg4", "maroon", (440, 990), 11),
)
PROFILE = {
    "Name": "Moonfin Native",
    "MaxStreamingBitrate": 120_000_000,
    "MaxStaticBitrate": 150_000_000,
    "DirectPlayProfiles": [{"Container": "mp4,m4v,mov", "Type": "Video", "VideoCodec": "h264,hevc",
                            "AudioCodec": "aac,mp3,ac3,eac3,alac"}],
    "TranscodingProfiles": [{"Container": "mp4", "Type": "Video", "Protocol": "hls", "Context": "Streaming",
                             "VideoCodec": "h264,hevc", "AudioCodec": "aac,ac3,eac3", "MaxAudioChannels": "8",
                             "SegmentLength": 3, "MinSegments": 1, "CopyTimestamps": False}],
    "SubtitleProfiles": [{"Format": "mov_text", "Method": "Embed"},
                         {"Format": "srt", "Method": "External"},
                         {"Format": "subrip", "Method": "External"}],
}


def edition_cue(edition, language):
    label = edition.split()[1]
    return f"{label} edition {language} caption"


def edition_chapters(root, path, chapters):
    endings = [start for start, *_ in chapters[1:]] + [35]
    metadata = root / "chapters.ffmetadata"
    metadata.write_text(";FFMETADATA1\n" + "".join(
        f"[CHAPTER]\nTIMEBASE=1/1000\nSTART={start*1000}\nEND={end*1000}\ntitle={name}\n"
        for (start, name, _), end in zip(chapters, endings)
    ))
    remuxed = root / "chapters.mp4"
    subprocess.run([
        "ffmpeg", "-nostdin", "-loglevel", "error", "-i", str(path), "-i", str(metadata),
        "-map", "0", "-map_chapters", "1", "-c", "copy", "-movflags", "+faststart", str(remuxed),
    ], check=True)
    remuxed.replace(path)
    probe = json.loads(subprocess.check_output([
        "ffprobe", "-hide_banner", "-v", "error", "-show_chapters", "-of", "json", str(path),
    ]))["chapters"]
    assert [(float(row["start_time"]), row["tags"]["title"]) for row in probe] == [(start, name) for start, name, _ in chapters]


def media(root, captions=False, chapters=False, alternate_previews=False):
    folder = root / "media/movies" / STEM
    (folder / "edl").mkdir(parents=True)
    (folder / f"{STEM}.nfo").write_text(f"<movie><title>{TITLE}</title><year>2025</year></movie>\n")
    cue = root / "forced.srt"
    cue.write_text("1\n00:00:01,000 --> 00:00:32,000\nAutomatic edition caption\n")
    paths = {}
    for edition, encoder, color, tones, opening in EDITIONS:
        path = folder / f"{STEM} - {edition}.mp4"
        authored = EDITION_CHAPTERS.get(edition) if chapters else None
        if alternate_previews and edition == HLS_CHAPTER_EDITION:
            authored = HLS_EDITION_CHAPTERS
        filters = []
        if authored:
            bands = ",".join(f"drawbox=c={chapter_color}:t=fill:enable='between(t,{start},{start+2})'"
                             for start, _, chapter_color in authored)
            filters = ["-vf", bands]
        subprocess.run([
            "ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi", "-i", f"color={color}:640x360:24:35",
            "-f", "lavfi", "-i", f"sine=frequency={tones[0]}:duration=35",
            "-f", "lavfi", "-i", f"sine=frequency={tones[1]}:duration=35", "-i", str(cue),
            "-map", "0:v", "-map", "1:a", "-map", "2:a", "-map", "3:s", *filters, "-c:v", encoder, "-g", "24",
            "-c:a", "aac", "-c:s", "mov_text", "-movflags", "+faststart", "-pix_fmt", "yuv420p",
            "-metadata:s:a:0", "language=eng", "-metadata:s:a:0", "handler_name=English Dialogue",
            "-metadata:s:a:1", "language=jpn", "-metadata:s:a:1", "handler_name=Japanese Dialogue",
            "-disposition:a:0", "default", "-disposition:a:1", "0", "-metadata:s:s:0", "language=eng",
            "-disposition:s:0", "default+forced", str(path),
        ], check=True)
        if captions:
            french = root / "french.srt"
            french.write_text(f"1\n00:00:01,000 --> 00:00:32,000\n{edition_cue(edition, 'French')}\n")
            remuxed = root / "captions.mp4"
            subprocess.run([
                "ffmpeg", "-nostdin", "-loglevel", "error", "-i", str(path), "-i", str(french),
                "-map", "0", "-map", "1:0", "-c", "copy", "-c:s", "mov_text", "-movflags", "+faststart",
                "-metadata:s:s:1", "language=fra", "-metadata:s:s:1", "handler_name=French selection",
                "-disposition:s:1", "0", str(remuxed),
            ], check=True)
            remuxed.replace(path)
            path.with_suffix(".spa.srt").write_text(
                f"1\n00:00:01,000 --> 00:00:32,000\n{edition_cue(edition, 'Spanish')}\n")
        if authored:
            edition_chapters(root, path, authored)
        edl = f"0 {opening} 0\n"
        if authored and edition == "M Compatible Alternate":
            edl += "17 22 0\n"
        if authored and edition == HLS_CHAPTER_EDITION:
            edl += "18 24 0\n"
        (folder / "edl" / f"{path.stem}.edl").write_text(edl)
        paths[edition] = path
    return paths


def ordinary(address, chapter_artwork=False):
    admin = Jellyfin(address)
    for _ in range(45):
        try:
            admin.request("/health")
            admin.request("/Startup/Configuration")
            break
        except (OSError, RuntimeError):
            time.sleep(1)
    else:
        raise RuntimeError("Disposable Jellyfin did not start")
    password = secrets.token_urlsafe(18)
    admin.request("/Startup/Configuration", "POST", {"UICulture": "en-US", "MetadataCountryCode": "US",
                                                       "PreferredMetadataLanguage": "en"})
    admin.request("/Startup/FirstUser")
    admin.request("/Startup/User", "POST", {"Name": "local-owner", "Password": password})
    admin.request("/Startup/RemoteAccess", "POST", {"EnableRemoteAccess": True, "EnableAutomaticPortMapping": False})
    admin.request("/Startup/Complete", "POST")
    session = admin.request("/Users/AuthenticateByName", "POST", {"Username": "local-owner", "Pw": password})
    admin.authorization += f', Token="{session["AccessToken"]}"'
    if chapter_artwork:
        folder = urlencode({"name": LIBRARY, "collectionType": "movies", "refreshLibrary": "false"})
        admin.request("/Library/VirtualFolders?" + folder, "POST", {
            "LibraryOptions": {"PathInfos": [{"Path": "/media/movies"}], "EnableInternetProviders": False,
                               "EnableRealtimeMonitor": False, "EnableChapterImageExtraction": True,
                               "ExtractChapterImagesDuringLibraryScan": True},
        })
    else:
        admin.add_library(LIBRARY, "movies", "/media/movies")
    viewer, user_id, viewer_password = FIXTURE["ordinary_downloader"](admin, "edition-viewer")
    admin.request("/Library/Refresh", "POST")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "Fields": "MediaSources"})
    for _ in range(45):
        catalog = viewer.request(f"/Users/{user_id}/Items?{query}")["Items"]
        for entry in catalog:
            if TITLE not in entry["Name"]:
                continue
            root = viewer.request(f"/Users/{user_id}/Items/{entry['Id']}?Fields=MediaSources")
            if len(root.get("MediaSources", [])) == len(EDITIONS):
                return viewer, user_id, viewer_password, root
        time.sleep(1)
    raise RuntimeError("Ordinary viewer did not receive the exact grouped editions")


def negotiate(viewer, user, item, source, audio_index=None, subtitle_index=None, *, force_fallback=False):
    allows_direct = audio_index is None and not force_fallback
    payload = {
        "UserId": user, "MediaSourceId": source, "EnableDirectPlay": allows_direct,
        "EnableDirectStream": allows_direct, "EnableTranscoding": True, "AutoOpenLiveStream": False,
        "DeviceProfile": PROFILE,
    }
    if audio_index is not None:
        payload["AudioStreamIndex"] = audio_index
    if subtitle_index is not None:
        payload["SubtitleStreamIndex"] = subtitle_index
        if subtitle_index >= 0:
            payload["AlwaysBurnInSubtitleWhenTranscoding"] = True
    result = viewer.request(f"/Items/{item}/PlaybackInfo?" + urlencode({"userId": user}), "POST", payload)
    matches = [row for row in result.get("MediaSources", []) if row["Id"].casefold() == source.casefold()]
    assert len(matches) == 1 and result.get("PlaySessionId")
    return matches[0], result["PlaySessionId"]


def read_asset(viewer, item, source, session, byte_range=None):
    query = urlencode({"Static": "true", "MediaSourceId": source, "PlaySessionId": session, "DeviceId": "moonfin-fixture"})
    url = f"{viewer.address}/Videos/{item}/stream?{query}"
    headers = {"Authorization": viewer.authorization}
    if byte_range is not None:
        headers["Range"] = byte_range
    with urlopen(Request(url, headers=headers), timeout=15) as response:
        assert response.geturl() == url, "Unexpected redirect"
        return response.status, response.read(), response.headers.get("Content-Range")


class EditionRelay(MOVIE["NativeMovieRelay"]):
    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        if (self.command == "GET" and route.path == f"/Users/{self.server.viewer_id}/Items/{self.server.fixture_item}"
                and parse_qs(route.query).get("Fields") == ["MediaSources"]):
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            sources = [entry["Id"] for entry in json.loads(body).get("MediaSources", [])] if status == 200 else []
            with self.server.lock:
                self.server.receipt["events"].append({
                    "event": "editionApproval", "item": self.server.fixture_item, "source": None, "session": None,
                    "status": status, "authorized": bool(token and token[1] in self.server.tokens),
                    "editionSources": sources,
                })
        if getattr(self.server, "chapter_editions", None) and self.command == "GET":
            fields = route.path.strip("/").split("/")
            query = {key.casefold(): values[0] for key, values in parse_qs(route.query).items()}
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            access = token[1] if token else query.get("apikey")
            authorized = access in self.server.tokens
            record = None
            if len(fields) == 4 and fields[:3] == ["Users", self.server.viewer_id, "Items"] and (
                    fields[3] in self.server.chapter_editions and "Chapters" in query.get("fields", "").split(",")):
                record = {"event": "editionChapters", "item": fields[3], "source": fields[3]}
            if len(fields) == 5 and fields[0] == "Items" and fields[2:4] == ["Images", "Chapter"]:
                record = {"event": "chapterArtwork", "item": fields[1], "source": fields[1],
                          "ordinal": int(fields[4]), "tag": query.get("tag")}
            if record:
                with self.server.lock:
                    self.server.receipt["events"].append({**record, "session": None, "authorized": authorized, "status": status})
        super().reply(status, body, content_type, headers)


def verify_stock_sources(viewer, user, item, paths, captions=False, automatic_audio=False):
    sources = {edition: next(source for source in item["MediaSources"] if edition in source["Path"])
               for edition, *_ in EDITIONS}
    assert sources[EDITIONS[0][0]]["Id"] == item["Id"]
    ids = {edition: source["Id"] for edition, source in sources.items()}
    assert len(set(ids.values())) == 3
    library, = [entry["Id"] for entry in viewer.request(f"/Users/{user}/Views")["Items"]
                if entry["Name"] == LIBRARY]
    data = {"title": item["Name"], "root": item["Id"], "library": library, "editions": []}
    for edition, _, _, tones, opening in EDITIONS:
        source = sources[edition]
        offered, session = negotiate(viewer, user, item["Id"], source["Id"])
        metadata = [track for track in offered["MediaStreams"] if track["Type"] == "Audio"]
        japanese, = [track for track in metadata if track["Language"] in ("ja", "jpn")]
        assert japanese["Codec"] == "aac" and japanese["Profile"] == "LC" and japanese["Channels"] == 1
        edl = viewer.request(f"/Plugins/Edl/ByItem/{item['Id']}?" + urlencode({"mediaSourceId": source["Id"]}))
        assert edl.decode().strip() == f"0 {opening} 0"
        exact = viewer.request(f"/Users/{user}/Items/{source['Id']}?Fields=MediaSources")
        assert exact["Id"] == source["Id"]
        expected = paths[edition].read_bytes()
        details = dict(edition=source["Name"], source=source["Id"], edl=edl.decode().strip(),
                       native=offered["SupportsDirectPlay"], audio=japanese["Index"], tones=tones,
                       audioName=japanese["DisplayTitle"], startTicks=opening * 10_000_000,
                       approvedRootContainsSource=source["Id"] in ids.values(),
                       authorizedSourceItem=exact["Id"] == source["Id"],
                       authoredSHA256=hashlib.sha256(expected).hexdigest())
        if automatic_audio:
            english, = [track for track in metadata if track["Language"] in ("en", "eng")]
            assert offered["DefaultAudioStreamIndex"] == english["Index"]
            details["automaticAudio"] = english["Index"]
        if captions:
            def matching_track(streams, *, language, codecs, external):
                track, = [track for track in streams if track["Type"] == "Subtitle" and track["Language"] == language
                          and track.get("Codec", "").lower() in codecs and track["IsExternal"] is external]
                return track

            source_streams = source["MediaStreams"]
            offered_streams = offered["MediaStreams"]
            embedded = matching_track(source_streams, language="fra", codecs={"mov_text"}, external=False)
            sidecar = matching_track(source_streams, language="spa", codecs={"srt", "subrip"}, external=True)
            embedded_offer = matching_track(offered_streams, language="fra", codecs={"mov_text"}, external=False)
            sidecar_offer = matching_track(offered_streams, language="spa", codecs={"srt", "subrip"}, external=True)
            intrinsic = ("Index", "Codec", "Language", "Title", "DisplayTitle", "Path", "IsExternal", "IsForced", "IsHearingImpaired")
            assert all(embedded.get(key) == embedded_offer.get(key) for key in intrinsic)
            assert all(sidecar.get(key) == sidecar_offer.get(key) for key in intrinsic)
            assert not embedded["IsForced"] and sidecar["Path"].endswith(".spa.srt")
            source_id, index = source["Id"], sidecar["Index"]
            read = f"/Videos/{item['Id']}/{source_id}/Subtitles/{index}/Stream.js"
            source_read = f"/Videos/{source_id}/{source_id}/Subtitles/{index}/Stream.js"
            expected_cue = edition_cue(edition, "Spanish")
            for path in (read, source_read):
                url = viewer.address + path
                with urlopen(Request(url, headers={"Authorization": viewer.authorization}), timeout=15) as response:
                    assert response.status == 200 and response.geturl() == url
                    text = response.read().decode()
                    assert expected_cue in text
                    assert all(edition_cue(other, "Spanish") not in text for other, *_ in EDITIONS if other != edition)
            details.update(embeddedIndex=embedded["Index"], embeddedName=embedded["DisplayTitle"],
                           embeddedCue=edition_cue(edition, "French"),
                           embeddedDelivery=embedded_offer.get("DeliveryMethod"),
                           sidecarIndex=index, sidecarName=sidecar["DisplayTitle"], sidecarCue=expected_cue,
                           sidecarDelivery=sidecar_offer.get("DeliveryMethod"),
                           sidecarOfferPath=urlsplit(sidecar_offer.get("DeliveryUrl") or "").path,
                           exactRootSidecarPath=read, exactSourceSidecarPath=source_read, verifiesNoSiblingCue=True,
                           captionDecoys=[edition_cue(other, language) for other, *_ in EDITIONS if other != edition
                                          for language in ("French", "Spanish")])
        if offered["SupportsDirectPlay"]:
            # A versioned URI must still be exact across both whole-body and AVKit-style byte ranges.
            root_status, root_body, _ = read_asset(viewer, item["Id"], source["Id"], session)
            own_status, own_body, _ = read_asset(viewer, source["Id"], source["Id"], session)
            range_status, tail, content_range = read_asset(viewer, item["Id"], source["Id"], session, "bytes=-2048")
            assert root_status == own_status == 200 and range_status == 206
            assert root_body == expected and own_body == expected and tail == expected[-2048:]
            assert content_range and content_range.endswith("/" + str(len(expected)))
            details.update(rootAssetSHA256=hashlib.sha256(root_body).hexdigest(),
                           alternateItemAssetSHA256=hashlib.sha256(own_body).hexdigest(),
                           partialContentStatus=range_status, originalBytesMatch=True)
        else:
            assert offered.get("TranscodingUrl")
            viewer.request("/Videos/ActiveEncodings?" + urlencode(
                {"deviceId": "moonfin-fixture", "playSessionId": session}), "DELETE")
            fallback, fallback_session = negotiate(viewer, user, item["Id"], source["Id"], japanese["Index"])
            assert fallback.get("TranscodingUrl") and fallback["Id"] == source["Id"]
            viewer.request("/Videos/ActiveEncodings?" + urlencode(
                {"deviceId": "moonfin-fixture", "playSessionId": fallback_session}), "DELETE")
            details.update(fallbackSource=fallback["Id"], initialAndFallbackReleaseAccepted=True)
            if captions:
                checks = {}
                for intent, subtitle in (("off", -1), ("embedded", embedded["Index"]), ("subrip", sidecar["Index"])):
                    requested_audio = None if automatic_audio else japanese["Index"]
                    expected_audio = details["automaticAudio"] if automatic_audio else requested_audio
                    rendition, replacement = negotiate(viewer, user, item["Id"], source["Id"],
                                                       requested_audio, subtitle, force_fallback=True)
                    query = parse_qs(urlsplit(rendition.get("TranscodingUrl") or "").query)
                    normalized = {key.lower(): value for key, value in query.items()}
                    assert rendition["Id"] == source["Id"] and normalized["audiostreamindex"] == [str(expected_audio)]
                    assert normalized.get("subtitlestreamindex", ["-1"]) == [str(subtitle)]
                    viewer.request("/Videos/ActiveEncodings?" + urlencode(
                        {"deviceId": "moonfin-fixture", "playSessionId": replacement}), "DELETE")
                    checks[intent] = {"requestedAudio": requested_audio, "audio": expected_audio,
                                      "subtitle": subtitle, "acceptedRelease": True}
                details["captionFallbacks"] = checks
        data["editions"].append(details)
    assert [e["native"] for e in data["editions"]] == [True, True, False]
    return data



def verify_stock_chapters(viewer, user, root, paths, alternate_previews=False):
    route = f"/Users/{user}/Items"
    fields = "?Fields=MediaSources,Chapters"
    grouped = viewer.request(f"{route}/{root['Id']}{fields}")
    library, = [entry["Id"] for entry in viewer.request(f"/Users/{user}/Views")["Items"] if entry["Name"] == LIBRARY]
    data = {"title": grouped["Name"], "root": grouped["Id"], "library": library, "editions": []}

    def read_chapter_image(item, index, tag):
        query = urlencode({"maxWidth": 440, "tag": tag})
        uri = f"{viewer.address}/Items/{item}/Images/Chapter/{index}?{query}"
        with urlopen(Request(uri, headers={"Authorization": viewer.authorization}), timeout=15) as response:
            assert response.geturl() == uri and response.status == 200
            picture = response.read()
        assert picture.startswith(b"\xff\xd8")
        rgb = subprocess.check_output([
            "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-i", "pipe:", "-vf", "scale=1:1",
            "-frames:v", "1", "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:",
        ], input=picture)
        assert len(rgb) == 3
        return {"rgb": list(rgb), "sha256": hashlib.sha256(picture).hexdigest()}

    authored_chapters = dict(EDITION_CHAPTERS)
    if alternate_previews:
        authored_chapters[HLS_CHAPTER_EDITION] = HLS_EDITION_CHAPTERS
    for edition, authored in authored_chapters.items():
        source, = [entry for entry in grouped["MediaSources"] if edition in entry["Path"]]
        source_id = source["Id"]
        assert (source_id == grouped["Id"]) == (edition == "A Primary")
        for _ in range(75):
            exact = viewer.request(f"{route}/{source_id}{fields}")
            chapters = exact.get("Chapters") or []
            if len(chapters) == len(authored) and all(chapter.get("ImageTag") for chapter in chapters):
                break
            time.sleep(1)
        else:
            raise RuntimeError(f"Missing indexed artwork for exact edition {edition}.")
        assert exact["Id"] == source_id and exact["Type"] == "Movie"
        assert [(chapter["StartPositionTicks"], chapter["Name"]) for chapter in chapters] == [
            (start * 10_000_000, name) for start, name, _ in authored]
        images = []
        for index, chapter in enumerate(chapters):
            images.append(read_chapter_image(source_id, index, chapter["ImageTag"]))
        mid = images[1]["rgb"]
        channel = list(authored_chapters).index(edition)
        assert mid[channel] > 140 and all(mid[channel] > other + 70 for index, other in enumerate(mid) if index != channel)
        edl_query = urlencode({"mediaSourceId": source_id})
        edl = viewer.request(f"/Plugins/Edl/ByItem/{grouped['Id']}?{edl_query}").decode().splitlines()
        expected_edl = {"A Primary": ["0 2 0"], "M Compatible Alternate": ["0 7 0", "17 22 0"],
                        HLS_CHAPTER_EDITION: ["0 11 0", "18 24 0"]}[edition]
        assert edl == expected_edl
        original, session = negotiate(viewer, user, grouped["Id"], source_id)
        assert original["Id"] == source_id
        if edition == HLS_CHAPTER_EDITION:
            assert not original["SupportsDirectPlay"]
            transport = verify_chapter_hls(viewer, original, grouped["Id"], session)
        else:
            assert original["SupportsDirectPlay"]
            status, whole, _ = read_asset(viewer, grouped["Id"], source_id, session)
            assert status == 200 and whole == paths[edition].read_bytes()
            transport = {"method": "DirectPlay", "exactOriginalSHA256": hashlib.sha256(whole).hexdigest()}
        data["editions"].append({"edition": source["Name"], "source": source_id,
                                 "transport": transport,
                                 "groupedSourceExposesChapters": bool(source.get("Chapters")),
                                 "chapters": chapters, "images": images, "edl": edl})
    root_record, *alternates = data["editions"]
    indexed_root = viewer.request(f"{route}/{grouped['Id']}{fields}")
    assert indexed_root["Id"] == grouped["Id"]
    assert [chapter["Name"] for chapter in indexed_root.get("Chapters", [])] == [row["Name"] for row in root_record["chapters"]]
    for alternate in alternates:
        wrong = read_chapter_image(grouped["Id"], 1, alternate["chapters"][1]["ImageTag"])
        assert wrong == root_record["images"][1] and wrong != alternate["images"][1], wrong
    data["rootWithAlternateTagReturnsRootArtwork"] = True
    if alternate_previews:
        data["alternatePreviews"] = True
    return data


def verify_chapter_hls(viewer, offered, root_id, session):
    master = urljoin(viewer.address, offered["TranscodingUrl"])
    route = urlsplit(master)
    host = urlsplit(viewer.address)
    assert (route.scheme, route.netloc) == (host.scheme, host.netloc)
    assert route.path.casefold().replace("-", "") == f"/videos/{root_id}/master.m3u8".casefold().replace("-", ""), route.path
    query = {key.casefold(): values for key, values in parse_qs(route.query).items()}
    assert query["mediasourceid"] == [offered["Id"]] and query["playsessionid"] == [session]

    def read(relative, parent):
        url = urljoin(parent, relative)
        target = urlsplit(url)
        assert (target.scheme, target.netloc) == (host.scheme, host.netloc)
        with urlopen(Request(url, headers={"Authorization": viewer.authorization}), timeout=25) as response:
            assert response.status == 200 and response.geturl() == url
            return url, response.read()

    try:
        _, playlist = read(master, master)
        assert playlist.startswith(b"#EXTM3U")
        rendition = next(line for line in playlist.decode().splitlines() if line and not line.startswith("#"))
        media_url, media = read(rendition, master)
        assert b"#EXTINF:" in media
        segment = next(line for line in media.decode().splitlines() if line and not line.startswith("#"))
        _, picture = read(segment, media_url)
        assert len(picture) > 1024
    finally:
        device_id = re.search(r'\bDeviceId="([^"]+)"', viewer.authorization)[1]
        viewer.request("/Videos/ActiveEncodings?" + urlencode({"deviceId": device_id, "playSessionId": session}), "DELETE")
    return {"method": "HLS", "rootPath": route.path, "source": offered["Id"], "mediaSegmentBytes": len(picture),
            "mediaSegmentSHA256": hashlib.sha256(picture).hexdigest(), "acceptedRelease": True}


def run_tests(address, user_id, password, stock, device, derived_data, results, selected, apple_tv):
    with ThreadingHTTPServer(("127.0.0.1", 0), EditionRelay) as relay:
        relay.upstream = urlsplit(address)
        relay.viewer_id = user_id
        relay.fixture_item = stock["root"]
        relay.chapter_editions = {edition["source"] for edition in stock["editions"]} if "rootWithAlternateTagReturnsRootArtwork" in stock else set()
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.lock, relay.released = Lock(), Event()
        relay.receipt, relay.tokens = {"events": []}, set()
        relay.quality_stop = relay.inline_scrub = relay.inline_capture = None
        relay.recognizes_subtitle_reads = True
        relay.records_subtitle_route = relay.embedded_audio = True
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        platform = "TV" if apple_tv else "IPHONE"
        env = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": f"http://127.0.0.1:{relay.server_port}",
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": "edition-viewer",
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_KEY": relay.fixture_key,
            (f"TEST_RUNNER_MOONFIN_{platform}_ALTERNATE_CHAPTERS" if relay.chapter_editions else
             f"TEST_RUNNER_MOONFIN_{platform}_ALTERNATE_AAC"): json.dumps(stock),
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED": stock["library"],
        })
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV" if apple_tv else "MoonfinNative", "-destination", f"id={device}",
                "-derivedDataPath", str(derived_data), "-resultBundlePath", str(results),
                "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-",
                "COMPILER_INDEX_STORE_ENABLE=NO", *(f"-only-testing:{test}" for test in selected),
            ], check=True, env=env)
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(results),
            ]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(selected), 0, 0)
        finally:
            relay.shutdown()
            thread.join()
            print(json.dumps(relay.receipt, sort_keys=True), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", nargs="?")
    parser.add_argument("--plugin-build", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    parser.add_argument("--apple-tv", action="store_true", help="Use the signed Siri Remote and tvOS selectors.")
    parser.add_argument("--chapters", action="store_true", help="Verify exact grouped-edition chapter lists and tagged artwork.")
    parser.add_argument("--alternate-previews", action="store_true", help="Verify in-player alternate artwork on stock Apple TV Direct Play and HLS.")
    parser.add_argument("--captions", action="store_true", help="Include version-specific authored embedded and external captions.")
    parser.add_argument("--automatic-audio", action="store_true", help="Leave audio Automatic for the exact caption choices.")
    parser.add_argument("--only-testing", choices=(*TESTS, *TV_TESTS, *CAPTION_TESTS, *TV_CAPTION_TESTS,
                                                   *AUTOMATIC_AUDIO_CAPTION_TESTS, *TV_AUTOMATIC_AUDIO_CAPTION_TESTS,
                                                   *CHAPTER_TESTS, *TV_CHAPTER_TESTS, *TV_ALTERNATE_PREVIEW_TESTS),
                        action="append")
    args = parser.parse_args()
    if args.alternate_previews and not (args.apple_tv and args.chapters):
        parser.error("--alternate-previews requires --apple-tv --chapters")
    if args.chapters:
        if args.captions or args.automatic_audio:
            parser.error("--chapters has its own chapter fixture.")
        expected = TV_ALTERNATE_PREVIEW_TESTS if args.alternate_previews else (
            TV_CHAPTER_TESTS if args.apple_tv else CHAPTER_TESTS)
    elif args.automatic_audio:
        args.captions = True
        expected = TV_AUTOMATIC_AUDIO_CAPTION_TESTS if args.apple_tv else AUTOMATIC_AUDIO_CAPTION_TESTS
    elif args.captions:
        expected = TV_CAPTION_TESTS if args.apple_tv else CAPTION_TESTS
    else:
        expected = TV_TESTS if args.apple_tv else TESTS
    if args.only_testing and not all(test in expected for test in args.only_testing):
        parser.error("--only-testing must name a selector in the selected platform batch")
    if args.device and (args.derived_data is None or args.result_bundle is None or args.result_bundle.exists()):
        parser.error("The simulator run requires a derived-data path and fresh result bundle")
    with tempfile.TemporaryDirectory(prefix="moonfin-stock-alternate-aac-") as path:
        root = Path(path)
        paths = media(root, captions=args.captions, chapters=args.chapters, alternate_previews=args.alternate_previews)
        (root / "cache").mkdir()
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        output = subprocess.check_output(
            ["docker", "run", "--detach", "--rm", "--pull=never", "--publish", "127.0.0.1::8096",
             *(arg for directory in ("config", "cache", "media") for arg in
               ("--mount", f"type=bind,source={root / directory},target=/{directory}")),
             "ghcr.io/jellyfin/jellyfin:12.4"], text=True,
        )
        container = output.strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            viewer, user, password, item = ordinary(address, chapter_artwork=args.chapters)
            stock = (verify_stock_chapters(viewer, user, item, paths, args.alternate_previews) if args.chapters else
                     verify_stock_sources(viewer, user, item, paths, captions=args.captions, automatic_audio=args.automatic_audio))
            print(json.dumps({"stockEditionProof": stock}, sort_keys=True), flush=True)
            if args.device:
                run_tests(address, user, password, stock, args.device, args.derived_data, args.result_bundle,
                          args.only_testing or expected, args.apple_tv)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
