#!/usr/bin/env python3
"""Serve two authorized seasons and real MP4 bytes for native episode browsing."""

import argparse
import json
import re
import runpy
import signal
import subprocess
import tempfile
import time
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Lock
from urllib.parse import parse_qs, urlsplit

BASE = runpy.run_path(str(Path(__file__).with_name("run-media-bar-preview-fixture.py")))
CatalogFixture = BASE["CatalogFixture"]
SERIES = "gallery-first"
USER = "fixture"
RUNTIME = 1_200_000_000


def season(number):
    return {"Id": f"season-{number}", "Name": f"Season {number}", "Type": "Season",
            "IndexNumber": number, "ParentId": SERIES, "SeriesId": SERIES}


def episode(item_id, name, season_number, number, ticks=0, **metadata):
    return {"Id": item_id, "Name": name, "Type": "Episode", "SeriesId": SERIES, "SeriesName": "Tide Lines",
            "SeasonId": f"season-{season_number}", "ParentIndexNumber": season_number, "IndexNumber": number,
            "RunTimeTicks": RUNTIME, "Overview": f"What happens in {name}.",
            "UserData": {"PlaybackPositionTicks": ticks, "Played": False}, **metadata}


CURRENT = episode("episode-current", "The First Light", 1, 1, 20_000_000)
MID = episode("episode-mid", "A Later Tide", 1, 2)
DENIED = episode("episode-denied", "Unlisted Crossing", 2, 1)
PICKED = episode("episode-picked", "Deep Water", 2, 2, 70_000_000)
NEXT = episode("episode-next", "Outer Harbor", 2, 3)
SERIES_DETAILS_NEXT = episode("episode-next", "Outer Harbor", 2, 3, 180_000_000)
PLAN_DENIED = episode("episode-plan-denied", "Storm Warning", 2, 4)
MISSING = episode("episode-missing", "Missing Episode", 2, 5, LocationType="Virtual")
UNAIRED = episode("episode-unaired", "Unreleased Episode", 2, 6, PremiereDate="2999-01-01T00:00:00Z")
FOREIGN = dict(episode("foreign-episode", "Foreign Episode", 2, 7), SeriesId="another-series")
ROWS = {item["Id"]: item for item in [CURRENT, MID, DENIED, PICKED, NEXT, PLAN_DENIED, MISSING, UNAIRED, FOREIGN]}

AUDIO_LANGUAGES = {
    CURRENT["Id"]: [(1, "eng", "English"), (2, "jpn", "Japanese")],
    PICKED["Id"]: [(7, "jpn", "Japanese"), (8, "eng", "English")],
    NEXT["Id"]: [(4, "eng", "English"), (5, "jpn", "Japanese")],
}
CARRY_CAPTIONS = {
    CURRENT["Id"]: [(12, "fre", "French Full Captions", False, "Full French cue from the first episode")],
    PICKED["Id"]: [(21, "fra", "French Forced Lines", True, "Forced-only cue from the second episode"),
                  (32, "fr-FR", "French Full Captions", False, "Full French cue from the second episode")],
    NEXT["Id"]: [(44, "fra", "French Full Captions", False, "Full French cue from the third episode")],
}


def carried_streams(item, different_audio_default=False):
    tracks = AUDIO_LANGUAGES.get(item, [])
    if different_audio_default and item == CURRENT["Id"]:
        tracks = [(1, "jpn", "Japanese"), (2, "deu", "German")]
    audio = [{"Index": index, "Type": "Audio", "Codec": "aac", "Language": language, "Title": title}
             for index, language, title in tracks]
    captions = [{"Index": index, "Type": "Subtitle", "Codec": "srt", "IsExternal": True,
                 "DeliveryMethod": "External", "IsTextSubtitleStream": True,
                 "Title": title, "Language": language, "IsForced": forced}
                for index, language, title, forced, _ in CARRY_CAPTIONS.get(item, [])]
    return audio + captions


def generate_movie(path, reverse=False, multitrack=False, languages=("eng", "jpn"), duration=120):
    arguments = ["ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi",
                 "-i", "color=c=teal:s=320x180:r=12"]
    if multitrack:
        arguments += ["-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100",
                      "-f", "lavfi", "-i", "sine=frequency=880:sample_rate=44100",
                      "-map", "0:v:0", "-map", "2:a:0" if reverse else "1:a:0",
                      "-map", "1:a:0" if reverse else "2:a:0",
                      "-metadata:s:a:0", f"language={languages[1 if reverse else 0]}",
                      "-metadata:s:a:1", f"language={languages[0 if reverse else 1]}",
                      "-disposition:a:0", "0" if reverse else "default",
                      "-disposition:a:1", "default" if reverse else "0"]
    else:
        arguments += ["-f", "lavfi", "-i", "anullsrc=r=44100:cl=stereo"]
    subprocess.run([*arguments, "-t", str(duration), "-c:v", "libx264", "-pix_fmt", "yuv420p",
                    "-c:a", "aac", "-movflags", "+faststart", str(path)], check=True)
    return path.read_bytes()


