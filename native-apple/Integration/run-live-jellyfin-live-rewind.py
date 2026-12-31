#!/usr/bin/env python3
"""Verify native rewind, playback information and quality for a stock Jellyfin tuner."""

import argparse
from contextlib import ExitStack, closing
from datetime import datetime, timedelta, timezone
from http.client import HTTPConnection
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import subprocess
import tempfile
from threading import Event, Lock, Thread
from time import monotonic
from urllib.parse import parse_qs, urlencode, urljoin, urlsplit
import xml.etree.ElementTree as ET


NATIVE = Path(__file__).resolve().parents[1]
FIXTURE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-active-recording.py"))
DVR = FIXTURE["DVR"]
docker = FIXTURE["docker"]
TEST = "MoonfinNativeTests/LiveHLSRewindTests/testStockJellyfinGrowsASeekWindowOnTheSameTunerAndReturnsToLiveFromPause"

TV_SEED = "MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVJellyfinLiveRewindAccount"
TV_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
           "testSiriRemoteRewindsTheRetainedStockJellyfinChannelAndReturnsToLive")
TV_RECOVERY_TESTS = {
    "transient": ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
                  "testSiriRemoteKeepsTheStockLiveDelayAfterATransientInterruption"),
    "retry": ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
              "testSiriRemoteRetriesOnlyTheInterruptedStockJellyfinChannel"),
    "retry-after-retune": ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
                          "testSiriRemoteNamesTheRetunedStockJellyfinChannelWhenItFails"),
}
IPHONE_RECOVERY_TESTS = {
    "auto-retune": ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
                    "testStockJellyfinIPhoneAutomaticallyRetunesOnlyAfterExactTunerRetirement"),
    "transient": ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
                  "testStockJellyfinIPhoneLiveKeepsRewindAfterOnePlaylistFailure"),
    "retry": ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
              "testStockJellyfinIPhoneLiveRetriesOnlyTheNamedChannel"),
    "retry-after-retune": ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
                          "testStockJellyfinIPhoneLiveRetriesOnlyTheRetunedNamedChannel"),
}
IPHONE_PORTRAIT_TEST = ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
                        "testStockJellyfinIPhoneLivePortraitControlsStayReachable")
IPHONE_ON_NOW_TEST = ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
                      "testStockJellyfinIPhoneLiveOnNowTracksProgrammeRolloverAndRetune")
TV_INFO_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
                "testSiriRemoteOpensStockJellyfinLivePlaybackInformationWithoutRetuning")
TV_INFO_RETUNE_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
                       "testSiriRemoteKeepsStockJellyfinLivePlaybackInformationScopedThroughRetunes")
IPHONE_INFO_TEST = ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
                    "testStockJellyfinIPhoneLivePlaybackInfoTracksOnlyTheTunedChannel")
TV_INFO_SOURCE_TEST = ("MoonfinNativeTVTests/PlaybackInformationTests/"
                       "testStockJellyfinLiveSourceShowsUnindexedAudioAndVideoAsSourceMetadata")
LIVE_INFO_CHANNEL_NUMBER = "7.2"
SECOND_INFO_NAME = "Weather DVR Channel"
SECOND_INFO_NUMBER = "18.5"
SECOND_INFO_PROGRAM = "Harbor Weather"
EMPTY_INFO_NAME = "Empty DVR Channel"
FUTURE_INFO_PROGRAM = "Midnight Broadcast"
ROLLOVER_PROGRAM = "Evening Harbor Review"
LATE_PROGRAM = "Night Current Bulletin"
TV_QUALITY_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
                   "testSiriRemoteChangesStockJellyfinLiveQualityWithoutLosingTheChannel")
IPHONE_QUALITY_TEST = ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
                       "testStockJellyfinIPhoneLiveQualityKeepsTheTunerAndPlaybackIntent")
LIBRARY = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))


def prepare_live_context_media(media):
    playlist = media / "tuner.m3u"
    with playlist.open("a") as output:
        output.write(f'#EXTINF:-1 tvg-id="weather" tvg-chno="{SECOND_INFO_NUMBER}" tvg-name="{SECOND_INFO_NAME}",{SECOND_INFO_NAME}\n'
                     'http://tuner:8080/weather.ts\n'
                     f'#EXTINF:-1 tvg-id="empty" tvg-name="{EMPTY_INFO_NAME}",{EMPTY_INFO_NAME}\n'
                     'http://tuner:8080/empty.ts\n')
    guide_file = media / "guide.xml"
    guide = ET.parse(guide_file)
    now = datetime.now(timezone.utc)
    for identifier, name, title, start in (
        ("weather", SECOND_INFO_NAME, SECOND_INFO_PROGRAM, now - timedelta(minutes=2)),
        ("empty", EMPTY_INFO_NAME, FUTURE_INFO_PROGRAM, now + timedelta(minutes=30)),
    ):
        channel = ET.SubElement(guide.getroot(), "channel", id=identifier)
        ET.SubElement(channel, "display-name").text = name
        airing = ET.SubElement(guide.getroot(), "programme", channel=identifier,
                                start=start.strftime("%Y%m%d%H%M%S %z"),
                                stop=(start + timedelta(minutes=14)).strftime("%Y%m%d%H%M%S %z"))
        ET.SubElement(airing, "title").text = title
    guide.write(guide_file, encoding="utf-8", xml_declaration=True)


