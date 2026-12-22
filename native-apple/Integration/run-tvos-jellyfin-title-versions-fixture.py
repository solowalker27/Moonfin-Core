#!/usr/bin/env python3
"""Serve exact authorized Jellyfin title editions, track renditions, and source-time reports."""

import argparse
from array import array
import json
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
import signal
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock
from urllib.parse import parse_qs, urlsplit


SHARED = run_path(Path(__file__).with_name("run-native-track-fixture.py"))
TOKEN = SHARED["TOKEN"]
ITEM = SHARED["ITEM"]
USER = "viewer"
STANDARD = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
EXTENDED = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
RUNTIME = 450_000_000


def source(identifier, name, bitrate):
    return {"Id": identifier, "Name": name, "Container": "mp4", "Bitrate": bitrate,
            "SupportsDirectPlay": True, "RunTimeTicks": RUNTIME}


SOURCES = {STANDARD: source(STANDARD, "Theatrical Cut", 1_500_000),
           EXTENDED: source(EXTENDED, "Extended Cut", 2_500_000)}
TITLE = {"Id": ITEM, "Name": "Edition Showcase", "Type": "Movie", "MediaType": "Video",
         "Overview": "Two authorized cuts of the same feature.", "RunTimeTicks": RUNTIME,
         "MediaSources": list(SOURCES.values()), "UserData": {"PlaybackPositionTicks": 60_000_000}}
AUDIO = {
    STANDARD: [(1, "Theatrical English", "eng", 440), (13, "Theatrical German", "ger", 550)],
    EXTENDED: [(7, "Extended English", "eng", 660), (13, "Extended Japanese", "jpn", 880)],
}


SUBTITLES = {
    STANDARD: [(9, "Theatrical German Captions", "ger", False, "HALLO")],
    EXTENDED: [(9, "Extended French Captions", "fre", True, "BONJOUR"),
               (4, "Extended English Captions", "eng", False, "HELLO")],
}
CAPTION_GLYPHS = {
    "A": ("0110", "1001", "1001", "1111", "1001", "1001", "1001"),
    "B": ("1110", "1001", "1001", "1110", "1001", "1001", "1110"),
    "E": ("1111", "1000", "1000", "1110", "1000", "1000", "1111"),
    "H": ("1001", "1001", "1001", "1111", "1001", "1001", "1001"),
    "J": ("0011", "0001", "0001", "0001", "0001", "1001", "0110"),
    "L": ("1000", "1000", "1000", "1000", "1000", "1000", "1111"),
    "N": ("1001", "1101", "1101", "1011", "1011", "1001", "1001"),
    "O": ("0110", "1001", "1001", "1001", "1001", "1001", "0110"),
    "R": ("1110", "1001", "1001", "1110", "1010", "1001", "1001"),
    "U": ("1001", "1001", "1001", "1001", "1001", "1001", "0110"),
}


def encode_caption(folder, source_id, video, cue, *, color=None):
    # A portable bitmap keeps this real cue on the decoded video without libass or drawtext.
    rows = [" ".join(CAPTION_GLYPHS[letter][row] for letter in cue) for row in range(7)]
    pixels = bytes(255 if bit == "1" else 0 for row in rows for bit in row)
    bitmap = folder / f"{cue}.pgm"
    if color is None:
        bitmap.write_bytes(f"P5\n{len(rows[0])} 7\n255\n".encode() + pixels)
    else:
        bitmap = bitmap.with_suffix(".ppm")
        rgb = bytes(channel for pixel in pixels for channel in (color if pixel == 255 else (0, 0, 0)))
        bitmap.write_bytes(f"P6\n{len(rows[0])} 7\n255\n".encode() + rgb)
    input_video = folder / f"{source_id[0]}-caption-source.mp4"
    input_video.write_bytes(video)
    output_video = folder / f"{source_id[0]}-{cue}.mp4"
    caption_scale = 6 if color else 3
    caption_start = 5 if color else 8
    subprocess.run([
        "ffmpeg", "-nostdin", "-y", "-loglevel", "error", "-i", str(input_video),
        "-loop", "1", "-framerate", "24", "-i", str(bitmap), "-filter_complex",
        f"[1:v]scale=iw*{caption_scale}:ih*{caption_scale}:flags=neighbor[caption];"
        f"[0:v][caption]overlay=(W-w)/2:H-h-20:enable='between(t,{caption_start},33)'[video]",
        "-map", "[video]", "-map", "0:a:0", "-c:v", "libx264", "-preset", "ultrafast",
        "-pix_fmt", "yuv420p", "-c:a", "copy", "-shortest", "-movflags", "+faststart", str(output_video),
    ], check=True)
    return output_video.read_bytes()

def media(path, color, frequency):
    subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi", "-i",
                    f"color={color}:s=320x180:r=24", "-f", "lavfi", "-i",
                    f"sine=frequency={frequency}:sample_rate=44100", "-t", "45", "-c:v", "libx264", "-preset",
                    "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart", str(path)], check=True)
    return path.read_bytes()


