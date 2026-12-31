#!/usr/bin/env python3
"""Exercise signed Apple TV and iPhone playback on stock Jellyfin with real EDL."""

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
from time import monotonic, sleep
from urllib.parse import urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
LIBRARY = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
DVR = LIBRARY["DVR"]
TITLE = "Playback Diagnostics Fixture"
CAST = (("Cast Finch One", "Cartographer"), ("Cast Finch Two", "Lighthouse Keeper"))
CAST_DISPLAY_NAME = "Shared Cast Finch"
DECOY = "Unplayed Diagnostics Fixture"
VIEWER = "Playback Diagnostics Viewer"
SECOND_VIEWER = "Playback Diagnostics Second Viewer"
SELECTED_CUT = "Verified Cut"
OTHER_CUT = "Unplayed Cut"
EDL = "0 4 0\n"
STANDALONE_EDL = EDL + "34 38 0\n"
STANDALONE_CHAPTERS = (0, 24, 58)
PLAYER_INFO_BUTTON_TEST = ("MoonfinNativeTVUITests/PlaybackInformationUITests/"
                           "testStockJellyfinPlayerButtonsControlOnlyNativeInformation")
PLAYER_ZOOM_BUTTON_TEST = ("MoonfinNativeTVUITests/PlaybackInformationUITests/"
                           "testStockJellyfinPlayerButtonsKeepsNativeVideoFraming")
STANDALONE_STEPS_TEST = ("MoonfinNativeTVUITests/PlaybackInformationUITests/"
                         "testStockJellyfinStandaloneMovieChapterControlsPreserveTheSelectedEDLSource")
PLAYER_BUTTONS_TEST = ("MoonfinNativeTVUITests/PlaybackInformationUITests/"
                       "testStockJellyfinPlayerButtonsControlOnlyNativeSpeed")
CLICKPAD_TEST = ("MoonfinNativeTVUITests/PlaybackInformationUITests/"
                "testStockJellyfinClickpadPolicyPreservesTheSelectedEDLSource")
PRIMARY_DELAY_EDL = "0 8 0\n"
IPHONE_PGS_EDL = "0 16 0\n27 37 0\n"
TEST = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinPlaybackInformationKeepsThePausedSource"
PLAYER_SHEET_TEST = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinRemotePlayPauseReturnsFromPlayerSheet"
PREPLAY_PGS_TEST = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockJellyfinDetailsStartsExactExternalPGSWithNativeAudioAndOff"
IPHONE_PREPLAY_PGS_TEST = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneDetailsStartsExactExternalPGSWithNativeAudioAndOff"
IPHONE_PGS_TEST = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneSelectsExternalPGSOnTheDirectPlaySource"
IPHONE_PGS_DELAY_TEST = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneAdjustsPrimaryExternalPGSDelayOnTheActiveSource"
IPHONE_FAVORITE_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                       "testStockJellyfinIPhoneFavoritesOnlyTheActiveMovie")
IPHONE_MOVIE_CAST_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                         "testStockJellyfinIPhoneCastPausesOnlyForTheExactPerson")
IPHONE_LANDSCAPE_LOCK_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                              "testStockJellyfinIPhoneLocksAndUnlocksLandscapeOnTheSamePlayback")
IPHONE_PLAYER_QUALITY_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                             "testStockJellyfinIPhonePlayerButtonsControlOnlyOptionalQuality")
IPHONE_PLAYER_INFO_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                          "testStockJellyfinIPhonePlayerButtonsControlOnlyOptionalInformation")
IPHONE_PLAYER_SPEED_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                           "testStockJellyfinIPhonePlayerButtonsControlOnlyOptionalSpeed")
IPHONE_SECONDARY_TIMING_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                                "testStockJellyfinIPhoneSecondaryDelayUsesThePausedCueRuler")
IPHONE_SECONDARY_FILL_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                              "testStockJellyfinIPhoneSecondaryFillFollowsTheAuthorizedViewer")
IPHONE_SECONDARY_SPACING_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                                 "testStockJellyfinIPhoneSecondarySpacingMovesOnlyTheAuthorizedFrenchCue")
IPHONE_SECONDARY_SIZE_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                              "testStockJellyfinIPhoneSecondarySizeScalesOnlyTheAuthorizedFrenchCue")
IPHONE_LIVE_PRIMARY_CAPTION_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                                    "testStockJellyfinIPhoneLivePrimaryAppearanceUsesThePausedOriginal")
IPHONE_LIVE_PRIMARY_CAPTION_PROFILE_TEST = ("MoonfinNativeTests/CaptionAppearanceTests/"
                                            "testIPhoneLivePrimaryAppearanceEditsOnlyTheResolvedViewerProfile")
IPHONE_CAPTION_EDGES_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                             "testStockJellyfinIPhoneCaptionOutlineAndShadowRenderTheSameAuthorizedOriginal")
IPHONE_CAPTION_EDGES_PROFILE_TEST = ("MoonfinNativeTests/CaptionAppearanceTests/"
                                     "testIPhoneTextEffectsKeepOutlineByOutputAndShadowByViewer")
IPHONE_CAPTION_SIZE_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                            "testStockJellyfinIPhonePrimarySubtitleSizeScalesTheOriginalCue")
IPHONE_CAPTION_POSITION_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                                "testStockJellyfinIPhonePrimarySubtitlePositionUsesPictureHeight")
IPHONE_CAPTION_BACKGROUND_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                                  "testStockJellyfinIPhoneCaptionBackgroundFollowsTheViewerAndOutput")
IPHONE_CAPTION_FILL_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                            "testStockJellyfinIPhoneCaptionFillFollowsTheViewerAndOutput")
IPHONE_PIP_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                   "testStockJellyfinIPhonePictureInPictureKeepsTheOriginalEDLSession")
IPHONE_CONTROLS_LOCK_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                             "testStockJellyfinIPhoneControlsLockExposesTheAccessibleUnlockTarget")
QUALITY_TEST = "MoonfinNativeTVUITests/StreamingQualityUITests/testStockJellyfinQualityResolvesOnlyThePlayingEdition"
CAST_TEST = ("MoonfinNativeTVUITests/PlaybackInformationUITests/"
             "testStockJellyfinAppleTVCastOpensOnlyTheSelectedPersonAfterTheOriginalStop")
PLAYER_FAVORITE_TEST = ("MoonfinNativeTVUITests/PlaybackInformationUITests/"
                        "testStockJellyfinAppleTVFavoriteChangesOnlyThePlayingTitle")
PREVIEW_TEST = "MoonfinNativeTVUITests/MoonfinUITests/testAppleTVStockJellyfinTimelinePreviewsEarlierWithoutSeeking"
IPHONE_PREVIEW_TEST = ("MoonfinNativeUITests/NativeMediaTrackUITests/"
                       "testStockJellyfinIPhoneTimelinePreviewsTheSelectedEditionBeforeSeeking")
IPHONE_SIZE_TEST = ("MoonfinNativeUITests/NativeMediaTrackUITests/"
                    "testStockJellyfinIPhoneCompactPreviewSizePersistsForItsViewer")
IPHONE_PLACEMENT_TEST = ("MoonfinNativeUITests/NativeMediaTrackUITests/"
                         "testStockJellyfinIPhoneCompactPreviewPlacementPersistsForItsViewer")
PREVIEW_EDL = "0 12 0\n"
IPHONE_PREVIEW_EDL = PREVIEW_EDL + "24 31 0\n"
IPHONE_SCRUB_EDL = PREVIEW_EDL + "19 31 0\n"


IPHONE_SCRUB_LIFECYCLE_TEST = ("MoonfinNativeTests/LiveJellyfinPlaybackTests/"
                              "testIPhoneJellyfinScrubHoldRejectsStaleProfileAndEndsWithPlayback")