def prepare_on_now_schedule(media):
    guide_file = media / "guide.xml"
    guide = ET.parse(guide_file)
    now = datetime.now(timezone.utc)
    first_end = (now + timedelta(seconds=100)).replace(microsecond=0)
    second_end = first_end + timedelta(seconds=35)
    airing, = [row for row in guide.getroot().iter("programme") if row.get("channel") == "fixture"]
    airing.set("stop", first_end.strftime("%Y%m%d%H%M%S %z"))
    for title, start, stop in ((ROLLOVER_PROGRAM, first_end, second_end),
                               (LATE_PROGRAM, second_end, now + timedelta(minutes=10))):
        row = ET.SubElement(guide.getroot(), "programme", channel="fixture",
                            start=start.strftime("%Y%m%d%H%M%S %z"),
                            stop=stop.strftime("%Y%m%d%H%M%S %z"))
        ET.SubElement(row, "title").text = title
    guide.write(guide_file, encoding="utf-8", xml_declaration=True)
    return {"rolloverAt": int(first_end.timestamp()), "lateAt": int(second_end.timestamp()),
            "rolloverProgramme": ROLLOVER_PROGRAM, "lateProgramme": LATE_PROGRAM}


def context_lineup_request(path, query):
    return (path.lower() == "/livetv/channels" and query.get("addcurrentprogram") == "true"
            and query.get("enableuserdata") == "false")