def decoded_frequency(path):
    result = subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-ss", "2", "-i", str(path),
                             "-map", "0:a:0", "-t", "1", "-ac", "1", "-ar", "8000", "-f", "s16le", "-"],
                            check=True, stdout=subprocess.PIPE)
    samples = array("h")
    samples.frombytes(result.stdout)
    if len(samples) != 8000:
        raise RuntimeError("Expected one second of decoded mono audio")
    return sum(a <= 0 < b for a, b in zip(samples, samples[1:]))


class VersionsFixture(SHARED["Fixture"]):
    def authorized(self):
        return self.headers.get("Authorization", "").startswith("MediaBrowser ") and super().authorized()

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if route.path == "/fixture/title-versions":
            with self.server.lock:
                return self.data({"events": list(self.server.events)})
        if route.path == "/System/Info/Public":
            return self.data({"ServerName": "Jellyfin Editions Fixture"})
        if route.path in (f"/Videos/{ITEM}/stream", f"/Videos/{ITEM}/audio.mp4", f"/Videos/{ITEM}/subtitles.mp4"):
            source_id = query.get("MediaSourceId", [None])[0]
            session = query.get("PlaySessionId", [None])[0]
            audio = next(iter(query.get("AudioStreamIndex", [])), None)
            subtitle = next(iter(query.get("SubtitleStreamIndex", [])), None)
            index = int(audio) if audio is not None and audio.isdecimal() else None
            subtitle_index = int(subtitle) if subtitle is not None and (subtitle == "-1" or subtitle.isdecimal()) else None
            if route.path.endswith("/subtitles.mp4"):
                rendition = self.server.subtitle_media.get((source_id, index, subtitle_index))
                method = ["Encode"] if subtitle_index != -1 else None
                matches_route = "Static" not in query and query.get("SubtitleMethod") == method
            elif route.path.endswith("/audio.mp4"):
                rendition = self.server.audio_media.get((source_id, index))
                matches_route = "Static" not in query and subtitle is None
            else:
                rendition = self.server.versions.get(source_id)
                matches_route = query.get("Static") == ["true"] and audio is None and subtitle is None
            with self.server.lock:
                allowed = (matches_route and rendition is not None and query.get("api_key") == [TOKEN]
                           and self.server.sessions.get(session) == (source_id, index, subtitle_index))
                if allowed and self.command == "GET":
                    self.server.events.append({"event": "stream", "source": source_id, "session": session,
                                               "audio": index, "subtitle": subtitle_index,
                                               "frequency": self.server.audio_frequencies.get((source_id, index))})
            return self.serve_movie(rendition) if allowed else self.reply(401)
        if not self.authorized():
            return self.reply(401)
        if route.path == f"/Plugins/Edl/ByItem/{ITEM}":
            source_id = query.get("mediaSourceId", [None])[0]
            if source_id not in SOURCES:
                return self.reply(422)
            with self.server.lock:
                self.server.events.append({"event": "edl", "source": source_id})
            return self.reply(200, b"4 9 0\n", "text/plain") if source_id == EXTENDED else self.reply(404)
        if route.path == "/Users/Me":
            return self.data({"Id": USER, "Name": "Viewer"})
        if route.path == f"/Users/{USER}/Items/{ITEM}":
            return self.data(self.server.title)
        if route.path in (f"/Users/{USER}/Items", f"/Users/{USER}/Items/Resume", "/UserItems/Resume"):
            return self.data({"Items": [self.server.title], "TotalRecordCount": 1})
        if route.path == f"/Users/{USER}/Items/Latest":
            return self.data([self.server.title])
        return super().do_GET()

    def do_POST(self):
        route = urlsplit(self.path)
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or "{}")
        if route.path == "/Users/AuthenticateByName" and body == {"Username": USER, "Pw": ""}:
            return self.data({"AccessToken": TOKEN, "User": {"Id": USER, "Name": "Viewer"}})
        if not self.authorized():
            return self.reply(401)
        if route.path == f"/Items/{ITEM}/PlaybackInfo":
            source_id = body.get("MediaSourceId")
            audio = body.get("AudioStreamIndex")
            subtitle = body.get("SubtitleStreamIndex")
            if (source_id not in (None, *SOURCES) or body.get("UserId") != USER
                    or parse_qs(route.query).get("userId") != [USER]):
                return self.reply(422)
            if subtitle is not None:
                if ((source_id, audio, subtitle) not in self.server.subtitle_media
                        or body.get("EnableDirectPlay") is not False or body.get("EnableDirectStream") is not False
                        or body.get("AlwaysBurnInSubtitleWhenTranscoding", False) is not (subtitle != -1)):
                    return self.reply(422)
                video_codec = "copy" if subtitle == -1 else "h264"
                sources = [{**self.server.sources[source_id], "SupportsDirectPlay": False,
                            "TranscodingUrl": f"/Videos/{ITEM}/subtitles.mp4?VideoCodec={video_codec}&AudioCodec=aac"}]
            elif audio is None:
                if body.get("EnableDirectPlay") is not True:
                    return self.reply(422)
                sources = list(self.server.sources.values())
            else:
                if ((source_id, audio) not in self.server.audio_media or body.get("EnableDirectPlay") is not False
                        or body.get("EnableDirectStream") is not False):
                    return self.reply(422)
                sources = [{**self.server.sources[source_id], "SupportsDirectPlay": False,
                            "TranscodingUrl": f"/Videos/{ITEM}/audio.mp4?VideoCodec=copy&AudioCodec=aac"}]
            with self.server.lock:
                session = f"edition-playback-{len(self.server.sessions) + 1}"
                self.server.sessions[session] = (source_id or STANDARD, audio, subtitle)
                self.server.events.append({"event": "negotiate", "source": source_id, "session": session, "audio": audio, "subtitle": subtitle})
            return self.data({"PlaySessionId": session, "MediaSources": sources})
        events = {"/Sessions/Playing": "start", "/Sessions/Playing/Progress": "progress", "/Sessions/Playing/Stopped": "stop"}
        if route.path in events:
            source_id, session = body.get("MediaSourceId"), body.get("PlaySessionId")
            with self.server.lock:
                authorized = self.server.sessions.get(session)
                if authorized is None or authorized[0] != source_id or body.get("ItemId") != ITEM:
                    return self.reply(422)
                self.server.events.append({"event": events[route.path], "source": source_id, "session": session,
                                           "ticks": body.get("PositionTicks"), "audio": authorized[1], "subtitle": authorized[2]})
            return self.reply(204)
        return self.reply(404)