class EpisodesFixture(CatalogFixture):
    media_bar_layout = True

    @staticmethod
    def gallery_film(key):
        item = CatalogFixture.gallery_film(key)
        return {**item, "Name": "Tide Lines", "Type": "Series", "ChildCount": 2} if key == "first" else item

    def record(self, event, item, **fields):
        with self.server.event_lock:
            self.server.events.append({"event": event, "item": item, **fields})

    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path
        if path == "/episode-browser-state":
            with self.server.event_lock:
                self.reply({"events": list(self.server.events)})
            return
        if getattr(self.server, "series_details", False):
            details = re.fullmatch(r"/scope/Users/fixture/Items/(gallery-first|season-[12])", path)
            if details:
                if not self.authorized("scope"):
                    return
                identifier = details[1]
                self.record("details", identifier)
                return self.reply(self.gallery_film("first") if identifier == SERIES else season(int(identifier[-1])))
        if path == f"/scope/Shows/{SERIES}/Seasons":
            if not self.authorized("scope"):
                return
            if parse_qs(route.query).get("UserId") != [USER]:
                return self.send_error(422)
            self.record("seasons", SERIES)
            if self.server.deny_seasons:
                return self.send_error(403)
            self.page([season(1), season(2)])
            return
        if path == f"/scope/Shows/{SERIES}/Episodes":
            if not self.authorized("scope"):
                return
            query = parse_qs(route.query)
            if query.get("UserId") != [USER]:
                return self.send_error(422)
            selected = query.get("SeasonId", [None])[0]
            self.record("episodes", selected or "all")
            if getattr(self.server, "series_details", False) and selected == "season-2":
                self.page([PICKED, SERIES_DETAILS_NEXT])
            elif selected == "season-1":
                self.page([MID, CURRENT])
            elif selected == "season-2":
                self.page([NEXT, DENIED, FOREIGN, MISSING, PICKED, UNAIRED, PLAN_DENIED])
            elif selected is None:
                self.page([CURRENT, MID, PICKED, NEXT])
            else:
                self.send_error(404)
            return
        details = re.fullmatch(r"/scope/Users/fixture/Items/(episode-[a-z-]+|foreign-episode)", path)
        if details:
            if not self.authorized("scope"):
                return
            item = details[1]
            self.record("details", item)
            if getattr(self.server, "series_details", False) and item == SERIES_DETAILS_NEXT["Id"]:
                return self.reply(SERIES_DETAILS_NEXT)
            if item == DENIED["Id"]:
                return self.send_error(403)
            if item in ROWS:
                self.reply(ROWS[item])
            else:
                self.send_error(404)
            return
        if self.server.track_carry:
            caption = re.fullmatch(r"/scope/Videos/([^/]+)/source-([^/]+)/Subtitles/(\d+)/Stream\.js", path)
            if caption:
                if not self.authorized("scope"):
                    return
                item, source, index = caption[1], caption[2], int(caption[3])
                self.record("caption", f"{item}/{index}")
                if item != source:
                    return self.send_error(403)
                match = next((cue for candidate, _, _, _, cue in CARRY_CAPTIONS.get(item, []) if candidate == index), None)
                if match is None:
                    return self.send_error(404)
                return self.reply({"TrackEvents": [{"StartPositionTicks": 0, "EndPositionTicks": RUNTIME, "Text": match}]})
        media = re.fullmatch(r"/scope/Videos/([^/]+)/stream", path)
        if media:
            return self.stream(media[1], parse_qs(route.query), headers_only=False)
        return super().do_GET()

    def do_HEAD(self):
        route = urlsplit(self.path)
        media = re.fullmatch(r"/scope/Videos/([^/]+)/stream", route.path)
        if media:
            return self.stream(media[1], parse_qs(route.query), headers_only=True)
        self.send_error(404)

    def do_POST(self):
        route = urlsplit(self.path)
        negotiation = re.fullmatch(r"/scope/Items/([^/]+)/PlaybackInfo", route.path)
        if not negotiation and not route.path.startswith("/scope/Sessions/Playing"):
            return super().do_POST()
        if not self.authorized("scope"):
            return
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
        if negotiation:
            item = negotiation[1]
            self.record("negotiate", item)
            if item == PLAN_DENIED["Id"]:
                return self.send_error(403)
            if (item not in (CURRENT["Id"], MID["Id"], PICKED["Id"], NEXT["Id"])
                    or body.get("UserId") != USER or not body.get("EnableDirectPlay")
                    or parse_qs(route.query).get("userId") != [USER]):
                return self.send_error(422)
            self.reply({"PlaySessionId": f"session-{item}", "MediaSources": [
                {"Id": f"source-{item}", "Container": "mp4", "SupportsDirectPlay": True, "RunTimeTicks": RUNTIME,
                 **({"MediaStreams": carried_streams(item, self.server.different_audio_default)} if self.server.track_carry else {})}
            ]})
            return
        item = body.get("ItemId")
        if body.get("PlaySessionId") != f"session-{item}" or body.get("MediaSourceId") != f"source-{item}":
            return self.send_error(422)
        if route.path.endswith("/Stopped"):
            # A fast speculative next PlaybackInfo would arrive during this deliberately held Stop.
            time.sleep(0.4)
            self.record("stop", item, ticks=body.get("PositionTicks"))
        elif route.path == "/scope/Sessions/Playing":
            self.record("start", item, ticks=body.get("PositionTicks"))
        self.reply({})

    def stream(self, item, query, headers_only):
        if (item not in ROWS or query.get("api_key") != ["scope-fixture-token"] or query.get("Static") != ["true"]
                or query.get("MediaSourceId") != [f"source-{item}"] or query.get("PlaySessionId") != [f"session-{item}"]):
            return self.send_error(403)
        media = self.server.reordered_video if self.server.track_carry and item == PICKED["Id"] else self.server.video
        if self.server.different_audio_default and item == CURRENT["Id"]:
            media = self.server.different_default_video
        media, content_type = getattr(self.server, "fixture_media", {}).get(item, (media, "video/mp4"))
        size = len(media)
        start, end = 0, size - 1
        interval = self.headers.get("Range")
        if interval:
            match = re.fullmatch(r"bytes=(\d+)-(\d*)", interval)
            if not match:
                return self.send_error(416)
            start = int(match[1])
            if match[2]:
                end = min(end, int(match[2]))
            if start > end:
                return self.send_error(416)
        self.send_response(206 if interval else 200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(end - start + 1))
        self.send_header("Accept-Ranges", "bytes")
        if interval:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        if not headers_only:
            if getattr(self.server, "series_details", False):
                self.record("stream", item, source=query["MediaSourceId"][0], session=query["PlaySessionId"][0])
            try:
                self.wfile.write(media[start:end + 1])
            except (BrokenPipeError, ConnectionResetError):
                pass