class RewindRelay(LIBRARY["LibraryRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        if self.server.playback_info and status == 200 and route.path.endswith("/PlaybackInfo"):
            for source in json.loads(body).get("MediaSources", []):
                streams = [{key: stream.get(key) for key in ("Type", "Index", "Codec", "Width", "Height", "Channels")}
                           for stream in source.get("MediaStreams", [])]
                metadata = {"id": source.get("Id"), "tuner": source.get("LiveStreamId"),
                            "container": source.get("Container"), "infinite": source.get("IsInfiniteStream"),
                            "streams": streams}
                with self.server.lock:
                    if metadata not in self.server.receipt["sources"]:
                        self.server.receipt["sources"].append(metadata)
        if status == 200 and route.path.endswith(".m3u8"):
            lines = body.decode().splitlines()
            duration = sum(float(line.split(":", 1)[1].split(",", 1)[0])
                           for line in lines if line.startswith("#EXTINF:"))
            with self.server.lock:
                if self.server.playback_info and route.path.endswith("/master.m3u8"):
                    query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
                    fields = {"videocodec", "audiocodec", "allowvideostreamcopy", "allowaudiostreamcopy",
                              "mediasourceid", "playsessionid"}
                    request = {key: value for key, value in query.items() if key in fields}
                    if request not in self.server.receipt["requests"]:
                        self.server.receipt["requests"].append(request)
                if duration > 0 and "#EXT-X-ENDLIST" not in lines:
                    self.server.receipt["sawShortWindow"] |= duration < 60
                    self.server.receipt["windowSeconds"] = max(duration, self.server.receipt["windowSeconds"])
        return super().reply(status, body, content_type, headers)

    def observe_response(self, path, query, body, status):
        if self.server.playback_info and self.command == "GET" and context_lineup_request(path, query):
            authorization = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            with self.server.lock:
                self.server.receipt.setdefault("contextReads", []).append({
                    "status": status, "viewer": query.get("userid"),
                    "authorized": bool(authorization and authorization[1] in self.server.tokens),
                })
        if (self.server.playback_info and self.command in {"POST", "DELETE"}
                and path.lower().startswith(("/livetv/timers", "/livetv/seriestimers"))):
            with self.server.lock:
                self.server.receipt["recordingWrites"] += 1
        phases = {"/Sessions/Playing": "start", "/Sessions/Playing/Progress": "progress",
                  "/Sessions/Playing/Stopped": "stop", "/LiveStreams/Close": "close"}
        phase = phases.get(path)
        if phase is None:
            return
        report = json.loads(body) if body else {}
        authorization = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            self.server.receipt["events"].append({
                "phase": phase, "status": status, "item": report.get("ItemId"),
                "session": report.get("PlaySessionId"), "source": report.get("MediaSourceId"),
                "canSeek": report.get("CanSeek"), "method": report.get("PlayMethod"),
                "tuner": report.get("LiveStreamId", query.get("livestreamid")),
                "ticks": report.get("PositionTicks"), "paused": report.get("IsPaused"),
                "authorized": authorization is not None and authorization[1] in self.server.tokens,
            })

    do_DELETE = LIBRARY["LibraryRelay"].exchange


class RecoveryRelay(RewindRelay):
    def authorized(self, query):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return (token is not None and token[1] in self.server.tokens) or query.get("api_key") in self.server.tokens

    def live_media_path(self, path):
        parts = path.lower().split("/")
        return (len(parts) >= 4 and parts[1] == "videos"
                and parts[2].replace("-", "") == self.server.channel_id.lower().replace("-", "")
                and parts[-1].endswith((".m3u8", ".ts", ".m4s", ".mp4")))

    def media_scope(self, path, query):
        scope = (query.get("playsessionid"), query.get("mediasourceid"), query.get("livestreamid"))
        if all(scope):
            return scope
        learned = self.server.live_media.get(path)
        if learned and all(value is None or value == expected for value, expected in zip(scope, learned)):
            return learned
        return None

    def trace_recovery(self, phase, status, scope=None):
        session, source, tuner = scope or (None, None, None)
        self.server.receipt["recovery"].append({
            "phase": phase, "status": status, "session": session, "source": source, "tuner": tuner,
            "item": self.server.channel_id, "seconds": round(monotonic() - self.server.recovery_clock, 3),
        })

    def do_POST(self):
        path = urlsplit(self.path).path
        if path not in {"/fixture/interrupt-live", "/fixture/restore-live"}:
            return self.exchange()
        server = self.server
        if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
            return self.reply(404)
        with server.lock:
            if path == "/fixture/interrupt-live":
                events = server.receipt["events"]
                if server.live_recovery == "auto-retune":
                    events = reversed(events)
                original = next((event for event in events if event["phase"] == "start"
                                 and event["item"] == server.channel_id and event["authorized"]
                                 and 200 <= event["status"] < 300), None)
                if original is None or server.live_interruption is not None:
                    return self.reply(409)
                scope = (original["session"], original["source"], original["tuner"])
                if not all(scope) or scope not in server.live_media.values():
                    return self.reply(409)
                server.live_interruption = scope
                self.trace_recovery("interrupt", 204, scope)
            else:
                if server.live_interruption is None:
                    return self.reply(409)
                self.trace_recovery("restore", 204, server.live_interruption)
                server.live_interruption = None
        return self.reply(204)

    def catalog_rejection(self, path, query):
        if self.command not in {"GET", "HEAD"} or not self.live_media_path(path) or not self.authorized(query):
            return None
        server = self.server
        with server.lock:
            scope = self.media_scope(path, query)
            if scope is None or scope != server.live_interruption:
                return None
            if server.live_recovery == "transient":
                if self.command != "GET" or not path.endswith(".m3u8") or server.refused_playlist:
                    return None
                server.refused_playlist = True
            status = 503 if server.live_recovery == "transient" else 410
            if not any(event["phase"] == "mediaFailure"
                       and (server.live_recovery != "auto-retune" or event["session"] == scope[0])
                       for event in server.receipt["recovery"]):
                self.trace_recovery("mediaFailure", status, scope)
            return status

    def request_rejection(self, path, query, body):
        server = self.server
        if (server.live_recovery not in {"retry", "retry-after-retune"} or self.command != "POST" or not body
                or not self.authorized(query)
                or path.lower() != f"/items/{server.channel_id.lower()}/playbackinfo"
                or json.loads(body).get("UserId") != server.viewer_id):
            return None
        with server.lock:
            if server.live_interruption is not None:
                self.trace_recovery("refusedRecovery", 503)
                return 503
        return None

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
        server = self.server
        if (status == 200 and self.command == "POST" and self.authorized(query)
                and route.path.lower() == f"/items/{server.channel_id.lower()}/playbackinfo"):
            result = json.loads(body)
            sources = result.get("MediaSources", [])
            if len(sources) == 1:
                scope = (result.get("PlaySessionId"), sources[0].get("Id"), sources[0].get("LiveStreamId"))
                with server.lock:
                    self.trace_recovery("negotiate", status, scope)
        if status == 200 and self.live_media_path(route.path) and route.path.endswith(".m3u8") and self.authorized(query):
            with server.lock:
                scope = self.media_scope(route.path, query)
                if scope is not None:
                    server.live_media[route.path] = scope
                    for line in body.decode().splitlines():
                        if not line or line.startswith("#"):
                            continue
                        child = urlsplit(urljoin(route.path, line))
                        if child.netloc == "" and self.live_media_path(child.path):
                            server.live_media[child.path] = scope
                    restored = [event for event in server.receipt["recovery"] if event["phase"] == "restore"]
                    if (restored and server.live_interruption is None
                            and not any(event["phase"] == "mediaRestored" for event in server.receipt["recovery"])):
                        self.trace_recovery("mediaRestored", status, scope)
        return super().reply(status, body, content_type, headers)


class AutomaticRetuneRelay(RecoveryRelay):
    def do_POST(self):
        path = urlsplit(self.path).path
        control = path.removeprefix("/fixture/")
        if path == control or control not in {"arm-accepted", "arm-refused", "arm-cancelled",
                                                "release-stop", "release-close", "finish-retune"}:
            return super().do_POST()
        server = self.server
        if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
            return self.reply(404)
        with server.lock:
            if control.startswith("arm-"):
                server.retirement_outcome = control.removeprefix("arm-")
                server.live_interruption = None
                server.retirement_gates = {name: Event() for name in ("stop", "close")}
                server.retirement_observed.clear()
            elif control == "finish-retune":
                server.live_interruption = None
                server.retirement_outcome = None
            else:
                server.retirement_gates[control.removeprefix("release-")].set()
        return self.reply(204)

    def request_rejection(self, path, query, body):
        server = self.server
        if self.command != "POST" or not self.authorized(query):
            return None
        if path.lower() == f"/items/{server.channel_id.lower()}/playbackinfo" and body:
            payload = json.loads(body)
            if payload.get("UserId") == server.viewer_id and payload.get("AutoOpenLiveStream") is True:
                with server.lock:
                    self.trace_recovery("negotiateRequest", 0)
            return None
        with server.lock:
            scope = server.live_interruption
            outcome = server.retirement_outcome
            if not scope or not outcome:
                return None
            session, source, tuner = scope
            if path == "/Sessions/Playing/Stopped" and body:
                report = json.loads(body)
                if (report.get("ItemId"), report.get("PlaySessionId"), report.get("MediaSourceId"),
                    report.get("LiveStreamId")) != (server.channel_id, session, source, None):
                    return None
                phase = "stop"
            elif path == "/LiveStreams/Close" and query.get("livestreamid") == tuner:
                phase = "close"
            else:
                return None
            if phase in server.retirement_observed:
                return None
            server.retirement_observed.add(phase)
            self.trace_recovery(phase + "Pending", 0, scope)
            release = server.retirement_gates[phase]
        if outcome == "refused" and phase == "stop":
            self.observe_response(path, query, body, 503)
            return 503
        if not release.wait(timeout=13):
            self.observe_response(path, query, body, 504)
            return 504
        return None

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        server = self.server
        if not self.authorized(query) or self.command != "POST":
            return
        with server.lock:
            scope = server.live_interruption
            if not scope:
                return
            session, source, tuner = scope
            if path == "/Sessions/Playing/Stopped" and body:
                report = json.loads(body)
                if (report.get("ItemId"), report.get("PlaySessionId"), report.get("MediaSourceId"),
                    report.get("LiveStreamId")) == (server.channel_id, session, source, None):
                    self.trace_recovery("terminalStop", status, scope)
            elif path == "/LiveStreams/Close" and query.get("livestreamid") == tuner:
                self.trace_recovery("terminalClose", status, scope)


class QualityRelay(RewindRelay):
    @property
    def playback_path(self):
        return f"/Items/{self.server.channel_id}/PlaybackInfo"

    def authorized(self):
        authorization = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return authorization is not None and authorization[1] in self.server.tokens

    def catalog_rejection(self, path, query):
        parts = path.lower().split("/")
        if (self.server.quality == "refused" and self.command in {"GET", "HEAD"}
                and len(parts) == 4 and parts[1] == "videos" and parts[-1] == "master.m3u8"
                and parts[2].replace("-", "") == self.server.channel_id.lower().replace("-", "")
                and (self.authorized() or query.get("api_key") in self.server.tokens)):
            scope = (query.get("playsessionid"), query.get("mediasourceid"), query.get("livestreamid"))
            with self.server.lock:
                if self.server.capped_scope is not None and scope == self.server.capped_scope:
                    return 409
        return None

    def request_rejection(self, path, query, body):
        if (self.server.quality not in {"stop-refused", "stop-held-close", "stop-held-refused-close"}
                or path != "/Sessions/Playing/Stopped" or self.command != "POST"
                or not self.authorized() or not body):
            return None
        report = json.loads(body)
        with self.server.lock:
            original = next((row for row in self.server.receipt["events"] if row["phase"] == "start"), None)
            candidate = self.server.capped_scope
            if (self.server.stop_intercepted or not original or not candidate
                    or not any(row["session"] == candidate[0] and row["status"] == 200
                               for row in self.server.receipt["qualityManifests"])
                    or report.get("ItemId") != self.server.channel_id or report.get("PlaySessionId") != original["session"]
                    or report.get("MediaSourceId") != original["source"] or report.get("LiveStreamId") is not None):
                return None
            self.server.stop_intercepted = True
            self.server.receipt["events"].append(dict(original, phase="stopPending", ticks=report.get("PositionTicks"),
                                                      paused=report.get("IsPaused")))
        if self.server.quality.startswith("stop-held"):
            if not self.server.released.wait(timeout=45):
                self.observe_response(path, query, body, 504)
                return 504
            if self.server.quality == "stop-held-close":
                return None
        self.observe_response(path, query, body, 409)
        return 409

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if path == self.playback_path and self.command == "POST":
            plan = json.loads(body)
            event = {"phase": "prepare", "item": self.server.channel_id, "viewer": plan.get("UserId"),
                     "cap": plan.get("MaxStreamingBitrate"), "queryCap": query.get("maxstreamingbitrate"),
                     "profileCap": plan.get("DeviceProfile", {}).get("MaxStreamingBitrate"),
                     "videoCopy": plan.get("AllowVideoStreamCopy"), "openTuner": plan.get("AutoOpenLiveStream"),
                     "status": status, "authorized": self.authorized()}
        elif path == "/Videos/ActiveEncodings" and self.command == "DELETE":
            event = {"phase": "encoderStop", "session": query.get("playsessionid"),
                     "device": query.get("deviceid"), "status": status, "authorized": self.authorized()}
        else:
            return
        with self.server.lock:
            self.server.receipt["events"].append(event)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
        if route.path == self.playback_path and self.command == "POST":
            result = json.loads(body) if body and "json" in content_type else {}
            sources = [{"source": row.get("Id"), "tuner": row.get("LiveStreamId")}
                       for row in result.get("MediaSources", [])]
            with self.server.lock:
                if (status == 200 and query.get("maxstreamingbitrate") == "2000000" and self.authorized()
                        and len(sources) == 1 and all(sources[0].values()) and result.get("PlaySessionId")):
                    self.server.capped_scope = (result["PlaySessionId"], sources[0]["source"], sources[0]["tuner"])
                self.server.receipt["events"].append({
                    "phase": "candidate", "status": status, "item": self.server.channel_id,
                    "session": result.get("PlaySessionId"), "queryCap": query.get("maxstreamingbitrate"),
                    "error": result.get("ErrorCode"), "sources": sources, "authorized": self.authorized(),
                })
        if route.path.endswith("/master.m3u8"):
            variants = [line for line in body.decode().splitlines() if line.startswith("#EXT-X-STREAM-INF:")]
            output = {"session": query.get("playsessionid"), "source": query.get("mediasourceid"),
                      "tuner": query.get("livestreamid"), "videoBitrate": query.get("videobitrate"),
                      "allowVideoCopy": query.get("allowvideostreamcopy"), "status": status, "variants": variants,
                      "endpoint": route.path}
            with self.server.lock:
                if output not in self.server.receipt["qualityManifests"]:
                    self.server.receipt["qualityManifests"].append(output)
                    self.server.receipt["events"].append({
                        "phase": "manifest", "status": status, "session": output["session"], "source": output["source"],
                        "tuner": output["tuner"], "authorized": self.authorized() or query.get("api_key") in self.server.tokens,
                    })
        return super().reply(status, body, content_type, headers)


def high_bitrate_tuner_media(media):
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc2=s=640x360:r=25",
        "-f", "lavfi", "-i", "sine=frequency=400:sample_rate=48000", "-t", "180",
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-b:v", "3500k", "-minrate", "3500k",
        "-maxrate", "3500k", "-bufsize", "7000k", "-x264-params", "nal-hrd=cbr", "-g", "50",
        "-c:a", "aac", "-b:a", "64k", "-muxrate", "3800k", "-f", "mpegts", str(media / "channel.ts"),
    ], check=True)