class DiagnosticRelay(LIBRARY["LibraryRelay"]):
    do_DELETE = LIBRARY["LibraryRelay"].exchange

    def exchange(self):
        route = urlsplit(self.path).path
        if getattr(self.server, "player_favorite", None) and route.startswith("/fixture/favorite/"):
            if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            action = route.rsplit("/", 1)[-1]
            if action == "arm" and self.command == "POST":
                self.server.favorite_armed = True
                return self.reply(200, b"{}")
            if (action == "hold" and self.command == "POST" and self.server.iphone_player_favorite == "stale"
                    and self.server.favorite_armed):
                self.server.favorite_hold_enabled = True
                return self.reply(200, b"{}")
            if action == "stock" and self.command == "GET":
                endpoint = f"/UserItems/{self.server.fixture_item}/UserData"
                viewer, peer = self.server.favorite_clients
                state = {"viewer": viewer.request(endpoint)["IsFavorite"],
                         "peer": peer.request(endpoint)["IsFavorite"]}
                if duplicate := getattr(self.server, "favorite_duplicate", None):
                    duplicate_endpoint = f"/UserItems/{duplicate}/UserData"
                    state.update(duplicateViewer=viewer.request(duplicate_endpoint)["IsFavorite"],
                                 duplicatePeer=peer.request(duplicate_endpoint)["IsFavorite"])
                return self.reply(200, json.dumps(state).encode())
            return self.reply(404)
        if getattr(self.server, "iphone_controls_lock", False) and route.startswith("/fixture/controls-lock-text/"):
            sizes = {"standard": "large", "larger": "accessibility-extra-extra-extra-large"}
            size = sizes.get(route.rsplit("/", 1)[-1])
            if (self.command != "POST" or size is None
                    or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key):
                return self.reply(404)
            settings = ["xcrun", "simctl", "ui", self.server.inline_device, "content_size"]
            subprocess.run([*settings, size], check=True, stdout=subprocess.DEVNULL)
            applied = subprocess.check_output(settings, text=True).strip()
            with self.server.lock:
                self.server.receipt["contentSizes"].append(applied)
            return self.reply(200, json.dumps({"size": applied}).encode())
        if self.server.inline_scrub and route.startswith("/fixture/inline-scrub/"):
            if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            action = route.rsplit("/", 1)[-1]
            if self.command == "POST" and action == "arm":
                previous = self.server.capture_thread
                if previous is not None:
                    if not self.server.inline_size or previous.is_alive():
                        return self.reply(409)
                    for index in range(4):
                        (self.server.inline_scrub_capture / f"held-{index}.png").unlink(missing_ok=True)
                def capture_held_source():
                    sleep(1.65)
                    for index in range(4):
                        image = self.server.inline_scrub_capture / f"held-{index}.png"
                        subprocess.run(["xcrun", "simctl", "io", self.server.inline_device, "screenshot",
                                        str(image)], stdout=subprocess.DEVNULL, check=True)
                        sleep(0.72)
                self.server.capture_thread = Thread(target=capture_held_source)
                self.server.capture_thread.start()
                return self.reply(202)
            if self.command == "GET" and action in {"0", "1", "2", "3"}:
                image = self.server.inline_scrub_capture / f"held-{action}.png"
                if image.is_file():
                    return self.reply(200, image.read_bytes(), "image/png")
            return self.reply(404)
        if route == "/fixture/inline-preview-capture":
            if (not self.server.inline_capture or self.command != "GET"
                    or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key
                    or not self.server.inline_capture.is_file()):
                return self.reply(404)
            return self.reply(200, self.server.inline_capture.read_bytes(), "image/png")
        return super().exchange()

    do_GET = exchange
    do_POST = exchange

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        fields = urlsplit(self.path).path.strip("/").split("/")
        if (status == 200 and self.command == "GET" and getattr(self.server, "has_player_cast", False)
                and fields == ["Users", self.server.viewer_id, "Items", self.server.fixture_item]):
            movie = json.loads(body)
            for credit in movie.get("People", []):
                if credit.get("Id") in self.server.cast_ids:
                    credit["Name"] = CAST_DISPLAY_NAME
            body = json.dumps(movie).encode()
        if status == 200 and getattr(self.server, "caption_viewers", None) and fields == ["Users", "AuthenticateByName"]:
            login = json.loads(body)
            viewer = login["User"]["Id"]
            if viewer in self.server.caption_viewers and not login["User"]["Policy"]["IsAdministrator"]:
                with self.server.lock:
                    self.server.tokens.add(login["AccessToken"])
                    self.server.caption_tokens[login["AccessToken"]] = viewer
        iphone_preplay_pgs = getattr(self.server, "iphone_preplay_pgs", False)
        correlates_playback_session = (self.server.quality_stop or iphone_preplay_pgs
                                       or getattr(self.server, "iphone_hls_reconnect", False))
        if (status == 200 and correlates_playback_session
                and len(fields) == 3 and fields[0] == "Items" and fields[2] == "PlaybackInfo"):
            playback = json.loads(body)
            with self.server.lock:
                for event in reversed(self.server.receipt["events"]):
                    if event["event"] == "negotiate" and event["item"] == fields[1] and event["session"] is None:
                        event["session"] = playback.get("PlaySessionId")
                        if iphone_preplay_pgs:
                            selected = next((source for source in playback["MediaSources"]
                                             if source["Id"].casefold() == (event["source"] or "").casefold()), {})
                            event["reportedContainer"] = selected.get("Container")
                        break
        super().reply(status, body, content_type, headers)

    def favorite_activity(self, path):
        if not getattr(self.server, "favorite_armed", False):
            return None
        parts = path.strip("/").split("/")
        if len(parts) == 2 and parts[0] == "UserFavoriteItems" and self.command in {"POST", "DELETE"}:
            kind = "favorite" if self.command == "POST" else "unfavorite"
        elif len(parts) == 4 and parts[0] == "Users" and parts[2] == "Items" and self.command == "GET":
            kind = "read"
        else:
            return None
        exact = parts[-1].replace("-", "").casefold() == self.server.fixture_item.replace("-", "").casefold()
        if kind == "read":
            with self.server.lock:
                closed = any(event["event"] == "stop" for event in self.server.receipt["events"])
            if not exact or closed:
                return None
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        authorized = token is not None and token[1] in self.server.tokens
        if kind == "read":
            authorized = authorized and parts[1] == self.server.viewer_id
        return {"kind": kind, "item": parts[-1], "authorized": authorized, "exact": exact}

    def catalog_rejection(self, path, query):
        self.favorite_probe = self.favorite_activity(path)
        fields = path.strip("/").split("/")
        if (getattr(self.server, "iphone_player_cast", None) == "unavailable" and self.command == "GET"
                and fields[:3] == ["Users", self.server.viewer_id, "Items"]
                and len(fields) == 4 and fields[3] in self.server.cast_ids):
            self.observe_response(path, query, None, 403)
            return 403
        if getattr(self.server, "player_cast", None) and path == "/Sessions/Playing/Stopped":
            mode = self.server.player_cast
            if mode in {"select", "refused", "detached"} and not self.server.cast_intercepted:
                token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
                if token and token[1] in self.server.tokens:
                    self.server.cast_intercepted = True
                    with self.server.lock:
                        self.server.receipt["castEvents"].append({"kind": "stopPending"})
                    if mode == "refused" or not self.server.released.wait(timeout=24):
                        length = int(self.headers.get("Content-Length", "0"))
                        self.observe_response(path, query, self.rfile.read(length), 409)
                        return 409
        if activity := self.favorite_probe:
            favorite_log = self.server.receipt["favoriteEvents"]
            status = None
            if not activity["authorized"] or not activity["exact"]:
                status = 403
            elif self.server.player_favorite == "refused" and activity["kind"] == "favorite":
                status = 409
            if status is not None:
                with self.server.lock:
                    favorite_log.append(dict(activity, status=status))
                return status
            if (self.server.player_favorite == "stale" and self.server.favorite_hold_enabled
                    and activity["kind"] == "read" and not self.server.favorite_held):
                self.server.favorite_held = True
                with self.server.lock:
                    favorite_log.append(dict(activity, kind="readHeld", status=0))
                if not self.server.released.wait(timeout=19):
                    return 504
        if (self.server.inline_scrub == "unavailable" and self.command == "GET"
                and path.lower().startswith(f"/videos/{self.server.fixture_item.lower()}/trickplay/")):
            self.observe_response(path, query, None, 404)
            return 404
        if path != "/Sessions/Playing/Stopped" or not self.server.quality_stop:
            return None
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            if self.server.intercepted_stop or not token or token[1] not in self.server.tokens:
                return None
            events = self.server.receipt["events"]
            active = next((entry for entry in reversed(events) if entry["event"] == "start"), None)
            changing_quality = any(entry["event"] == "negotiate" and entry["bitrate"] == 2_000_000 for entry in events)
            if not active or not changing_quality:
                return None
            self.server.intercepted_stop = True
            self.server.receipt["events"].append(dict(active, event="stopPending"))
        if self.server.quality_stop == "held" and self.server.released.wait(timeout=24):
            return None
        length = int(self.headers.get("Content-Length", "0"))
        report = self.rfile.read(length)
        self.observe_response(path, query, report, 409)
        return 409

    def observe_response(self, path, query, body, status):
        if activity := getattr(self, "favorite_probe", None):
            with self.server.lock:
                self.server.receipt["favoriteEvents"].append(dict(activity, status=status))
            if (self.server.iphone_player_favorite == "accepted-close"
                    and activity["kind"] == "favorite" and 200 <= status < 300):
                self.server.released.wait(timeout=19)
        fields = path.strip("/").split("/")
        if (getattr(self.server, "iphone_player_cast", None) and self.command == "GET" and "personids" in query
                and fields[:1] == ["Users"] and fields[2:] == ["Items"]):
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            with self.server.lock:
                self.server.receipt["castAppearanceReads"].append({
                    "id": query["personids"], "status": status,
                    "authorized": bool(token and token[1] in self.server.tokens and fields[1] == self.server.viewer_id),
                    "stopAccepted": any(event["event"] == "stop" and event["status"] == 204
                                        for event in self.server.receipt["events"]),
                })
        observes_cast = (getattr(self.server, "has_player_cast", False)
                         or getattr(self.server, "player_cast", None) or getattr(self.server, "iphone_player_cast", None))
        if (observes_cast and self.command == "GET" and len(fields) == 4
                and fields[0] == "Users" and fields[2] == "Items"):
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            authorized = bool(token and token[1] in self.server.tokens and fields[1] == self.server.viewer_id)
            if getattr(self.server, "iphone_player_cast", None) and fields[-1] == self.server.fixture_item:
                with self.server.lock:
                    self.server.receipt["castTitleReads"].append({"status": status, "authorized": authorized})
            if fields[-1] in self.server.cast_ids:
                with self.server.lock:
                    self.server.receipt["castEvents"].append({
                        "kind": "person", "id": fields[-1], "status": status, "authorized": authorized,
                        "stopAccepted": any(event["event"] == "stop" and event["status"] == 204
                                            for event in self.server.receipt["events"]),
                    })
        if path in {"/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"}:
            event = {"/Sessions/Playing": "start", "/Sessions/Playing/Progress": "progress",
                     "/Sessions/Playing/Stopped": "stop"}[path]
            report = json.loads(body)
            item, source = report.get("ItemId"), report.get("MediaSourceId")
        elif len(fields) == 3 and fields[0] == "Items" and fields[2] == "PlaybackInfo":
            event, item, report = "negotiate", fields[1], json.loads(body) if body else {}
            source = report.get("MediaSourceId", query.get("mediasourceid"))
        elif len(fields) == 4 and fields[:3] == ["Plugins", "Edl", "ByItem"]:
            event, item, source, report = "edl", fields[-1], query.get("mediasourceid"), {}
        elif path == "/Videos/ActiveEncodings" and self.command == "DELETE":
            event, item, source, report = "encoderRelease", self.server.fixture_item, None, {}
        elif (self.server.recognizes_subtitle_reads and len(fields) >= 6 and fields[0].lower() == "videos"
              and fields[3] == "Subtitles" and self.command == "GET"):
            event, item, source, report = "subtitle", fields[1], fields[2], {}
        elif len(fields) >= 3 and fields[0].lower() == "videos" and self.command == "GET":
            if len(fields) == 5 and fields[2].lower() == "trickplay":
                event = "preview"
            elif fields[-1].endswith(".m3u8"):
                event = "hls"
            elif fields[-1].startswith("stream"):
                event = "stream"
            else:
                return
            item, source, report = fields[1], query.get("mediasourceid"), {}
        else:
            return
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        token_value = token[1] if token else query.get("api_key")
        with self.server.lock:
            self.server.receipt["events"].append({
                "event": event, "item": item, "source": source,
                "session": report.get("PlaySessionId", query.get("playsessionid")),
                "ticks": report.get("PositionTicks"), "paused": report.get("IsPaused"),
                **({"observedAt": monotonic()} if getattr(self.server, "speed_samples", False) else {}),
                "bitrate": report.get("MaxStreamingBitrate") if event == "negotiate" else None,
                "videoBitrate": int(query["videobitrate"]) if event == "hls" and query.get("videobitrate", "").isdigit() else None,
                "sheet": fields[-1] if event == "preview" else None,
                "subtitleIndex": int(fields[4]) if event == "subtitle" and fields[4].isdigit() else None,
                "method": report.get("PlayMethod"), "status": status,
                "requestedSubtitleIndex": report.get("SubtitleStreamIndex") if event == "negotiate" else None,
                "requestedAudioIndex": report.get("AudioStreamIndex") if event == "negotiate" else None,
                "allowsDirectPlay": report.get("EnableDirectPlay") if event == "negotiate" else None,
                "videoStreamCopy": query.get("allowvideostreamcopy") if event == "hls" else None,
                "offeredVideoCodec": query.get("videocodec") if event == "hls" else None,
                "authorized": token_value in self.server.tokens,
                **({"captionViewer": self.server.caption_tokens.get(token_value)} if getattr(self.server, "caption_viewers", None) else {}),
            })
            if (self.server.inline_capture and event == "preview" and status == 200
                    and token_value in self.server.tokens and self.server.capture_thread is None):
                def capture_held_preview():
                    sleep(0.9)
                    subprocess.run(["xcrun", "simctl", "io", self.server.inline_device, "screenshot",
                                    str(self.server.inline_capture)], stdout=subprocess.DEVNULL, check=True)
                self.server.capture_thread = Thread(target=capture_held_preview)
                self.server.capture_thread.start()