def main():
    def stop(signum, _):
        raise SystemExit(signum)

    signal.signal(signal.SIGTERM, stop)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--audio-tracks", action="store_true")
    parser.add_argument("--subtitle-tracks", action="store_true")
    parser.add_argument("--verify-audio", action="store_true", help="Decode and measure the authenticated audio renditions")
    parser.add_argument("--iphone-captions", action="store_true", help="Present colored exact and server-default subtitle renditions")
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-tv-title-versions-") as folder:
        scratch = Path(folder)
        with ThreadingHTTPServer(("127.0.0.1", 0), VersionsFixture) as server:
            server.versions = {}
            server.sources = {source_id: {**value} for source_id, value in SOURCES.items()}
            server.audio_media = {}
            server.audio_frequencies = {}
            if args.audio_tracks:
                for source_id, tracks in AUDIO.items():
                    server.sources[source_id]["MediaStreams"] = [
                        {"Type": "Audio", "Index": index, "DisplayTitle": title, "Language": language,
                         "Codec": "aac", "Channels": 1, "IsDefault": order == 0}
                        for order, (index, title, language, _) in enumerate(tracks)
                    ]
                    color = "navy" if source_id == STANDARD else "teal"
                    for index, _, _, frequency in tracks:
                        destination = scratch / f"{source_id[0]}-{index}.mp4"
                        server.audio_media[(source_id, index)] = media(destination, color, frequency)
                        if args.verify_audio:
                            measured = decoded_frequency(destination)
                            if abs(measured - frequency) > 1:
                                raise RuntimeError(f"The decoded authorized edition audio was {measured} Hz, expected {frequency} Hz")
                            server.audio_frequencies[(source_id, index)] = measured
                    server.versions[source_id] = server.audio_media[(source_id, tracks[0][0])]
                    if args.verify_audio:
                        server.audio_frequencies[(source_id, None)] = server.audio_frequencies[(source_id, tracks[0][0])]
            else:
                server.versions = {STANDARD: media(scratch / "theatrical.mp4", "navy", 440),
                                   EXTENDED: media(scratch / "extended.mp4", "teal", 880)}
            server.subtitle_media = {}
            caption_colors = {"BONJOUR": (245, 234, 12), "HELLO": (245, 15, 225), "HALLO": (30, 245, 245)} if args.iphone_captions else {}
            if args.subtitle_tracks:
                for source_id, tracks in SUBTITLES.items():
                    server.sources[source_id].setdefault("MediaStreams", []).extend(
                        {"Type": "Subtitle", "Index": index, "DisplayTitle": title, "Language": language,
                         "Codec": "srt" if external else "mov_text", "DeliveryMethod": "external" if external else "embed",
                         "IsTextSubtitleStream": True, "IsDefault": not external}
                        for index, title, language, external, _ in tracks
                    )
                    audio_renditions = {None: server.versions[source_id]}
                    audio_renditions.update((index, data) for (source, index), data in server.audio_media.items()
                                            if source == source_id)
                    for audio_index, data in audio_renditions.items():
                        server.subtitle_media[(source_id, audio_index, -1)] = data
                        for subtitle_index, _, _, _, cue in tracks:
                            server.subtitle_media[(source_id, audio_index, subtitle_index)] = encode_caption(
                                scratch, source_id, data, cue, color=caption_colors.get(cue))
                    if args.iphone_captions:
                        default_index = next(index for index, _, _, external, _ in tracks if not external)
                        server.versions[source_id] = server.subtitle_media[(source_id, None, default_index)]
            server.title = {**TITLE, "MediaSources": list(server.sources.values())}
            server.lock = Lock()
            server.sessions = {}
            server.events = []
            print(f"MOONFIN_TV_JELLYFIN_TITLE_VERSIONS=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