class LiveInfoContextRelay(RewindRelay):
    def do_POST(self):
        action = urlsplit(self.path).path
        if action not in {"/fixture/refuse-context", "/fixture/hold-context", "/fixture/release-context"}:
            return self.exchange()
        if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
            return self.reply(404)
        with self.server.lock:
            if action == "/fixture/refuse-context":
                self.server.refuse_context = True
            elif action == "/fixture/hold-context":
                self.server.hold_context = True
                self.server.context_release.clear()
            else:
                self.server.context_release.set()
        return self.reply(204)

    def request_rejection(self, path, query, body):
        if self.command != "GET" or not context_lineup_request(path, query):
            return None
        with self.server.lock:
            holds_request = self.server.hold_context
            refuses_request = self.server.refuse_context
            if holds_request:
                self.server.hold_context = False
                self.server.receipt["heldContextReads"] += 1
            elif refuses_request:
                self.server.refuse_context = False
        self.held_context_request = holds_request
        if holds_request:
            return None if self.server.context_release.wait(55) else 504
        if not refuses_request:
            return None
        # Send the same read without authorization so the disposable server supplies its own refusal.
        with closing(HTTPConnection(self.server.upstream.hostname, self.server.upstream.port, timeout=12)) as upstream:
            upstream.request("GET", self.path)
            response = upstream.getresponse()
            response.read()
            status = response.status
        self.observe_response(path, query, body, status)
        return status