def main():
    def stop(signum, _):
        raise SystemExit(signum)

    signal.signal(signal.SIGTERM, stop)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--deny-seasons", action="store_true")
    parser.add_argument("--series-details", action="store_true")
    tracks = parser.add_mutually_exclusive_group()
    tracks.add_argument("--track-carry", action="store_true")
    tracks.add_argument("--track-defaults", action="store_true")
    args = parser.parse_args()
    multitrack = args.track_carry or args.track_defaults
    with tempfile.TemporaryDirectory(prefix="moonfin-episode-browser-") as scratch:
        folder = Path(scratch)
        movie = generate_movie(folder / "episode.mp4", multitrack=multitrack)
        alternate = generate_movie(folder / "reordered.mp4", reverse=True, multitrack=True) if multitrack else None
        different_default = (generate_movie(folder / "default-audio.mp4", multitrack=True, languages=("jpn", "deu"))
                             if args.track_defaults else None)
        with ThreadingHTTPServer(("127.0.0.1", args.port), EpisodesFixture) as server:
            server.video = movie
            server.reordered_video = alternate
            server.different_audio_default = args.track_defaults
            server.different_default_video = different_default
            server.track_carry = multitrack
            server.deny_seasons = args.deny_seasons
            server.series_details = args.series_details
            server.events = []
            server.event_lock = Lock()
            setting = "MOONFIN_EPISODE_BROWSER_FIXTURE_URL"
            if args.track_carry:
                setting = "MOONFIN_EPISODE_TRACK_CARRY_FIXTURE_URL"
            elif args.track_defaults:
                setting = "MOONFIN_EPISODE_TRACK_DEFAULT_FIXTURE_URL"
            print(f"{setting}=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
