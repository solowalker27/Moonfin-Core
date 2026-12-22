#!/usr/bin/env python3
"""Serve an authorized Jellyfin episode queue with an optional held Stop receipt."""

import argparse
import json
import re
import runpy
import signal
import tempfile
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Event, Lock
from urllib.parse import parse_qs, urlsplit

SHARED = runpy.run_path(str(Path(__file__).with_name("run-episode-browser-fixture.py")))
FIRST = "11111111111111111111111111111111"
SECOND = "22222222222222222222222222222222"
THIRD = "33333333333333333333333333333333"
SOURCES = {FIRST: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
           SECOND: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
           THIRD: "cccccccccccccccccccccccccccccccc"}
ALIASES = dict(zip(SOURCES, (SHARED["CURRENT"]["Id"], SHARED["MID"]["Id"], SHARED["PICKED"]["Id"])))
EDL = b"117 120 0\n"
CAPTION_STREAMS = [
    {"Index": 23, "Type": "Subtitle", "IsExternal": True, "Codec": "srt", "Language": "eng",
     "DisplayTitle": "English Dialogue"},
    {"Index": 71, "Type": "Subtitle", "IsExternal": True, "Codec": "srt", "Language": "fra",
     "DisplayTitle": "French Dialogue"},
    {"Index": 93, "Type": "Subtitle", "IsExternal": True, "Codec": "ass", "Language": "jpn",
     "DisplayTitle": "Japanese Styling"},
]
CAPTIONS = {23: "Source clock English", 71: "Source clock French"}
NEXT_UP_PRIMARY_STREAMS = {
    FIRST: CAPTION_STREAMS[:2],
    SECOND: [
        {"Index": 23, "Type": "Subtitle", "IsExternal": True, "Codec": "srt", "Language": "eng",
         "DisplayTitle": "English Forced", "IsForced": True},
        {"Index": 37, "Type": "Subtitle", "IsExternal": True, "Codec": "srt", "Language": "en",
         "DisplayTitle": "English Dialogue"},
        {"Index": 71, "Type": "Subtitle", "IsExternal": True, "Codec": "srt", "Language": "deu",
         "DisplayTitle": "German Dialogue"},
        {"Index": 81, "Type": "Subtitle", "IsExternal": True, "Codec": "srt", "Language": "fra",
         "DisplayTitle": "French Dialogue"},
    ],
}
AMBIGUOUS_PRIMARY_STREAM = {"Index": 47, "Type": "Subtitle", "IsExternal": True, "Codec": "srt", "Language": "eng",
                            "DisplayTitle": "English Dialogue"}
NEXT_UP_PRIMARY_CUES = {
    FIRST: {23: "Current English dialogue", 71: "Current French dialogue"},
    SECOND: {23: "Successor forced decoy", 37: "Successor English dialogue",
             71: "Successor German decoy", 81: "Successor French dialogue"},
}
NEXT_UP_AUDIO_STREAMS = {
    FIRST: [(1, "eng", "English"), (2, "jpn", "Japanese")],
    SECOND: [(1, "jpn", "Japanese"), (2, "eng", "English")],
}
PREFERRED_CAPTION_STREAMS = [
    {"Index": 104, "Type": "Subtitle", "IsExternal": True, "Codec": "srt", "Language": "ja-JP",
     "DisplayTitle": "Japanese Regional"},
    {"Index": 79, "Type": "Subtitle", "IsExternal": True, "Codec": "srt", "Language": "jpn",
     "DisplayTitle": "Japanese Dialogue"},
]
ROWS = {
    FIRST: SHARED["episode"](FIRST, "The First Light", 1, 1, 1_150_000_000),
    SECOND: SHARED["episode"](SECOND, "A Later Tide", 1, 2),
    THIRD: SHARED["episode"](THIRD, "Outer Harbor", 1, 3),
}