class OnNowContextRelay(LiveInfoContextRelay):
    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        query = {name.lower(): values[0] for name, values in parse_qs(route.query).items()}
        if status == 200 and self.command == "GET" and context_lineup_request(route.path, query):
            channels = {row["Id"]: row for row in json.loads(body)["Items"]}
            current = channels.get(self.server.on_now_first, {}).get("CurrentProgram") or {}
            gap = channels.get(self.server.on_now_gap, {}).get("CurrentProgram") or {}
            with self.server.lock:
                self.server.receipt["onNowLineups"].append({
                    "current": current.get("Name"), "currentID": current.get("Id"),
                    "currentChannel": current.get("ChannelId"), "gap": gap.get("Name"),
                    "held": getattr(self, "held_context_request", False),
                })
        return super().reply(status, body, content_type, headers)


def measured_media(path):
    return json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-show_entries", "stream=codec_type,codec_name,width,height:format=bit_rate,duration",
        "-of", "json", str(path),
    ]))


def rendered_video_codecs(config):
    codecs = []
    for path in sorted((config / "log").glob("FFmpeg*.log"), key=lambda log: log.stat().st_mtime):
        log = path.read_text(errors="replace")
        codec = re.search(r"-codec:v:0 ([A-Za-z_0-9]+)", log)
        if codec and re.search(r"frame=\s*[1-9]\d*", log):
            codecs.append(codec[1])
    return codecs