def write_movie(output, codec, size, high_bitrate=False, duration=48, color=None, preview_bands=False,
                motion_marker=False, phone_filmstrip=False, dual_audio=False, framing_pattern=False,
                orientation_bars=False):
    video = f"color=c={color}:s={size}:r=24:d={duration}" if color else f"testsrc2=size={size}:rate=24:duration={duration}"
    arguments = [
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-threads", "2",
        "-f", "lavfi", "-i", video,
        "-f", "lavfi", "-i", f"sine=frequency=550:duration={duration}",
    ]
    if dual_audio:
        arguments += [
            "-f", "lavfi", "-i", f"sine=frequency=690:duration={duration}",
            "-map", "0:v:0", "-map", "1:a:0", "-map", "2:a:0",
            "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=jpn",
            "-disposition:a:0", "default", "-disposition:a:1", "0",
        ]
    arguments += ["-c:v", codec, "-pix_fmt", "yuv420p", "-c:a", "aac"]
    if codec == "libx264":
        arguments += ["-preset", "ultrafast"]
    if high_bitrate:
        arguments += ["-b:v", "4M", "-minrate", "4M", "-maxrate", "4M", "-bufsize", "8M",
                      "-x264-params", "nal-hrd=cbr:force-cfr=1"]
    if output.suffix == ".mp4":
        arguments += ["-movflags", "+faststart"]
    if preview_bands:
        filters = ["drawbox=c=lime:t=fill:enable='gte(t,20)*lt(t,30)'",
                   "drawbox=c=blue:t=fill:enable='gte(t,30)*lt(t,40)'"]
        if phone_filmstrip:
            filters.extend(["drawbox=c=cyan:t=fill:enable='gte(t,40)*lt(t,50)'",
                            "drawbox=c=blue:t=fill:enable='gte(t,50)'"])
        if motion_marker:
            marker_y = 285 if phone_filmstrip else 90
            box = f"drawbox=x=90:y={marker_y}:w=72:h=72:t=fill"
            filters.extend([f"{box}:c=black", f"{box}:c=white:enable='not(mod(floor(t),2))'"])
        arguments += ["-vf", ",".join(filters)]
    if framing_pattern:
        # A centered square and top/bottom stripes distinguish proportional crop from stretch.
        bottom_color = "blue" if orientation_bars else "red"
        arguments += ["-vf", "drawbox=x=0:y=0:w=iw:h=48:c=red:t=fill,"
                      f"drawbox=x=0:y=ih-48:w=iw:h=48:c={bottom_color}:t=fill,"
                      "drawbox=x=270:y=190:w=100:h=100:c=lime:t=fill"]
    subprocess.run([*arguments, str(output)], check=True)


def write_primary_caption_cues(folder, stem, stable_cue, secondary_timing, size_sample=False, secondary_size_sample=False):
    if secondary_size_sample:
        (folder / f"{stem}.eng.srt").write_text("1\n00:00:08,000 --> 00:01:20,000\nENGLISH CUE\n")
        (folder / f"{stem}.fra.srt").write_text("1\n00:00:08,000 --> 00:01:20,000\nFRENCH CUE\n")
    elif secondary_timing:
        write_dense_caption_cues(folder / f"{stem}.eng.srt", "Primary cue", padded=True)
        write_dense_caption_cues(folder / f"{stem}.fra.srt", "Secondary cue", padded=True)
    elif stable_cue:
        primary = "SIZE SAMPLE" if size_sample else "Original primary glyphs"
        (folder / f"{stem}.eng.srt").write_text(f"1\n00:00:15,500 --> 00:01:20,000\n{primary}\n")
        (folder / f"{stem}.fra.srt").write_text("1\n00:00:15,500 --> 00:01:20,000\nIndependent secondary cue\n")
    else:
        write_primary_delay_cues(folder, stem)
    bitmap = runpy.run_path(str(NATIVE / "Integration/run-silo-bitmap-subtitle-fixture.py"))
    bitmap["write_bitmap"](folder / f"{stem}.spa.sup", display_times=(8.2,))


def write_primary_delay_cues(folder, stem):
    write_dense_caption_cues(folder / f"{stem}.eng.srt", "Original cue")
    (folder / f"{stem}.fra.srt").write_text("1\n00:00:08,000 --> 00:01:20,000\nIndependent secondary cue\n")


def write_dense_caption_cues(path, label, padded=False):
    def timestamp(milliseconds):
        seconds, remainder = divmod(milliseconds, 1000)
        minutes, seconds = divmod(seconds, 60)
        return f"00:{minutes:02}:{seconds:02},{remainder:03}"

    cues = []
    for index in range(800):
        start = 8017 + index * 100
        number = f"{index:03d}" if padded else str(index)
        cues.append(f"{index + 1}\n{timestamp(start)} --> {timestamp(start + 100)}\n{label} {number}\n")
    path.write_text("\n".join(cues))


def write_external_pgs_fixture(folder, selected_stem, other_file, iphone_pgs):
    bitmap = runpy.run_path(str(NATIVE / "Integration/run-silo-bitmap-subtitle-fixture.py"))["write_bitmap"]
    first = folder / "first.sup"
    second = folder / "second.sup"
    boundary = 36 if iphone_pgs else 24
    bitmap(first, display_times=(15.5,), clear_time=boundary)
    bitmap(second, display_times=(boundary + 0.2,), clear_time=92, color=(145, 34, 54))
    (folder / f"{selected_stem}.spa.sup").write_bytes(first.read_bytes() + second.read_bytes())
    first.unlink()
    second.unlink()
    (folder / f"{selected_stem}.eng.srt").write_text("1\n00:00:09,000 --> 00:01:30,000\nSeparate English cue\n")
    (folder / f"{selected_stem}.fra.srt").write_text("1\n00:00:09,000 --> 00:01:30,000\nIndependent secondary cue\n")

    embedded = folder / "embedded.sup"
    bitmap(embedded, display_times=(2,), color=(170, 220, 220))
    subprocess.run([
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-i", str(other_file), "-f", "sup", "-i", str(embedded),
        "-map", "0", "-map", "1:s:0", "-c", "copy", "-metadata:s:s:0", "language=jpn",
        str(other_file.with_suffix(".mkv")),
    ], check=True)
    embedded.unlink()
    other_file.unlink()
    bitmap(other_file.with_suffix(".spa.sup"), display_times=(2,), color=(175, 25, 170))
    other_file.with_suffix(".nfo").write_text(f"<movie><title>{TITLE}</title><year>2025</year></movie>\n")


def add_embedded_chapters(movie, chapter_starts, duration):
    metadata = movie.with_suffix(".ffmetadata")
    remuxed = movie.with_name(f"{movie.stem}-chapter-remux.mp4")
    ends = (*chapter_starts[1:], duration)
    metadata.write_text(";FFMETADATA1\n" + "".join(
        f"[CHAPTER]\nTIMEBASE=1/1000\nSTART={start * 1000}\nEND={end * 1000}\ntitle=Fixture chapter {index}\n"
        for index, (start, end) in enumerate(zip(chapter_starts, ends), 1)
    ))
    subprocess.run([
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-i", str(movie), "-i", str(metadata),
        "-map", "0:v:0", "-map", "0:a:0", "-map_chapters", "1", "-c", "copy", "-movflags", "+faststart", str(remuxed),
    ], check=True)
    remuxed.replace(movie)
    metadata.unlink()
    embedded = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-show_chapters", "-of", "json", str(movie),
    ]))["chapters"]
    assert tuple(float(chapter["start_time"]) for chapter in embedded) == chapter_starts


def arrange_media(media, mode, quality_stop=None, seek_preview=False, scrub_pause=False, fullscreen=False,
                  preview_edl=PREVIEW_EDL, phone_motion=False, phone_filmstrip=False, player_sheet=False,
                  primary_text=False, stable_primary_text=False, external_pgs=False, preplay_pgs=False,
                  iphone_pgs=False, framing=False, secondary_timing=False, standalone_steps=None, solid_clickpad=False,
                  portrait_caption_background=False, size_sample=False, secondary_size_sample=False,
                  player_cast=False, orientation_bars=False, favorite_alternate=False):
    for name in (TITLE, DECOY):
        folder = media / f"{name} (2025)"
        folder.mkdir(parents=True)
        kind = mode if name == TITLE else "direct"
        codec = "mpeg4" if kind == "encode" else "libx264"
        extension = "mp4" if kind == "direct" else "mkv"
        stem = folder.name
        if name == TITLE and mode == "direct":
            stem += f" - {'01 ' if standalone_steps else ''}{SELECTED_CUT}"
            other_file = folder / f"{folder.name} - {'00 ' if favorite_alternate else ''}{OTHER_CUT}.mp4"
            if not standalone_steps:
                write_movie(other_file, "libx264", "320x180",
                            duration=64 if seek_preview else 48, color="magenta" if seek_preview else None)
        testing_quality = name == TITLE and quality_stop is not None
        testing_preview = name == TITLE and seek_preview
        motion_marker = testing_preview and scrub_pause
        duration = 120 if motion_marker and not phone_motion else 64 if testing_preview else 70 if testing_quality and quality_stop == "refused" else 48
        if name == TITLE and player_sheet:
            duration = 100
        if name == TITLE and standalone_steps:
            duration = 100 if standalone_steps == "chapters" else 64
        tests_framing = framing and name == TITLE
        size = "640x480" if tests_framing else "640x272" if testing_preview and fullscreen else "640x360"
        if portrait_caption_background and name == TITLE:
            # Match the portrait viewport so the authored caption has picture behind it.
            size = "240x520"
        write_movie(folder / f"{stem}.{extension}", codec, size, high_bitrate=testing_quality, duration=duration,
                    color="navy" if tests_framing or external_pgs or stable_primary_text or secondary_timing or solid_clickpad
                    else "red" if testing_preview else None,
                    preview_bands=testing_preview, motion_marker=motion_marker,
                    phone_filmstrip=phone_filmstrip, dual_audio=preplay_pgs and name == TITLE,
                    framing_pattern=tests_framing, orientation_bars=orientation_bars and tests_framing)
        if name == TITLE and standalone_steps:
            if standalone_steps == "chapters":
                add_embedded_chapters(folder / f"{stem}.mp4", STANDALONE_CHAPTERS, duration)
            write_movie(other_file, "libx264", "320x180", color="magenta")
        credits = "".join(f"<actor><name>{person}</name><role>{role}</role></actor>" for person, role in CAST) if player_cast and name == TITLE else ""
        metadata = f"<movie><title>{name}</title><year>2025</year>{credits}</movie>\n"
        for movie in folder.glob(f"*.{extension}"):
            movie.with_suffix(".nfo").write_text(metadata)
        if name == TITLE:
            sidecar = folder / "edl"
            sidecar.mkdir()
            edl = preview_edl if seek_preview else EDL
            if standalone_steps:
                edl = STANDALONE_EDL
            elif iphone_pgs:
                edl = IPHONE_PGS_EDL
            elif primary_text or external_pgs:
                edl = PRIMARY_DELAY_EDL
            (sidecar / f"{stem}.edl").write_text(edl)
            if primary_text:
                write_primary_caption_cues(folder, stem, stable_cue=stable_primary_text,
                                           secondary_timing=secondary_timing, size_sample=size_sample,
                                           secondary_size_sample=secondary_size_sample)
            elif external_pgs:
                write_external_pgs_fixture(folder, stem, other_file, iphone_pgs)
            else:
                (folder / f"{stem}.en.srt").write_text("1\n00:00:05,000 --> 00:00:12,000\nKnown source\n")