class NextUpFixture(SHARED["EpisodesFixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path
        query = parse_qs(route.query)
        if path == "/episode-browser-state":
            with self.server.event_lock:
                return self.reply({"events": list(self.server.events)})
        subtitle = re.fullmatch(r"/scope/Videos/([a-f0-9]{32})/([a-f0-9]{32})/Subtitles/(\d+)/Stream\.js", path)
        if subtitle and self.server.tv_primary_next_up:
            if not self.authorized("scope"):
                return
            item, source, index = subtitle.groups()
            index = int(index)
            cue = NEXT_UP_PRIMARY_CUES.get(item, {}).get(index)
            if self.server.tv_manual_primary_ambiguous and item == SECOND and index == AMBIGUOUS_PRIMARY_STREAM["Index"]:
                cue = "Successor duplicate English decoy"
            if source != SOURCES.get(item) or cue is None:
                return self.send_error(404)
            self.record("subtitle", item, source=source, subtitle=index)
            start, end = (650_000_000, 1_170_000_000) if item == FIRST else (80_000_000, 210_000_000)
            return self.reply({"TrackEvents": [{"StartPositionTicks": start, "EndPositionTicks": end, "Text": cue}]})
        if subtitle and self.server.tv_secondary_captions:
            if not self.authorized("scope"):
                return
            item, source, index = subtitle.groups()
            cue = self.server.caption_cues.get(int(index))
            if item != FIRST or source != SOURCES[FIRST] or cue is None:
                return self.send_error(404)
            self.record("subtitle", item, source=source, subtitle=int(index))
            return self.reply({"TrackEvents": [
                {"StartPositionTicks": 115_000_000, "EndPositionTicks": 300_000_000, "Text": cue}
            ]})
        if path == f"/scope/Shows/{SHARED['SERIES']}/Seasons":
            if not self.authorized("scope"):
                return
            return self.page([SHARED["season"](1)])
        if path == f"/scope/Shows/{SHARED['SERIES']}/Episodes":
            if not self.authorized("scope"):
                return
            if query.get("UserId") != [SHARED["USER"]] or query.get("SeasonId", [None]) not in (["season-1"], [None]):
                return self.send_error(422)
            return self.page(list(self.server.rows.values()))
        detail = re.fullmatch(r"/scope/Users/fixture/Items/([a-f0-9]{32})", path)
        if detail:
            if not self.authorized("scope"):
                return
            if detail[1] not in self.server.rows:
                return self.send_error(404)
            return self.reply(self.server.rows[detail[1]])
        edits = re.fullmatch(r"/scope/Plugins/Edl/ByItem/([a-f0-9]{32})", path)
        if edits:
            if not self.authorized("scope"):
                return
            item = edits[1]
            if item not in SOURCES or query.get("mediaSourceId") != [SOURCES[item]]:
                return self.send_error(403)
            self.record("edl", item, source=SOURCES[item])
            if item == SECOND and (self.server.tv_primary_next_up or getattr(self.server, "tv_next_up_audio", False)):
                edits = b"0 9 0\n"
            elif item == FIRST and self.server.edl is not None:
                edits = self.server.edl
            else:
                return self.send_error(404)
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(edits)))
            self.end_headers()
            self.wfile.write(edits)
            return
        if path.startswith("/scope/MediaSegments/"):
            if not self.authorized("scope"):
                return
            if self.server.preview_windows and path.endswith(FIRST):
                return self.reply({"Items": [{"Type": "Outro", "StartTicks": 1_140_000_000,
                                               "EndTicks": SHARED["RUNTIME"]}]})
            return self.reply({"Items": []})
        return super().do_GET()

    def do_POST(self):
        route = urlsplit(self.path)
        path = route.path
        if path == "/next-up-fixture/release":
            if self.headers.get("X-Moonfin-Fixture") != "release-next-up":
                return self.send_error(403)
            self.server.stop_release.set()
            return self.reply({})
        negotiation = re.fullmatch(r"/scope/Items/([a-f0-9]{32})/PlaybackInfo", path)
        if not negotiation and not path.startswith("/scope/Sessions/Playing"):
            return super().do_POST()
        if not self.authorized("scope"):
            return
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
        if negotiation:
            item = negotiation[1]
            if (item not in SOURCES or body.get("UserId") != SHARED["USER"] or not body.get("EnableDirectPlay")
                    or parse_qs(route.query).get("userId") != [SHARED["USER"]]):
                return self.send_error(422)
            self.record("negotiate", item)
            container = getattr(self.server, "fixture_containers", {}).get(item, "mp4")
            runtime = getattr(self.server, "fixture_runtimes", {}).get(item, self.server.runtime)
            source = {"Id": SOURCES[item], "Container": container, "SupportsDirectPlay": True, "RunTimeTicks": runtime}
            if self.server.tv_secondary_captions and item == FIRST:
                source["MediaStreams"] = self.server.caption_streams
            elif self.server.tv_primary_next_up and item in NEXT_UP_PRIMARY_STREAMS:
                subtitles = NEXT_UP_PRIMARY_STREAMS[item]
                if self.server.tv_manual_primary_ambiguous and item == SECOND:
                    subtitles = [*subtitles, AMBIGUOUS_PRIMARY_STREAM]
                source["MediaStreams"] = subtitles
            if getattr(self.server, "tv_next_up_audio", False) and item in NEXT_UP_AUDIO_STREAMS:
                audio_streams = NEXT_UP_AUDIO_STREAMS[item]
                if item == SECOND and getattr(self.server, "tv_manual_audio_ambiguous", False):
                    audio_streams = [*audio_streams, (21, "jpn", "Japanese")]
                source.setdefault("MediaStreams", []).extend(
                    {"Index": index, "Type": "Audio", "Codec": "aac", "Language": language, "Title": title,
                     "IsDefault": language == "eng"} for index, language, title in audio_streams
                )
            return self.reply({"PlaySessionId": "session-" + item, "MediaSources": [source]})
        item = body.get("ItemId")
        if item not in SOURCES or body.get("PlaySessionId") != "session-" + item or body.get("MediaSourceId") != SOURCES[item]:
            return self.send_error(422)
        ticks = body.get("PositionTicks")
        delivery = {"source": body["MediaSourceId"], "session": body["PlaySessionId"]}
        if path.endswith("/Stopped"):
            self.record("stopping", item, ticks=ticks, paused=body.get("IsPaused"), **delivery)
            if item == getattr(self.server, "rejected_stop_item", FIRST) and getattr(self.server, "reject_stop", False):
                if getattr(self.server, "reject_stop_once", False):
                    self.server.reject_stop = False
                self.record("stop-rejected", item, ticks=ticks, **delivery)
                return self.send_error(503)
            if item == self.server.held_stop_item and not self.server.stop_release.wait(timeout=25):
                self.record("stop-timeout", item)
                return self.send_error(409)
            self.record("stop", item, ticks=ticks, **delivery)
        elif path == "/scope/Sessions/Playing":
            self.record("start", item, ticks=ticks, method=body.get("PlayMethod"), **delivery)
        elif path.endswith("/Progress") and self.server.records_progress:
            self.record("progress", item, ticks=ticks, paused=body.get("IsPaused"), **delivery)
        return self.reply({})

    def stream(self, item, query, headers_only):
        if (item not in SOURCES or query.get("MediaSourceId") != [SOURCES[item]]
                or query.get("PlaySessionId") != ["session-" + item]):
            return self.send_error(403)
        # The shared fixture's byte-serving method uses its own synthetic identifiers.
        alias = ALIASES[item]
        inherited = {**query, "MediaSourceId": ["source-" + alias], "PlaySessionId": ["session-" + alias]}
        if (getattr(self.server, "tv_next_up_audio", False) and not headers_only
                and query.get("api_key") == ["scope-fixture-token"] and query.get("Static") == ["true"]):
            self.record("media", item, source=SOURCES[item], session="session-" + item)
        return super().stream(alias, inherited, headers_only)