def stop_relay(server, thread):
    server.shutdown()
    thread.join()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="The dedicated simulator identifier.")
    parser.add_argument("--result-bundle", required=True, type=Path)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--xctestrun", type=Path, help="Use an existing signed test build.")
    parser.add_argument("--receipt", type=Path, help="Save the disposable relay receipt.")
    platform = parser.add_mutually_exclusive_group()
    platform.add_argument("--appletv", action="store_true", help="Verify the Apple TV Siri Remote transport.")
    platform.add_argument("--iphone", action="store_true", help="Verify native iPhone Live TV controls.")
    scenario = parser.add_mutually_exclusive_group()
    scenario.add_argument("--playback-info", action="store_true", help="Verify the Apple TV live playback information action.")
    scenario.add_argument("--live-info-retune", action="store_true", help="Verify live Info through retune, a refused lineup read, and missing schedule data.")
    scenario.add_argument("--live-quality", choices=("accepted", "refused", "stop-refused", "stop-held-close",
                                                     "stop-held-refused-close"),
                          help="Verify native live quality with a stock manifest and controlled request outcomes.")
    scenario.add_argument("--live-recovery", choices=("transient", "retry", "retry-after-retune", "auto-retune"),
                          help="Verify playback through a scoped stock Jellyfin live interruption.")
    scenario.add_argument("--iphone-on-now", action="store_true",
                          help="Verify the auto-hiding On Now header, real programme rollover and scoped retune.")
    scenario.add_argument("--portrait-controls", action="store_true",
                          help="Verify iPhone Live TV accessory layout once the stock rewind buffer grows.")
    options = parser.parse_args()
    info_context = options.playback_info or options.live_info_retune or options.iphone_on_now
    retune_fixture = options.live_info_retune or options.iphone_on_now
    iphone_recovery = options.iphone and options.live_recovery is not None
    iphone_quality = options.iphone and options.live_quality is not None
    guided_fixture = info_context or iphone_recovery or options.portrait_controls or iphone_quality
    recovery_retune = options.live_recovery == "retry-after-retune"
    automatic_retune = options.live_recovery == "auto-retune"
    if automatic_retune and not options.iphone:
        parser.error("Automatic recovery verification requires --iphone.")
    fixture_label = ["--label", "org.moonfin.fixture=iphone-live-auto-retune"] if automatic_retune else (
        ["--label", "org.moonfin.fixture=iphone-live-on-now"] if options.iphone_on_now else [])
    if options.iphone_on_now and (not options.iphone or not options.xctestrun):
        parser.error("--iphone-on-now requires --iphone and a signed --xctestrun before the real schedule begins.")
    if options.portrait_controls and not options.iphone:
        parser.error("--portrait-controls requires --iphone.")
    if options.iphone and not (retune_fixture or iphone_recovery or options.portrait_controls or iphone_quality):
        parser.error("--iphone requires a Live TV verification scenario.")
    if options.playback_info and not options.appletv:
        parser.error("--playback-info requires --appletv.")
    if options.live_quality and not (options.appletv or options.iphone):
        parser.error("--live-quality requires --appletv or --iphone.")
    if options.live_recovery and not (options.appletv or options.iphone):
        parser.error("--live-recovery requires --appletv or --iphone.")
    if options.live_info_retune and not (options.appletv or options.iphone):
        parser.error("--live-info-retune requires --appletv or --iphone.")
    result = options.result_bundle.resolve()
    if result.exists():
        parser.error("--result-bundle must point to a new .xcresult path.")

    network = "moonfin-live-rewind-" + secrets.token_hex(6)
    with ExitStack() as cleanup:
        root = Path(cleanup.enter_context(tempfile.TemporaryDirectory(prefix="moonfin-live-rewind-")))
        for folder in ("media", "config", "cache"):
            (root / folder).mkdir()
        FIXTURE["prepare_media"](root / "media")
        if guided_fixture:
            playlist = root / "media/tuner.m3u"
            playlist.write_text(playlist.read_text().replace('tvg-id="fixture"', f'tvg-id="fixture" tvg-chno="{LIVE_INFO_CHANNEL_NUMBER}"'))
        tuner_source = FIXTURE["TUNER"]
        if retune_fixture or recovery_retune:
            prepare_live_context_media(root / "media")
            tuner_source = tuner_source.replace('self.path != "/channel.ts"', 'self.path not in {"/channel.ts", "/weather.ts", "/empty.ts"}')
        if options.live_quality:
            high_bitrate_tuner_media(root / "media")
            source_media = measured_media(root / "media/channel.ts")
            if int(source_media["format"]["bit_rate"]) <= 2_000_000:
                raise RuntimeError("The synthetic channel must start above the user-selected bitrate cap.")
            tuner_source = tuner_source.replace("430_000", "3_800_000")
        docker("network", "create", *fixture_label, network)
        cleanup.callback(docker, "network", "rm", network)
        tuner = docker("run", "--detach", "--rm", *fixture_label, "--network", network, "--network-alias", "tuner",
                       "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                       "python:3.11-slim", "python", "-c", tuner_source)
        cleanup.callback(docker, "stop", tuner)
        jellyfin = docker("run", "--detach", "--rm", *fixture_label, "--network", network, "--publish", "127.0.0.1::8096",
                          "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                          "--mount", f"type=bind,source={root / 'config'},target=/config",
                          "--mount", f"type=bind,source={root / 'cache'},target=/cache",
                          "ghcr.io/jellyfin/jellyfin:12.4")
        cleanup.callback(docker, "stop", jellyfin)
        if own := os.environ.get("MOONFIN_TEST_STOCK_RESOURCES"):
            with Path(own).open("a") as output:
                output.write(json.dumps({"network": network, "tuner": tuner, "jellyfin": jellyfin, "root": str(root)}) + "\n")
        address = "http://" + docker("port", jellyfin, "8096/tcp")
        administrator = DVR["Jellyfin"](address)
        DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
        print("Stock Jellyfin " + administrator.request("/System/Info/Public")["Version"], flush=True)
        schedule = prepare_on_now_schedule(root / "media") if options.iphone_on_now else None
        if guided_fixture:
            FIXTURE["configure_guide"](administrator)
        else:
            administrator.request("/LiveTv/TunerHosts", "POST", {
                "Type": "m3u", "Url": "/media/tuner.m3u", "FriendlyName": "Synthetic tuner", "TunerCount": 1,
            })
        viewer, user, password, _ = FIXTURE["authorize_viewer"](administrator, address, can_manage=options.playback_info)
        if retune_fixture or options.live_recovery or options.portrait_controls or iphone_quality:
            policy = viewer.request("/Users/Me")["Policy"]
            if policy.get("IsAdministrator") or policy.get("EnableLiveTvManagement"):
                raise RuntimeError("The fixture requires an ordinary playback viewer without recording management.")
        query = urlencode({"UserId": user})
        channel = FIXTURE["wait_for"](
            lambda: next((row for row in viewer.request("/LiveTv/Channels?" + query)["Items"]
                          if row["Name"] == "DVR Channel"), None),
            "Stock Jellyfin did not offer the synthetic Live TV channel.",
        )
        retune_context = None
        recovery_channel = channel
        if recovery_retune:
            recovery_channel = FIXTURE["wait_for"](
                lambda: next((row for row in viewer.request("/LiveTv/Channels?" + query)["Items"]
                              if row["Name"] == SECOND_INFO_NAME and row["Id"] != channel["Id"]), None),
                "Stock Jellyfin did not expose the authorized second live channel.",
            )
        if guided_fixture:
            lineup_query = urlencode({"UserId": user, "AddCurrentProgram": "true"})
            def live_context():
                for row in viewer.request("/LiveTv/Channels?" + lineup_query)["Items"]:
                    program = row.get("CurrentProgram") or {}
                    if (row["Id"] == channel["Id"] and row.get("ChannelNumber") == LIVE_INFO_CHANNEL_NUMBER
                            and program.get("Name") == FIXTURE["TITLE"] and program.get("ChannelId") == channel["Id"]):
                        return row
                return None

            channel = FIXTURE["wait_for"](live_context, "Stock Jellyfin did not expose the authored number and exact on-now airing.")
            print(json.dumps({"context": {"channel": channel["Id"], "number": channel["ChannelNumber"],
                                           "name": channel["Name"], "program": channel["CurrentProgram"]["Name"]}}), flush=True)
            if retune_fixture:
                def retune_lineup():
                    rows = {row["Name"]: row for row in viewer.request("/LiveTv/Channels?" + lineup_query)["Items"]}
                    weather, empty = rows.get(SECOND_INFO_NAME), rows.get(EMPTY_INFO_NAME)
                    if not weather or not empty or empty.get("CurrentProgram"):
                        return None
                    live = weather.get("CurrentProgram") or {}
                    if (weather.get("ChannelNumber") != SECOND_INFO_NUMBER or live.get("Name") != SECOND_INFO_PROGRAM
                            or live.get("ChannelId") != weather["Id"]):
                        return None
                    if not any(row["Name"] == FUTURE_INFO_PROGRAM for row in viewer.request("/LiveTv/Programs?" + query)["Items"]
                               if row.get("ChannelId") == empty["Id"]):
                        return None
                    return {"second": weather["Id"], "secondLabel": f"{SECOND_INFO_NUMBER} {weather['Name']}",
                            "secondProgram": live["Name"], "empty": empty["Id"], "emptyName": empty["Name"],
                            "emptyLabel": " ".join(filter(None, [empty.get("ChannelNumber"), empty["Name"]])),
                            "futureProgram": FUTURE_INFO_PROGRAM, "viewer": user}

                retune_context = FIXTURE["wait_for"](retune_lineup, "Stock Jellyfin did not expose the retune and future-only fixtures.")
                print(json.dumps({"retuneContext": retune_context}), flush=True)
        if schedule:
            def stock_epoch(text):
                normalized = re.sub(r"(\.\d{6})\d+(?=Z|[+-])", r"\1", text).replace("Z", "+00:00")
                return int(datetime.fromisoformat(normalized).timestamp())

            def stock_schedule():
                response = viewer.request("/LiveTv/Programs?" + urlencode({"UserId": user, "ChannelIds": channel["Id"]}))
                programmes = {row["Name"]: row for row in response["Items"] if row.get("ChannelId") == channel["Id"]}
                fields = ((FIXTURE["TITLE"], "EndDate", schedule["rolloverAt"]),
                          (ROLLOVER_PROGRAM, "StartDate", schedule["rolloverAt"]),
                          (ROLLOVER_PROGRAM, "EndDate", schedule["lateAt"]),
                          (LATE_PROGRAM, "StartDate", schedule["lateAt"]))
                if all(name in programmes and date in programmes[name] for name, date, _ in fields):
                    return programmes if all(
                        stock_epoch(programmes[name][date]) == expected
                        for name, date, expected in fields) else None
                return None
            programmes = FIXTURE["wait_for"](stock_schedule, "Stock did not index the exact adjacent On Now airings.")
            schedule.update(firstID=programmes[FIXTURE["TITLE"]]["Id"], rolloverID=programmes[ROLLOVER_PROGRAM]["Id"],
                            lateID=programmes[LATE_PROGRAM]["Id"])
            assert len({schedule["firstID"], schedule["rolloverID"], schedule["lateID"]}) == 3
            print(json.dumps({"onNowSchedule": schedule}), flush=True)
        native = DVR["Jellyfin"](address)
        device = "Apple TV" if options.appletv else "iPhone Simulator"
        identity = "moonfin-stock-rewind-tv" if options.appletv else "moonfin-stock-rewind-iphone"
        native.authorization = f'MediaBrowser Client="Moonfin", Device="{device}", DeviceId="{identity}", Version="1"'
        login = native.request("/Users/AuthenticateByName", "POST", {"Username": "dvr-viewer", "Pw": password})
        if login["User"]["Id"] != user:
            raise RuntimeError("The native playback credentials did not belong to the exact viewer.")
        if iphone_quality:
            tests = [IPHONE_QUALITY_TEST]
        elif options.portrait_controls:
            tests = [IPHONE_PORTRAIT_TEST]
        elif iphone_recovery:
            tests = [IPHONE_RECOVERY_TESTS[options.live_recovery]]
        elif options.iphone_on_now:
            tests = [IPHONE_ON_NOW_TEST]
        elif options.iphone:
            tests = [IPHONE_INFO_TEST]
        elif info_context:
            tests = [TV_SEED, TV_INFO_SOURCE_TEST, TV_INFO_RETUNE_TEST if options.live_info_retune else TV_INFO_TEST]
        elif options.live_quality:
            tests = [TV_SEED, TV_QUALITY_TEST]
        elif options.live_recovery:
            tests = [TV_SEED, TV_RECOVERY_TESTS[options.live_recovery]]
        else:
            tests = [TV_SEED, TV_TEST] if options.appletv else [TEST]
        relay = None
        if options.appletv or options.iphone:
            handler = (OnNowContextRelay if options.iphone_on_now else LiveInfoContextRelay if options.live_info_retune
                       else QualityRelay if options.live_quality
                       else AutomaticRetuneRelay if automatic_retune
                       else RecoveryRelay if options.live_recovery else RewindRelay)
            relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), handler))
            relay.upstream = urlsplit(address)
            relay.fixture_key = secrets.token_urlsafe(24)
            relay.lock = Lock()
            relay.released = Event()
            relay.tokens = {login["AccessToken"]}
            relay.viewer_id = user
            relay.playback_info = (info_context or options.live_quality is not None
                                   or options.live_recovery is not None or options.portrait_controls)
            relay.receipt = {"windowSeconds": 0, "sawShortWindow": False, "events": []}
            if relay.playback_info:
                relay.receipt.update(sources=[], requests=[], recordingWrites=0, contextReads=[])
            if options.live_recovery or options.portrait_controls:
                relay.receipt["recovery"] = []
            if options.live_recovery:
                relay.channel_id = recovery_channel["Id"]
                relay.live_recovery = options.live_recovery
                relay.recovery_clock = monotonic()
                relay.live_interruption = None
                relay.live_media = {}
                relay.refused_playlist = False
            if automatic_retune:
                relay.retirement_outcome = None
                relay.retirement_gates = {}
                relay.retirement_observed = set()
            if retune_fixture:
                relay.refuse_context = False
                relay.hold_context = False
                relay.context_release = Event()
                relay.receipt["heldContextReads"] = 0
            if schedule:
                relay.on_now_first = channel["Id"]
                relay.on_now_gap = retune_context["empty"]
                relay.receipt.update(onNowLineups=[], onNowSchedule=schedule, onNowRetune=retune_context)
            if options.live_quality:
                relay.quality = options.live_quality
                relay.channel_id = channel["Id"]
                relay.capped_scope = None
                relay.stop_intercepted = False
                relay.receipt.update(qualityManifests=[], measuredSource=source_media)
            thread = Thread(target=relay.serve_forever, daemon=True)
            thread.start()
            cleanup.callback(stop_relay, relay, thread)
            if retune_fixture:
                cleanup.callback(relay.context_release.set)
            address = f"http://127.0.0.1:{relay.server_port}"
        environment = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_REWIND_URL": address,
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_REWIND_ITEM": channel["Id"],
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_REWIND_USER": user,
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_REWIND_TOKEN": login["AccessToken"],
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_REWIND_KEY": relay.fixture_key if relay else "",
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_INFO_PROGRAM": FIXTURE["TITLE"] if info_context else "",
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_INFO_CHANNEL": f"{channel['ChannelNumber']} {channel['Name']}" if guided_fixture else "",
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_INFO_RETUNE": json.dumps(retune_context) if retune_context else "",
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_ON_NOW": json.dumps(schedule) if schedule else "",
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_QUALITY": options.live_quality or "",
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_RECOVERY": options.live_recovery or "",
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_PORTRAIT": "1" if options.portrait_controls else "",
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_FAILURE_ITEM": recovery_channel["Id"] if options.live_recovery else "",
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_FAILURE_NAME": recovery_channel["Name"] if options.live_recovery else "",
        })
        if options.iphone:
            environment["TEST_RUNNER_MOONFIN_STOCK_LIVE_INFO_PASSWORD"] = password
        if options.xctestrun:
            command = ["xcodebuild", "test-without-building", "-xctestrun", str(options.xctestrun.resolve())]
        else:
            command = ["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                       "-scheme", "MoonfinNativeTV" if options.appletv else "MoonfinNative",
                       "-derivedDataPath", str(options.derived_data or root / "DerivedData"),
                       "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO"]
        try:
            subprocess.run(command + [
                "-destination", "id=" + options.device, "-parallel-testing-enabled", "NO",
                *("-only-testing:" + test for test in tests), "-resultBundlePath", str(result),
            ], env=environment, check=True)
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result),
            ]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
            if options.live_quality == "accepted" and not any(
                    codec != "copy" for codec in rendered_video_codecs(root / "config")):
                raise RuntimeError("Stock Jellyfin did not render the changed quality with a video encoder.")
            if relay and (not options.live_quality or iphone_quality or options.live_quality.startswith("stop-")):
                expected_tunes = (4 if automatic_retune else 3 if options.live_info_retune or recovery_retune
                                  else 2 if options.iphone_on_now or options.live_recovery == "retry" else 1)
                if docker("logs", tuner).splitlines().count("Opened tuner channel") != expected_tunes:
                    raise RuntimeError(f"Expected exactly {expected_tunes} stock tuner opens.")
        finally:
            if relay:
                with relay.lock:
                    if options.live_quality:
                        relay.receipt["renderedVideoCodecs"] = rendered_video_codecs(root / "config")
                    snapshot = json.dumps(relay.receipt, sort_keys=True)
                    print(snapshot, flush=True)
                tuner_opens = docker("logs", tuner).splitlines().count("Opened tuner channel")
                if options.receipt:
                    receipt = {**json.loads(snapshot), "tunerOpens": tuner_opens}
                    options.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
                print(json.dumps({"tunerOpens": tuner_opens}), flush=True)
    feature = ("iPhone On Now" if options.iphone_on_now else "live Playback Info" if info_context
               else "live Quality" if options.live_quality
               else "live recovery" if options.live_recovery else "portrait controls" if options.portrait_controls else "rewind")
    print(f"Stock Jellyfin {feature} test result: {result}")


if __name__ == "__main__":
    main()