def assert_stock_previews(administrator, viewer, user_id, item, selected, alternate,
                          split_sheets=False, fullscreen=False, phone_filmstrip=False):
    tasks = administrator.request("/ScheduledTasks")
    extraction = next(task for task in tasks if "Trickplay" in task["Name"] and "Generate" in task["Name"])
    try:
        administrator.request(f"/ScheduledTasks/Running/{extraction['Id']}", "POST")
    except RuntimeError as error:
        if "HTTP 409" not in str(error):
            raise
    def normalized(identifier):
        return identifier.replace("-", "").lower()
    for _ in range(45):
        data = viewer.request(f"/Users/{user_id}/Items/{item}?Fields=MediaSources,Trickplay")
        versions = {normalized(version): widths for version, widths in data.get("Trickplay", {}).items()}
        if all(normalized(version) in versions for version in (selected, alternate)):
            break
        sleep(1)
    else:
        raise RuntimeError(f"Stock Jellyfin did not publish Trickplay for both exact editions: {list(versions)}")

    def tile(version, seconds):
        widths = versions[normalized(version)]
        grid = min(widths.values(), key=lambda value: (abs(value["Width"] - 320), value["Width"]))
        index = seconds * 1000 // grid["Interval"]
        width, height = grid["Width"], grid["Height"]
        columns, rows = grid["TileWidth"], grid["TileHeight"]
        assert 0 <= index < grid["ThumbnailCount"]
        sheet, offset = divmod(index, columns * rows)
        sprite = viewer.request(f"/Videos/{item}/Trickplay/{width}/{sheet}.jpg?" + urlencode({"mediaSourceId": version}))
        x, y = offset % columns * width, offset // columns * height
        color = subprocess.check_output([
            "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-i", "pipe:0",
            "-vf", f"crop={width}:{height}:{x}:{y},scale=1:1", "-frames:v", "1",
            "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1",
        ], input=sprite)
        assert len(color) == 3
        return list(color), sheet

    initial, center_sheet = tile(selected, 35)
    earlier, previous_sheet = tile(selected, 25)
    later, next_sheet = tile(selected, 45)
    other, _ = tile(alternate, 25)
    assert initial[2] > max(initial[:2]) + 100, initial
    assert earlier[1] > max(earlier[0], earlier[2]) + 100, earlier
    if phone_filmstrip:
        first, first_sheet = tile(selected, 15)
        last, _ = tile(selected, 55)
        assert first[0] > max(first[1:]) + 100, first
        assert min(later[1:]) > later[0] + 100, later
        assert last[2] > max(last[:2]) + 100, last
        assert (first_sheet, previous_sheet, next_sheet) == (0, 0, 1)
        print(json.dumps({"stockIPhoneFilmstrip": {"left15": first, "center25": earlier, "right45": later,
                                                 "sheets": [first_sheet, previous_sheet, next_sheet]}}), flush=True)
    else:
        assert later[0] > max(later[1:]) + 100, later
    assert min(other[0], other[2]) > other[1] + 100, other
    if fullscreen:
        tiles = versions[normalized(selected)].values()
        sizes = [(tile["Width"], tile["Height"]) for tile in tiles]
        assert all(abs(height / width - 272 / 640) < 0.02 for width, height in sizes), sizes
        print(json.dumps({"stockFullScreenTileSizes": sizes}), flush=True)
    if split_sheets:
        assert previous_sheet == center_sheet != next_sheet, (previous_sheet, center_sheet, next_sheet)
        print(json.dumps({"stockFilmstripSheets": [previous_sheet, center_sheet, next_sheet]}), flush=True)
    print(json.dumps({"stockPreviewPixels": {"selected35": initial, "selected25": earlier,
                                           "selected45": later, "alternate25": other}}), flush=True)