def main():
    def stop(signum, _):
        raise SystemExit(signum)

    signal.signal(signal.SIGTERM, stop)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--hold-stop", action="store_true")
    parser.add_argument("--reject-stop", action="store_true")
    parser.add_argument("--preview-windows", action="store_true")
    parser.add_argument("--remote-preview-start", action="store_true",
                        help="Start shortly before the preview so remote transport tests can park and set speed.")
    parser.add_argument("--unedited", action="store_true")
    parser.add_argument("--still-watching", action="store_true",
                        help="Serve short complete episodes and hold the second Stop for the After 2 Episodes workflow.")
    parser.add_argument("--tv-timeline", action="store_true",
                        help="Start a Jellyfin episode early with known source-time chapters for Apple TV navigation.")
    parser.add_argument("--tv-clickpad-interval", action="store_true",
                        help="Start unedited Jellyfin video at 50 seconds and record Apple TV clickpad progress.")
    parser.add_argument("--tv-secondary-captions", action="store_true",
                        help="Serve source-timed subtitles after an earlier cut, followed by an episode without captions.")
    parser.add_argument("--tv-secondary-preferences", action="store_true",
                        help="Serve secondary subtitles in source order with mixed Japanese language tags.")
    parser.add_argument("--tv-primary-next-up", action="store_true",
                        help="Serve distinct episode captions on the exact edited Next Up sources.")
    parser.add_argument("--tv-primary-next-up-choice-window", action="store_true",
                        help="Allow deliberate current subtitle selection during playback before the credits.")
    parser.add_argument("--tv-manual-primary-ambiguous", action="store_true",
                        help="Add a second equally matching caption to the incoming episode.")
    parser.add_argument("--tv-next-up-audio", action="store_true",
                        help="Serve real English and reordered Japanese AAC tracks on the exact edited Next Up sources.")
    parser.add_argument("--tv-next-up-audio-choice-window", action="store_true",
                        help="Open the first audio fixture episode early enough to select a native track.")
    parser.add_argument("--tv-manual-audio-ambiguous", action="store_true",
                        help="Add a competing Japanese provider descriptor to the incoming audio source.")
    args = parser.parse_args()
    if args.tv_manual_primary_ambiguous and not args.tv_primary_next_up:
        parser.error("--tv-manual-primary-ambiguous requires --tv-primary-next-up")
    if args.tv_primary_next_up_choice_window and not args.tv_primary_next_up:
        parser.error("--tv-primary-next-up-choice-window requires --tv-primary-next-up")
    if args.tv_primary_next_up and (not args.preview_windows or args.unedited):
        parser.error("--tv-primary-next-up requires edited --preview-windows")
    if args.tv_next_up_audio and (not args.preview_windows or args.unedited):
        parser.error("--tv-next-up-audio requires edited --preview-windows")
    if args.tv_next_up_audio_choice_window and not args.tv_next_up_audio:
        parser.error("--tv-next-up-audio-choice-window requires --tv-next-up-audio")
    if args.tv_manual_audio_ambiguous and not args.tv_next_up_audio:
        parser.error("--tv-manual-audio-ambiguous requires --tv-next-up-audio")
    args.tv_secondary_captions |= args.tv_secondary_preferences
    if args.tv_clickpad_interval and (args.tv_timeline or args.tv_secondary_captions or args.preview_windows
                                     or args.still_watching or args.hold_stop or args.reject_stop):
        parser.error("--tv-clickpad-interval uses its own bookmark and unedited source")
    if args.tv_secondary_captions and (args.tv_timeline or args.preview_windows or args.still_watching):
        parser.error("--tv-secondary-captions uses its own playback and subtitle metadata")
    if args.tv_timeline and (args.preview_windows or args.still_watching):
        parser.error("--tv-timeline uses its own starting bookmark and chapters")
    if args.still_watching and (args.preview_windows or args.hold_stop or args.reject_stop):
        parser.error("--still-watching uses short unedited sources and its own second Stop hold")
    if args.remote_preview_start and not args.preview_windows:
        parser.error("--remote-preview-start requires --preview-windows")
    with tempfile.TemporaryDirectory(prefix="moonfin-next-up-") as scratch:
        duration = 6 if args.still_watching else 120
        movie = SHARED["generate_movie"](Path(scratch) / "episode.mp4", duration=duration, multitrack=args.tv_next_up_audio)
        with ThreadingHTTPServer(("127.0.0.1", args.port), NextUpFixture) as server:
            server.video = movie
            server.track_carry = False
            server.different_audio_default = False
            server.event_lock = Lock()
            server.events = []
            server.edl = None if args.unedited or args.still_watching or args.tv_clickpad_interval else EDL
            server.runtime = duration * 10_000_000
            server.preview_windows = args.preview_windows
            server.records_progress = (args.preview_windows or args.still_watching or args.tv_timeline
                                       or args.tv_secondary_captions or args.tv_clickpad_interval)
            server.tv_secondary_captions = args.tv_secondary_captions
            server.tv_primary_next_up = args.tv_primary_next_up
            server.tv_manual_primary_ambiguous = args.tv_manual_primary_ambiguous
            server.tv_next_up_audio = args.tv_next_up_audio
            server.tv_manual_audio_ambiguous = args.tv_manual_audio_ambiguous
            if args.tv_next_up_audio:
                reordered = SHARED["generate_movie"](Path(scratch) / "next.mp4", reverse=True, multitrack=True, duration=duration)
                server.fixture_media = {ALIASES[SECOND]: (reordered, "video/mp4")}
            server.caption_streams = CAPTION_STREAMS + (PREFERRED_CAPTION_STREAMS if args.tv_secondary_preferences else [])
            server.caption_cues = {**CAPTIONS, **({104: "Source clock Japanese regional", 79: "Source clock Japanese"}
                                                if args.tv_secondary_preferences else {})}
            server.reject_stop = args.reject_stop
            server.rows = dict(ROWS)
            if args.still_watching:
                server.rows = {item: dict(row, RunTimeTicks=server.runtime,
                                          UserData={"PlaybackPositionTicks": 0, "Played": False})
                               for item, row in ROWS.items()}
            if args.preview_windows:
                end = 120 if args.unedited else 117
                bookmark = end * 10_000_000 - 50_000_000 if args.remote_preview_start else 950_000_000
                if args.tv_primary_next_up_choice_window or args.tv_next_up_audio_choice_window:
                    bookmark = 780_000_000
                server.rows[FIRST] = SHARED["episode"](FIRST, "The First Light", 1, 1, bookmark)
                server.rows[FIRST]["Chapters"] = [
                    {"Name": name, "StartPositionTicks": end * 10_000_000 - before_end}
                    for name, before_end in [("Before Next Up", 12_000_000), ("Inside Extended", 8_000_000),
                                             ("Inside Minimal", 3_000_000)]
                ]
            if args.tv_clickpad_interval:
                server.rows[FIRST] = SHARED["episode"](FIRST, "The First Light", 1, 1, 500_000_000)
            if args.tv_timeline or args.tv_secondary_captions:
                server.rows[FIRST] = SHARED["episode"](FIRST, "The First Light", 1, 1, 120_000_000)
                server.rows[FIRST]["Chapters"] = [
                    {"Name": "Opening Light", "StartPositionTicks": 0},
                    {"Name": "Harbor Turn", "StartPositionTicks": 425_000_000},
                    {"Name": "Far Shore", "StartPositionTicks": 900_000_000},
                ]
            if args.tv_secondary_captions and server.edl is not None:
                server.edl = b"2 9 0\n" + server.edl
            server.stop_release = Event()
            server.held_stop_item = SECOND if args.still_watching else FIRST if args.hold_stop else None
            suffix = "HELD" if server.held_stop_item is not None else "DISMISS"
            print(f"MOONFIN_NEXT_UP_{suffix}_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