def arrange_viewer(address, mode, quality_stop=None, seek_preview=False, filmstrip=False, fullscreen=False,
                   preview_edl=PREVIEW_EDL, phone_filmstrip=False, second_viewer=False, player_sheet=False,
                   primary_text=False, expected_external_pgs=None, preplay_pgs=False, iphone_pgs=False, framing=False,
                   standalone_steps=None, player_cast=False, favorite_alternate=False):
    administrator = DVR["Jellyfin"](address)
    DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
    # A scan may start as soon as the library is added, so install the sprite layout first.
    configuration = administrator.request("/System/Configuration")
    configuration["MinResumeDurationSeconds"] = 0
    if filmstrip or fullscreen:
        configuration["TrickplayOptions"].update({"Interval": 10_000, "TileWidth": 2, "TileHeight": 2})
    administrator.request("/System/Configuration", "POST", configuration)
    if seek_preview:
        library_query = urlencode({"name": "Playback Diagnostics", "collectionType": "movies", "refreshLibrary": "false"})
        administrator.request("/Library/VirtualFolders?" + library_query, "POST", {"LibraryOptions": {
            "PathInfos": [{"Path": "/media"}], "EnableInternetProviders": False, "EnableRealtimeMonitor": False,
            "EnableTrickplayImageExtraction": True, "ExtractTrickplayImagesDuringLibraryScan": True,
            "SaveTrickplayWithMedia": False,
        }})
    else:
        administrator.add_library("Playback Diagnostics", "movies", "/media")
    password = secrets.token_urlsafe(18)
    administrator.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    user = login["User"]
    assert not user["Policy"]["IsAdministrator"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    sleep(2)
    administrator.request("/Library/Refresh", "POST")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "Fields": "MediaSources"})
    for _ in range(45):
        movies = viewer.request(f"/Users/{user['Id']}/Items?{query}")["Items"]
        candidates = [item for item in movies if item["Name"].startswith(TITLE) and item.get("MediaSources")]
        if candidates and any(movie["Name"] == DECOY for movie in movies):
            if mode != "direct" or any(len(candidate["MediaSources"]) == 2 for candidate in candidates):
                break
        sleep(1)
    else:
        labels = [(movie["Name"], len(movie.get("MediaSources", []))) for movie in movies]
        raise RuntimeError(f"Stock Jellyfin did not expose the exact diagnostics fixture: {labels!r}.")
    item_id = next(candidate["Id"] for candidate in candidates
                   if mode != "direct" or len(candidate["MediaSources"]) == 2)
    fields = "MediaSources,Chapters" if standalone_steps else "MediaSources"
    film = viewer.request(f"/Users/{user['Id']}/Items/{item_id}?" + urlencode({"Fields": fields}))
    sources = film["MediaSources"]
    cut = ""
    if mode == "direct":
        source, = [entry for entry in sources if SELECTED_CUT in entry["Name"]]
        assert len(sources) == 2 and any(OTHER_CUT in entry["Name"] for entry in sources)
        cut = source["Name"]
    else:
        source, = sources
    source_id = source["Id"]
    if favorite_alternate and source_id == item_id:
        raise RuntimeError("Stock Jellyfin must use a distinct source ID for the selected Favorite fixture edition.")
    if quality_stop and source["Bitrate"] <= 2_000_000:
        raise RuntimeError("The stock quality fixture must start above the requested 2 Mbps cap.")
    video = next(track for track in source["MediaStreams"] if track["Type"] == "Video")
    assert video["Codec"] == ("mpeg4" if mode == "encode" else "h264")
    if framing:
        assert (video["Width"], video["Height"]) == (640, 480), video
    assert source["Container"] == ("mp4" if mode == "direct" else "mkv")
    standalone_metadata = None
    if standalone_steps:
        wanted = [value * 10_000_000 for value in STANDALONE_CHAPTERS] if standalone_steps == "chapters" else []
        for _ in range(30):
            if favorite_alternate:
                selected_edition = viewer.request(f"/Users/{user['Id']}/Items/{source_id}?" + urlencode({"Fields": fields}))
                chapter_list = selected_edition.get("Chapters") or []
            else:
                chapter_list = source.get("Chapters") or film.get("Chapters") or []
            chapters = [chapter["StartPositionTicks"] for chapter in chapter_list]
            if chapters == wanted:
                break
            sleep(1)
            film = viewer.request(f"/Users/{user['Id']}/Items/{item_id}?" + urlencode({"Fields": fields}))
            source, = [entry for entry in film["MediaSources"] if entry["Id"] == source_id]
        else:
            direct = viewer.request(f"/Users/{user['Id']}/Items/{source_id}?" + urlencode({"Fields": fields}))
            direct_chapters = [chapter["StartPositionTicks"] for chapter in direct.get("Chapters", [])]
            raise RuntimeError(f"Stock movie chapters {chapters}, direct selected source chapters {direct_chapters}, "
                               f"root selects exact source: {item_id == source_id}.")
        other, = [entry for entry in sources if OTHER_CUT in entry["Name"]]
        assert film["Type"] == "Movie" and source["RunTimeTicks"] > other["RunTimeTicks"]
        standalone_metadata = {"chapters": chapters, "runtime": source["RunTimeTicks"], "alternate": other["Id"]}
        print(json.dumps({"stockStandaloneChapters": standalone_metadata}, sort_keys=True), flush=True)
    if player_cast:
        movie = viewer.request(f"/Users/{user['Id']}/Items/{item_id}")
        cast_stock = []
        for name, role in CAST:
            credit, = [credit for credit in movie["People"] if credit["Name"] == name and credit["Role"] == role]
            person = viewer.request(f"/Users/{user['Id']}/Items/{credit['Id']}")
            assert (person["Id"], person["Name"], person["Type"]) == (credit["Id"], name, "Person")
            cast_stock.append({"id": credit["Id"], "role": role, "name": CAST_DISPLAY_NAME, "personName": name})
        assert len({credit["id"] for credit in cast_stock}) == len(CAST)
        standalone_metadata["cast"] = cast_stock
    delay_tracks = {}
    if player_sheet:
        playback_query = urlencode({"UserId": user["Id"], "MediaSourceId": source_id})
        playback = viewer.request(f"/Items/{item_id}/PlaybackInfo?{playback_query}")
        selected, = [candidate for candidate in playback["MediaSources"] if candidate["Id"] == source_id]
        subtitles = [(track.get("Codec"), track.get("IsExternal")) for track in selected["MediaStreams"]
                     if track.get("Type") == "Subtitle"]
        if not any(external and codec in {"srt", "subrip"} for codec, external in subtitles):
            raise RuntimeError(f"Stock Jellyfin did not advertise the selected cut's external SRT: {subtitles!r}")
        if primary_text or expected_external_pgs is not None:
            by_language = {track["Language"]: track for track in selected["MediaStreams"]
                           if track["Type"] == "Subtitle" and track.get("IsExternal") and track.get("Language")}
            for role, languages, codecs in (("primary", ("eng", "en"), {"srt", "subrip"}),
                                             ("secondary", ("fra", "fre", "fr"), {"srt", "subrip"}),
                                             ("bitmap", ("spa", "es"), {"pgssub", "pgs"})):
                track = next((by_language[language] for language in languages if language in by_language), {})
                if track.get("Codec", "").lower() not in codecs:
                    raise RuntimeError(f"Expected real {role} stream in the selected cut: {list(by_language)!r}")
                delay_tracks[role] = track["Index"]
                if (role == "primary" or (primary_text and role == "secondary")
                        or (preplay_pgs and role == "bitmap") or (iphone_pgs and role in {"bitmap", "secondary"})):
                    delay_tracks[role + "Name"] = track.get("DisplayTitle") or track["Title"]
        if preplay_pgs:
            japanese, = (track for track in selected["MediaStreams"]
                         if track["Type"] == "Audio" and track.get("Language") == "jpn")
            english, = (track for track in selected["MediaStreams"]
                        if track["Type"] == "Audio" and track.get("Language") == "eng")
            assert english["Index"] != japanese["Index"] and english["IsDefault"]
            delay_tracks["audio"] = japanese["Index"]
            delay_tracks["audioName"] = japanese.get("DisplayTitle") or japanese["Title"]
        if expected_external_pgs is not None:
            other, = [entry for entry in sources if OTHER_CUT in entry["Name"]]
            if iphone_pgs and preplay_pgs:
                delay_tracks["alternateCut"] = other["Name"]
            decoys = {(track.get("IsExternal") is True, track.get("Codec", "").lower())
                      for track in other["MediaStreams"] if track["Type"] == "Subtitle"}
            if not {(True, "pgssub"), (False, "pgssub")}.issubset(decoys):
                raise RuntimeError(f"Expected stock embedded and external PGS decoys on the alternate edition: {decoys!r}")
            route = f"/Videos/{item_id}/{source_id}/Subtitles/{delay_tracks['bitmap']}/0/Stream.pgssub"
            if viewer.request(route) != expected_external_pgs:
                raise RuntimeError("The ordinary viewer did not get the exact selected stock SUP bytes.")
    export = viewer.request(f"/Plugins/Edl/ByItem/{item_id}?" + urlencode({"mediaSourceId": source_id}))
    expected_edl = preview_edl if seek_preview else EDL
    if standalone_steps:
        expected_edl = STANDALONE_EDL
    elif iphone_pgs:
        expected_edl = IPHONE_PGS_EDL
    elif primary_text or expected_external_pgs is not None:
        expected_edl = PRIMARY_DELAY_EDL
    assert export.decode().splitlines() == expected_edl.splitlines()
    if seek_preview:
        alternate, = [entry["Id"] for entry in sources if OTHER_CUT in entry["Name"]]
        assert_stock_previews(administrator, viewer, user["Id"], item_id, source_id, alternate,
                              split_sheets=filmstrip or fullscreen, fullscreen=fullscreen, phone_filmstrip=phone_filmstrip)
    bookmark = f"/UserItems/{item_id}/UserData"
    bookmark_ticks = 500_000_000 if phone_filmstrip else 350_000_000 if seek_preview else 20_000_000
    viewer.request(bookmark, "POST", {"PlaybackPositionTicks": bookmark_ticks})
    assert viewer.request(bookmark)["PlaybackPositionTicks"] == bookmark_ticks
    library = next(library["Id"] for library in viewer.request(f"/Users/{user['Id']}/Views")["Items"]
                   if library["Name"] == "Playback Diagnostics")
    version = administrator.request("/System/Info/Public")["Version"]
    print(f"Stock Jellyfin {version} verified authorized {source['Container']}/{video['Codec']} and plugin EDL.", flush=True)
    second_password = ""
    second_viewer_id = ""
    if second_viewer:
        second_password = secrets.token_urlsafe(18)
        administrator.request("/Users/New", "POST", {"Name": SECOND_VIEWER, "Password": second_password})
        second = DVR["Jellyfin"](address).request("/Users/AuthenticateByName", "POST", {
            "Username": SECOND_VIEWER, "Pw": second_password,
        })["User"]
        second_viewer_id = second["Id"]
        assert second_viewer_id != user["Id"] and not second["Policy"]["IsAdministrator"]
    return password, user["Id"], library, item_id, source_id, cut, second_password, second_viewer_id, delay_tracks, standalone_metadata


def video_processing(config, bitrate_limits=None):
    codecs = set()
    for log in (config / "log").glob("FFmpeg*.log"):
        content = log.read_text(errors="replace")
        if "-hls_time" in content:
            video_codecs = re.findall(r"-(?:codec|c):v:(?:0|\d+) ([-A-Za-z0-9_]+)", content)
            codecs.update(video_codecs)
            if bitrate_limits is not None and any(codec != "copy" for codec in video_codecs):
                bitrate_limits.update(int(rate) for rate in
                                      re.findall(r"-maxrate(?::v(?::\d+)?)? (\d+)\b", content))
    return sorted(codecs)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--mode", choices=("direct", "remux", "encode"), default="direct")
    scenario = parser.add_mutually_exclusive_group()
    scenario.add_argument("--tv-player-sheet", choices=("subtitles-paused", "subtitles-moving", "subtitles-delay-paused",
                                                          "subtitles-pgs-paused", "subtitles-size-paused", "subtitles-offset-paused", "subtitles-colors-paused",
                                                          "subtitles-secondary-colors-paused", "subtitles-secondary-size-paused",
                                                          "subtitles-secondary-spacing-paused", "subtitles-secondary-timing-paused",
                                   "framing-paused", "framing-relaunch-paused", "timeline-paused", "timeline-moving"),
                          help="Verify the first Siri Remote Play/Pause after returning from a player sheet.")
    scenario.add_argument("--tv-standalone-steps", choices=("chapters", "chapterless-close", "chapterless-finish"),
                          help="Verify native movie Next and Previous on the exact authorized stock EDL edition.")
    scenario.add_argument("--tv-player-info", choices=("hidden", "restored", "configured-hidden", "restored-baseline"),
                          help="Verify saved native Playback Information visibility and stock delivery diagnostics.")
    scenario.add_argument("--tv-player-zoom", choices=("hidden", "restored", "configured-hidden", "default"),
                          help="Verify saved Zoom action visibility and real stock 4:3 framing.")
    scenario.add_argument("--tv-player-speed", choices=("hidden", "restored", "configured-hidden"),
                          help="Verify saved native Speed visibility in a stock Jellyfin EDL movie.")
    scenario.add_argument("--tv-clickpad-policy", choices=("always", "controlsVisible", "controlsVisibleHold", "pausedOnly", "persisted"),
                          help="Exercise the exact Apple TV clickpad rules on an authorized stock EDL movie.")
    scenario.add_argument("--iphone-external-pgs", action="store_true",
                          help="Verify in-player PGS and independent text from the selected iPhone VOD edition.")
    scenario.add_argument("--iphone-preplay-pgs", action="store_true",
                          help="Verify iPhone Details PGS, native audio, Cancel, and Off on the selected edition.")
    scenario.add_argument("--iphone-pip", choices=("foreground", "manual", "automatic"),
                          help="Check the exact iPhone Direct Play session through foregrounding or Picture in Picture.")
    scenario.add_argument("--iphone-secondary-timing", action="store_true",
                          help="Verify the native iPhone secondary cue ruler on the original stock EDL source.")
    scenario.add_argument("--iphone-secondary-fill", action="store_true",
                          help="Verify native secondary fill and viewer isolation in the iPhone player.")
    scenario.add_argument("--iphone-secondary-spacing", action="store_true",
                          help="Verify the native secondary Vertical Offset and its rendered iPhone spacing.")
    scenario.add_argument("--iphone-secondary-size", action="store_true",
                          help="Verify native relative secondary text size and viewer isolation in the iPhone player.")
    scenario.add_argument("--iphone-live-primary-captions", action="store_true",
                          help="Verify live primary text size and vertical offset on the exact paused stock iPhone edition.")
    scenario.add_argument("--iphone-caption-edges", action="store_true",
                          help="Verify native outline and shadow on authorized iPhone Jellyfin text captions.")
    scenario.add_argument("--iphone-caption-size", action="store_true",
                          help="Measure the real viewport-scaled glyphs from the stock iPhone SRT size controls.")
    scenario.add_argument("--iphone-caption-position", action="store_true",
                          help="Verify picture-relative text position through actual stock iPhone subtitle playback.")
    scenario.add_argument("--iphone-caption-background", action="store_true",
                          help="Verify named backgrounds on real stock iPhone SRT captions for two viewers.")
    scenario.add_argument("--iphone-caption-fill", action="store_true",
                          help="Verify native caption fill profiles on exact stock iPhone SRT playback.")
    scenario.add_argument("--iphone-player-speed", choices=("standard", "larger"),
                          help="Verify viewer-scoped native iPhone Speed visibility and real source-clock rates.")
    scenario.add_argument("--iphone-player-favorite", choices=("toggle", "refused", "stale", "accepted-close"),
                          help="Verify the exact active iPhone Movie Favorite with independent stock viewer state.")
    scenario.add_argument("--iphone-player-cast", choices=("select", "unavailable"),
                          help="Verify exact native iPhone Movie credits and same-session Person navigation.")
    scenario.add_argument("--iphone-landscape-lock", choices=("portrait", "landscape"),
                          help="Verify actual iPhone player lock, unlock, and return from the originating orientation.")
    scenario.add_argument("--iphone-player-quality", action="store_true",
                          help="Verify viewer-scoped iPhone Quality with the real capped Jellyfin route.")
    scenario.add_argument("--iphone-player-info", choices=("standard", "larger"),
                          help="Verify viewer-scoped native iPhone Playback Information and exact source playback.")
    scenario.add_argument("--iphone-controls-lock", choices=("standard", "larger"),
                          help="Verify the stock iPhone unlock target at the current or larger system text size.")
    scenario.add_argument("--tv-preplay-pgs", action="store_true",
                          help="Verify a selected edition's native pre-play PGS, independent audio and Off.")
    scenario.add_argument("--tv-player-cast", choices=("cancel", "select", "refused", "detached"),
                          help="Verify native Cast & Crew, focused duplicate credits and the exact authorized person handoff.")
    scenario.add_argument("--tv-player-favorite", choices=("toggle", "hidden", "settings", "refused", "stale"),
                          help="Verify stock title Favorite in Apple TV Playback Options for the exact viewer and edition.")
    scenario.add_argument("--tv-player-quality", choices=("hidden", "restored", "configured-hidden"),
                          help="Verify native Apple TV playback Quality visibility and the exact elected quality route.")
    scenario.add_argument("--quality-stop", choices=("held", "refused"),
                          help="Exercise a quality replan holding or refusing the original exact Stop.")
    scenario.add_argument("--iphone-inline-preview", action="store_true",
                          help="Verify iPhone SwiftUI timeline previews from the selected edition before touch release.")
    scenario.add_argument("--iphone-scrub-pause", choices=("on", "off", "paused", "disabled", "unavailable", "lifecycle"),
                          help="Check the actual iPhone source frames during a held Timeline gesture.")
    scenario.add_argument("--iphone-inline-fullscreen", choices=("on", "off"),
                          help="Verify the wide iPhone preview cover under native playback controls.")
    scenario.add_argument("--iphone-inline-filmstrip", choices=("on", "off"),
                          help="Verify neighboring authenticated iPhone preview tiles and Pause While Scrubbing.")
    scenario.add_argument("--iphone-preview-size", choices=("single", "filmstrip"),
                          help="Measure two real iPhone compact preview sizes and verify viewer persistence.")
    scenario.add_argument("--iphone-preview-placement", choices=("single", "filmstrip", "trailing"),
                          help="Verify iPhone compact Distance From Seekbar and Follow Scrub Position.")
    scenario.add_argument("--seek-preview", action="store_true",
                          help="Exercise staged backward Trickplay and source-time commit for the selected edition.")
    scenario.add_argument("--seek-filmstrip", action="store_true",
                          help="Exercise the Apple TV Filmstrip setting and adjacent exact-edition previews.")
    scenario.add_argument("--seek-fullscreen", action="store_true",
                          help="Verify a staged, letterboxed Full Screen preview behind the Apple TV Timeline.")
    scenario.add_argument("--preview-size", choices=("single", "filmstrip"),
                          help="Measure the Apple TV compact preview for a newly authenticated Jellyfin viewer.")
    scenario.add_argument("--preview-distance", choices=("single", "filmstrip"),
                          help="Measure the vertical placement of an Apple TV compact preview.")
    parser.add_argument("--preview-size-percent", type=int, choices=(30, 80), default=80)
    scenario.add_argument("--preview-follow", choices=("single", "filmstrip"),
                          help="Verify whether the Apple TV compact preview follows the staged source position.")
    parser.add_argument("--preview-follow-position", choices=("on", "off"), default="on")
    parser.add_argument("--preview-distance-percent", type=int, choices=(0, 80), default=80)
    scenario.add_argument("--seek-preview-disabled", action="store_true",
                          help="Verify staging and seeking with Disabled Trick Play, then re-enable Single Thumbnail.")
    scenario.add_argument("--scrub-pause", choices=("on", "off", "paused", "disabled"),
                          help="Measure active source frames and pause reports during the Apple TV Timeline.")
    parser.add_argument("--expect-tv-player-sheet-first-press-loss", action="store_true",
                        help="Check the known first-press loss after Timeline Back and verify native focus and Stop.")
    parser.add_argument("--plugin-build", type=Path, required=True, help="Output of the local Jellyfin EDL plugin build")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--iphone-pgs-delay", action="store_true", help="Check paused primary bitmap timing on iPhone.")
    arguments = parser.parse_args()
    if arguments.iphone_pgs_delay and not arguments.iphone_external_pgs:
        parser.error("--iphone-pgs-delay requires --iphone-external-pgs")
    if arguments.tv_player_quality == "restored" or arguments.iphone_player_quality:
        arguments.quality_stop = "held"
    quality_fixture = arguments.quality_stop or ("held" if arguments.tv_player_quality else None)
    if arguments.expect_tv_player_sheet_first_press_loss and arguments.tv_player_sheet not in {"timeline-paused", "timeline-moving"}:
        parser.error("--expect-tv-player-sheet-first-press-loss requires a Timeline player-sheet mode.")
    if not (arguments.plugin_build / "Jellyfin.Plugin.Edl.dll").is_file():
        parser.error("--plugin-build must point to a compiled local EDL plugin.")
    primary_colors = arguments.tv_player_sheet == "subtitles-colors-paused"
    secondary_appearance = arguments.tv_player_sheet in {
        "subtitles-secondary-colors-paused", "subtitles-secondary-size-paused", "subtitles-secondary-spacing-paused",
    }
    iphone_secondary_appearance = any((arguments.iphone_secondary_fill, arguments.iphone_secondary_size,
                                       arguments.iphone_secondary_spacing))
    iphone_caption = (arguments.iphone_caption_fill or arguments.iphone_caption_background
                      or arguments.iphone_caption_position or arguments.iphone_caption_size
                      or arguments.iphone_live_primary_captions or arguments.iphone_caption_edges or iphone_secondary_appearance)
    caption_peer = primary_colors or secondary_appearance or iphone_caption
    iphone_player_speed = bool(arguments.iphone_player_speed)
    iphone_player_info = bool(arguments.iphone_player_info)
    if iphone_player_info and arguments.mode == "encode":
        parser.error("iPhone Playback Information verification supports direct and remux modes.")
    iphone_player_buttons = iphone_player_speed or iphone_player_info or arguments.iphone_player_quality
    two_viewer_receipts = secondary_appearance or iphone_caption or iphone_player_buttons
    framing_relaunch = arguments.tv_player_sheet == "framing-relaunch-paused"
    framing = arguments.tv_player_sheet == "framing-paused" or framing_relaunch or bool(arguments.tv_player_zoom)
    stable_primary_text = ((framing and not arguments.tv_player_zoom) or caption_peer or iphone_player_speed
                           or (iphone_player_info and arguments.mode == "direct")
                           or arguments.tv_player_sheet in {"subtitles-size-paused", "subtitles-offset-paused"})
    secondary_timing = (arguments.tv_player_sheet == "subtitles-secondary-timing-paused"
                        or arguments.iphone_secondary_timing)
    primary_text = stable_primary_text or secondary_timing or arguments.tv_player_sheet == "subtitles-delay-paused"
    iphone_preplay_pgs = arguments.iphone_preplay_pgs
    preplay_pgs = arguments.tv_preplay_pgs or iphone_preplay_pgs
    iphone_pgs = arguments.iphone_external_pgs or iphone_preplay_pgs
    external_pgs = arguments.tv_player_sheet == "subtitles-pgs-paused" or preplay_pgs or iphone_pgs
    player_sheet = (bool(arguments.tv_player_sheet) or preplay_pgs or iphone_pgs or iphone_caption
                    or arguments.iphone_secondary_timing or iphone_player_speed
                    or (iphone_player_info and arguments.mode == "direct"))
    iphone_size = arguments.iphone_preview_size
    iphone_placement = arguments.iphone_preview_placement
    iphone_compact = iphone_size or iphone_placement
    iphone_scrub = (arguments.iphone_scrub_pause or arguments.iphone_inline_filmstrip
                    or arguments.iphone_inline_fullscreen or ("on" if iphone_compact else ""))
    iphone_inline = arguments.iphone_inline_preview or bool(iphone_scrub)
    phone_filmstrip = bool(arguments.iphone_inline_filmstrip or iphone_compact)
    phone_fullscreen = bool(arguments.iphone_inline_fullscreen)
    fullscreen = arguments.seek_fullscreen or phone_fullscreen
    compact_mode = arguments.preview_size or arguments.preview_distance or arguments.preview_follow
    seek_preview = any((arguments.seek_preview, arguments.seek_filmstrip, arguments.seek_fullscreen, compact_mode,
                        arguments.seek_preview_disabled, arguments.scrub_pause, iphone_inline))
    filmstrip = arguments.seek_filmstrip or compact_mode == "filmstrip" or phone_filmstrip
    has_player_cast = bool(arguments.tv_player_cast or arguments.iphone_player_cast)
    player_favorite = arguments.tv_player_favorite or arguments.iphone_player_favorite
    chapter_fixture = (has_player_cast or player_favorite or arguments.tv_clickpad_policy or arguments.tv_player_speed or arguments.tv_player_zoom
                       or arguments.tv_player_quality
                       or (arguments.tv_player_info and arguments.mode == "direct"))
    standalone_steps = "chapters" if chapter_fixture else arguments.tv_standalone_steps
    requires_direct = any((arguments.quality_stop, player_sheet, seek_preview, arguments.iphone_pip,
                           arguments.iphone_controls_lock, arguments.iphone_landscape_lock, standalone_steps))
    if requires_direct and arguments.mode != "direct":
        parser.error("This workflow starts with the exact eligible Direct Play edition.")
    if arguments.result_bundle.exists():
        parser.error("--result-bundle must point to a new test result.")

    with TemporaryDirectory(prefix="moonfin-tv-playback-info-") as temporary:
        root = Path(temporary)
        preview_edl = PREVIEW_EDL
        if iphone_scrub:
            preview_edl = IPHONE_SCRUB_EDL
        elif arguments.iphone_inline_preview:
            preview_edl = IPHONE_PREVIEW_EDL
        arrange_media(root / "media", arguments.mode, quality_fixture, seek_preview,
                      bool(arguments.scrub_pause or iphone_scrub), fullscreen, preview_edl,
                      phone_motion=bool(iphone_scrub), phone_filmstrip=phone_filmstrip,
                      player_sheet=player_sheet or bool(arguments.iphone_pip or arguments.iphone_controls_lock),
                      primary_text=primary_text, stable_primary_text=stable_primary_text, external_pgs=external_pgs,
                      preplay_pgs=preplay_pgs, iphone_pgs=iphone_pgs,
                      framing=framing or bool(arguments.iphone_landscape_lock), secondary_timing=secondary_timing,
                      standalone_steps=standalone_steps, solid_clickpad=bool(arguments.tv_clickpad_policy),
                      portrait_caption_background=arguments.iphone_caption_background or arguments.iphone_caption_edges,
                      size_sample=(arguments.iphone_caption_size or arguments.iphone_live_primary_captions
                                   or arguments.iphone_caption_edges),
                      secondary_size_sample=iphone_secondary_appearance,
                      player_cast=has_player_cast, orientation_bars=bool(arguments.iphone_landscape_lock),
                      favorite_alternate=bool(arguments.iphone_player_favorite))
        if arguments.iphone_player_favorite:
            # Separate stock Movie identity with the same title, in addition to the playing title's two versions.
            duplicate = root / "media" / f"{TITLE} (2024)"
            duplicate.mkdir()
            stem = duplicate / duplicate.name
            write_movie(stem.with_suffix(".mp4"), "libx264", "320x180", duration=8, color="green")
            stem.with_suffix(".nfo").write_text(f"<movie><title>{TITLE}</title><year>2024</year></movie>\n")
        expected_external_pgs = None
        if external_pgs:
            selected, = (root / "media").glob(f"**/*{SELECTED_CUT}.spa.sup")
            expected_external_pgs = selected.read_bytes()
        shutil.copytree(arguments.plugin_build, root / "config/plugins/Edl")
        (root / "cache").mkdir()
        labels = ["--label", "org.moonfin.fixture=iphone-caption-edges"] if arguments.iphone_caption_edges else []
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096", *labels,
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            port = subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            address = "http://" + port
            (password, viewer, library, item, source, cut, second_password, second_viewer_id,
             delay_tracks, standalone_metadata) = arrange_viewer(
                address, arguments.mode, quality_fixture, seek_preview, filmstrip,
                fullscreen, preview_edl, phone_filmstrip,
                second_viewer=bool(iphone_compact) or caption_peer or framing_relaunch
                or iphone_player_buttons or bool(player_favorite),
                player_sheet=player_sheet, primary_text=primary_text,
                expected_external_pgs=expected_external_pgs, preplay_pgs=preplay_pgs, iphone_pgs=iphone_pgs,
                framing=framing or bool(arguments.iphone_landscape_lock),
                standalone_steps=standalone_steps, player_cast=has_player_cast,
                favorite_alternate=bool(arguments.iphone_player_favorite))
            if arguments.preview_size:
                print(json.dumps({"compactPreviewFixture": {"viewer": viewer, "mode": arguments.preview_size,
                                                            "percent": arguments.preview_size_percent}}), flush=True)
            if arguments.preview_distance:
                print(json.dumps({"compactPreviewDistanceFixture": {"viewer": viewer, "mode": arguments.preview_distance,
                                                                    "percent": arguments.preview_distance_percent}}), flush=True)
            with ThreadingHTTPServer(("127.0.0.1", 0), DiagnosticRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = viewer
                relay.caption_viewers = {viewer, second_viewer_id} if two_viewer_receipts else set()
                relay.speed_samples = iphone_player_speed
                relay.caption_tokens = {}
                relay.fixture_item = item
                relay.player_cast = arguments.tv_player_cast
                relay.iphone_player_cast = arguments.iphone_player_cast
                relay.has_player_cast = has_player_cast
                relay.cast_intercepted = False
                cast_stock = standalone_metadata.get("cast", []) if has_player_cast else []
                relay.cast_ids = {credit["id"] for credit in cast_stock}
                relay.player_favorite = player_favorite
                relay.iphone_player_favorite = arguments.iphone_player_favorite
                relay.favorite_armed = False
                relay.favorite_hold_enabled = bool(arguments.tv_player_favorite)
                relay.favorite_held = False
                if relay.player_favorite:
                    def favorite_client(name, secret, expected_id):
                        client = DVR["Jellyfin"](address)
                        login = client.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": secret})
                        assert login["User"]["Id"] == expected_id and not login["User"]["Policy"]["IsAdministrator"]
                        client.authorization += ', Token="' + login["AccessToken"] + '"'
                        return client
                    primary = favorite_client(VIEWER, password, viewer)
                    peer = favorite_client(SECOND_VIEWER, second_password, second_viewer_id)
                    assert primary.request(f"/UserItems/{item}/UserData")["IsFavorite"] is False
                    peer.request(f"/UserFavoriteItems/{item}", "POST")
                    assert peer.request(f"/UserItems/{item}/UserData")["IsFavorite"] is True
                    relay.favorite_clients = primary, peer
                    if arguments.iphone_player_favorite:
                        query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "SearchTerm": TITLE})
                        for _ in range(30):
                            movies = primary.request(f"/Users/{viewer}/Items?{query}")["Items"]
                            duplicates = [movie["Id"] for movie in movies if movie["Name"] == TITLE
                                          and movie["Id"] != item and movie.get("ProductionYear") == 2024]
                            if len(duplicates) == 1:
                                break
                            sleep(1)
                        else:
                            raise RuntimeError("Stock Jellyfin did not expose the independent same-name Movie.")
                        relay.favorite_duplicate, = duplicates
                        duplicate_endpoint = f"/UserItems/{relay.favorite_duplicate}/UserData"
                        primary.request(f"/UserFavoriteItems/{relay.favorite_duplicate}", "POST")
                        assert primary.request(duplicate_endpoint)["IsFavorite"] is True
                        assert peer.request(duplicate_endpoint)["IsFavorite"] is False
                relay.recognizes_subtitle_reads = primary_text or external_pgs
                relay.quality_stop = arguments.quality_stop
                relay.iphone_preplay_pgs = iphone_preplay_pgs
                relay.iphone_controls_lock = arguments.iphone_controls_lock
                relay.intercepted_stop = False
                relay.inline_capture = root / "iphone-held-preview.png" if arguments.iphone_inline_preview else None
                relay.inline_scrub = iphone_scrub
                relay.inline_size = iphone_compact
                relay.inline_scrub_capture = root
                relay.inline_device = arguments.device
                relay.capture_thread = None
                relay.released = Event()
                relay.lock = Lock()
                relay.tokens = set()
                relay.receipt = {"events": []}
                if has_player_cast:
                    relay.receipt["castEvents"] = []
                    relay.receipt["cast"] = cast_stock
                if relay.iphone_player_cast:
                    relay.receipt["castTitleReads"] = []
                    relay.receipt["castAppearanceReads"] = []
                if relay.player_favorite:
                    relay.receipt["favoriteEvents"] = []
                if standalone_metadata:
                    relay.receipt["standalone"] = standalone_metadata
                if arguments.iphone_controls_lock:
                    relay.receipt["contentSizes"] = []
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                env = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": VIEWER,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED": library,
                    "TEST_RUNNER_MOONFIN_TV_PLAYBACK_INFO_ITEM": item,
                    "TEST_RUNNER_MOONFIN_TV_PLAYBACK_INFO_SOURCE": source,
                    "TEST_RUNNER_MOONFIN_TV_PLAYBACK_INFO_CUT": cut,
                    "TEST_RUNNER_MOONFIN_TV_PLAYBACK_INFO_MODE": arguments.mode,
                    "TEST_RUNNER_MOONFIN_IPHONE_PLAYER_FAVORITE": arguments.iphone_player_favorite or "",
                    "TEST_RUNNER_MOONFIN_IPHONE_FAVORITE_SAME_NAME": getattr(relay, "favorite_duplicate", ""),
                    "TEST_RUNNER_MOONFIN_IPHONE_PLAYER_CAST": arguments.iphone_player_cast or "",
                    "TEST_RUNNER_MOONFIN_TV_PLAYER_SHEET": arguments.tv_player_sheet or "",
                    "TEST_RUNNER_MOONFIN_TV_STANDALONE_STEPS": (f"cast-{arguments.tv_player_cast}" if arguments.tv_player_cast
                                                            else f"favorite-{arguments.tv_player_favorite}" if arguments.tv_player_favorite
                                                            else f"zoom-{arguments.tv_player_zoom}" if arguments.tv_player_zoom
                                                            else f"info-{arguments.tv_player_info}" if arguments.tv_player_info
                                                            else f"speed-{arguments.tv_player_speed}" if arguments.tv_player_speed
                                                            else arguments.tv_clickpad_policy or arguments.tv_standalone_steps or ""),
                    "TEST_RUNNER_MOONFIN_TV_CAPTION_PRIMARY_NAME": VIEWER if caption_peer else "",
                    "TEST_RUNNER_MOONFIN_TV_CAPTION_PRIMARY_ID": viewer if two_viewer_receipts else "",
                    "TEST_RUNNER_MOONFIN_TV_CAPTION_PEER_NAME": SECOND_VIEWER if caption_peer or iphone_player_buttons else "",
                    "TEST_RUNNER_MOONFIN_TV_CAPTION_PEER_ID": second_viewer_id if caption_peer or iphone_player_buttons else "",
                    "TEST_RUNNER_MOONFIN_TV_CAPTION_PEER_PASSWORD": second_password if caption_peer or iphone_player_buttons else "",
                    "TEST_RUNNER_MOONFIN_TV_PLAYBACK_INFO_PEER_NAME": SECOND_VIEWER if framing_relaunch else "",
                    "TEST_RUNNER_MOONFIN_TV_PLAYBACK_INFO_PEER_ID": second_viewer_id if framing_relaunch else "",
                    "TEST_RUNNER_MOONFIN_TV_PLAYBACK_INFO_PEER_PASSWORD": second_password if framing_relaunch else "",
                    "TEST_RUNNER_MOONFIN_TV_PRIMARY_TEXT_TRACKS": json.dumps(delay_tracks),
                    "TEST_RUNNER_MOONFIN_IPHONE_EXTERNAL_PGS": json.dumps({**delay_tracks, "firstCue": 15.5}) if arguments.iphone_external_pgs else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_PREPLAY_PGS": json.dumps(delay_tracks) if iphone_preplay_pgs else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_SECONDARY_TIMING": json.dumps(delay_tracks) if arguments.iphone_secondary_timing else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_SECONDARY_FILL": "1" if arguments.iphone_secondary_fill else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_SECONDARY_SPACING": "1" if arguments.iphone_secondary_spacing else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_SECONDARY_SIZE": "1" if arguments.iphone_secondary_size else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_LIVE_PRIMARY_CAPTIONS": "1" if arguments.iphone_live_primary_captions else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_CAPTION_EDGES": "1" if arguments.iphone_caption_edges else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_CAPTION_SIZE": "1" if arguments.iphone_caption_size else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_CAPTION_POSITION": "1" if arguments.iphone_caption_position else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_CAPTION_BACKGROUND": "1" if arguments.iphone_caption_background else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_CAPTION_FILL": "1" if arguments.iphone_caption_fill else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_PIP": arguments.iphone_pip or "",
                    "TEST_RUNNER_MOONFIN_IPHONE_LANDSCAPE_LOCK": arguments.iphone_landscape_lock or "",
                    "TEST_RUNNER_MOONFIN_IPHONE_PLAYER_QUALITY": "1" if arguments.iphone_player_quality else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_PLAYER_INFO": arguments.iphone_player_info or "",
                    "TEST_RUNNER_MOONFIN_IPHONE_PLAYER_SPEED": arguments.iphone_player_speed or "",
                    "TEST_RUNNER_MOONFIN_IPHONE_CONTROLS_LOCK": arguments.iphone_controls_lock or "",
                    "TEST_RUNNER_MOONFIN_TV_EXTERNAL_PGS_TRACKS": json.dumps(delay_tracks) if external_pgs else "",
                    "TEST_RUNNER_MOONFIN_TV_PREPLAY_PGS": "1" if preplay_pgs else "",
                    "TEST_RUNNER_MOONFIN_TV_PLAYER_SHEET_EXPECT_FIRST_PRESS_LOSS": "1" if arguments.expect_tv_player_sheet_first_press_loss else "",
                    "TEST_RUNNER_MOONFIN_TV_QUALITY_STOP": arguments.quality_stop or "",
                    "TEST_RUNNER_MOONFIN_TV_PLAYER_QUALITY": arguments.tv_player_quality or "",
                    "TEST_RUNNER_MOONFIN_IPHONE_PREVIEW_SIZE": iphone_size or "",
                    "TEST_RUNNER_MOONFIN_IPHONE_PREVIEW_PLACEMENT": iphone_placement or "",
                    "TEST_RUNNER_MOONFIN_IPHONE_PREVIEW_SIZE_USER": SECOND_VIEWER if iphone_compact else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_PREVIEW_SIZE_PASSWORD": second_password,
                    "TEST_RUNNER_MOONFIN_IPHONE_INLINE_PREVIEW": "1" if iphone_inline else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_SCRUB_PAUSE": iphone_scrub or "",
                    "TEST_RUNNER_MOONFIN_IPHONE_INLINE_FILMSTRIP": "1" if phone_filmstrip else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_INLINE_FULLSCREEN": "1" if phone_fullscreen else "",
                    "TEST_RUNNER_MOONFIN_TV_SEEK_PREVIEW": "1" if seek_preview else "",
                    "TEST_RUNNER_MOONFIN_TV_SEEK_FILMSTRIP": "1" if filmstrip else "",
                    "TEST_RUNNER_MOONFIN_TV_PREVIEW_SIZE": str(arguments.preview_size_percent) if arguments.preview_size else "",
                    "TEST_RUNNER_MOONFIN_TV_PREVIEW_DISTANCE": str(arguments.preview_distance_percent) if arguments.preview_distance else "",
                    "TEST_RUNNER_MOONFIN_TV_PREVIEW_FOLLOW": arguments.preview_follow_position if arguments.preview_follow else "",
                    "TEST_RUNNER_MOONFIN_TV_SEEK_FULLSCREEN": "1" if arguments.seek_fullscreen else "",
                    "TEST_RUNNER_MOONFIN_TV_SEEK_PREVIEW_DISABLED": "1" if arguments.seek_preview_disabled else "",
                    "TEST_RUNNER_MOONFIN_TV_SCRUB_PAUSE": arguments.scrub_pause or "",
                })
                scheme = "MoonfinNative" if iphone_inline or iphone_pgs or arguments.iphone_pip or arguments.iphone_controls_lock or iphone_caption or arguments.iphone_secondary_timing or iphone_player_buttons or arguments.iphone_landscape_lock or arguments.iphone_player_cast or arguments.iphone_player_favorite else "MoonfinNativeTV"
                if arguments.iphone_player_favorite:
                    tests = [IPHONE_FAVORITE_TEST]
                elif arguments.iphone_player_cast:
                    tests = [IPHONE_MOVIE_CAST_TEST]
                elif arguments.iphone_landscape_lock:
                    tests = [IPHONE_LANDSCAPE_LOCK_TEST]
                elif arguments.iphone_player_quality:
                    tests = [IPHONE_PLAYER_QUALITY_TEST]
                elif iphone_player_info:
                    tests = [IPHONE_PLAYER_INFO_TEST]
                elif iphone_player_speed:
                    tests = [IPHONE_PLAYER_SPEED_TEST]
                elif arguments.iphone_secondary_timing:
                    tests = [IPHONE_SECONDARY_TIMING_TEST]
                elif arguments.iphone_secondary_fill:
                    tests = [IPHONE_SECONDARY_FILL_TEST]
                elif arguments.iphone_secondary_spacing:
                    tests = [IPHONE_SECONDARY_SPACING_TEST]
                elif arguments.iphone_secondary_size:
                    tests = [IPHONE_SECONDARY_SIZE_TEST]
                elif arguments.iphone_live_primary_captions:
                    tests = [IPHONE_LIVE_PRIMARY_CAPTION_PROFILE_TEST, IPHONE_LIVE_PRIMARY_CAPTION_TEST]
                elif arguments.iphone_caption_edges:
                    tests = [IPHONE_CAPTION_EDGES_PROFILE_TEST, IPHONE_CAPTION_EDGES_TEST]
                elif arguments.iphone_caption_size:
                    tests = [IPHONE_CAPTION_SIZE_TEST]
                elif arguments.iphone_caption_position:
                    tests = [IPHONE_CAPTION_POSITION_TEST]
                elif arguments.iphone_caption_background:
                    tests = [IPHONE_CAPTION_BACKGROUND_TEST]
                elif arguments.iphone_caption_fill:
                    tests = [IPHONE_CAPTION_FILL_TEST]
                elif arguments.iphone_controls_lock:
                    tests = [IPHONE_CONTROLS_LOCK_TEST]
                elif arguments.iphone_pip:
                    tests = [IPHONE_PIP_TEST]
                elif arguments.iphone_scrub_pause == "lifecycle":
                    env.update({
                        "TEST_RUNNER_MOONFIN_LIVE_JELLYFIN_URL": env["TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL"],
                        "TEST_RUNNER_MOONFIN_LIVE_JELLYFIN_USER": VIEWER,
                        "TEST_RUNNER_MOONFIN_LIVE_JELLYFIN_PASSWORD": password,
                    })
                    tests = [IPHONE_SCRUB_LIFECYCLE_TEST]
                elif iphone_placement:
                    tests = [IPHONE_PLACEMENT_TEST]
                elif iphone_size:
                    tests = [IPHONE_SIZE_TEST]
                elif iphone_inline:
                    tests = [IPHONE_PREVIEW_TEST]
                elif iphone_preplay_pgs:
                    tests = [IPHONE_PREPLAY_PGS_TEST]
                elif iphone_pgs:
                    tests = [IPHONE_PGS_DELAY_TEST if arguments.iphone_pgs_delay else IPHONE_PGS_TEST]
                elif arguments.tv_player_sheet:
                    tests = [LIBRARY["TV_LIBRARY_CARD_PLAY_SEED"], PLAYER_SHEET_TEST]
                elif arguments.tv_player_cast:
                    tests = [LIBRARY["TV_LIBRARY_CARD_PLAY_SEED"], CAST_TEST]
                elif arguments.tv_player_favorite:
                    tests = [LIBRARY["TV_LIBRARY_CARD_PLAY_SEED"], PLAYER_FAVORITE_TEST]
                elif arguments.tv_player_quality:
                    tests = [LIBRARY["TV_LIBRARY_CARD_PLAY_SEED"], QUALITY_TEST]
                elif arguments.tv_player_info:
                    tests = [LIBRARY["TV_LIBRARY_CARD_PLAY_SEED"], PLAYER_INFO_BUTTON_TEST]
                elif arguments.tv_player_zoom:
                    tests = [LIBRARY["TV_LIBRARY_CARD_PLAY_SEED"], PLAYER_ZOOM_BUTTON_TEST]
                elif arguments.tv_player_speed:
                    tests = [LIBRARY["TV_LIBRARY_CARD_PLAY_SEED"], PLAYER_BUTTONS_TEST]
                elif arguments.tv_clickpad_policy:
                    tests = [LIBRARY["TV_LIBRARY_CARD_PLAY_SEED"], CLICKPAD_TEST]
                elif arguments.tv_standalone_steps:
                    tests = [LIBRARY["TV_LIBRARY_CARD_PLAY_SEED"], STANDALONE_STEPS_TEST]
                elif preplay_pgs:
                    tests = [LIBRARY["TV_LIBRARY_CARD_PLAY_SEED"], PREPLAY_PGS_TEST]
                else:
                    tests = [LIBRARY["TV_LIBRARY_CARD_PLAY_SEED"],
                             QUALITY_TEST if arguments.quality_stop else PREVIEW_TEST if seek_preview else TEST]
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", scheme, "-destination", f"id={arguments.device}",
                        "-derivedDataPath", str(arguments.derived_data), "-resultBundlePath", str(arguments.result_bundle),
                        "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", *("-only-testing:" + test for test in tests),
                    ], env=env, check=True)
                    result = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(arguments.result_bundle),
                    ]))
                    assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (len(tests), 0, 0)
                finally:
                    relay.released.set()
                    relay.shutdown()
                    thread.join()
                    if relay.capture_thread:
                        relay.capture_thread.join()
                    print(json.dumps(relay.receipt, sort_keys=True), flush=True)
                    encoder_limits = set() if arguments.iphone_player_quality else None
                    codecs = video_processing(root / "config", encoder_limits)
                    print(json.dumps({"stockHLSVideoProcessing": codecs}), flush=True)
                    if encoder_limits is not None:
                        print(json.dumps({"stockHLSEncoderBitrateLimits": sorted(encoder_limits)}), flush=True)
            if arguments.mode == "remux" and "copy" not in codecs:
                raise RuntimeError("Stock Jellyfin did not verify video stream copy for the HLS fixture.")
            if (arguments.mode == "encode" or arguments.quality_stop == "held") and not any(codec != "copy" for codec in codecs):
                raise RuntimeError("Stock Jellyfin did not verify video encoding for the HLS fixture.")
            if encoder_limits is not None and not (encoder_limits and all(0 < cap <= 2_000_000 for cap in encoder_limits)):
                raise RuntimeError("Stock Jellyfin did not encode video under the elected 2 Mbps limit.")
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
