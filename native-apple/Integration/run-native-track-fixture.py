#!/usr/bin/env python3
"""Serve a multitrack MP4 to exercise AVPlayer's selectable local media groups."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import subprocess
from threading import Lock
from tempfile import TemporaryDirectory
from urllib.parse import parse_qs, urlencode, urlsplit


ITEM = "11111111111111111111111111111111"
SOURCE = "native-track-source"
ALTERNATE = "native-track-alternate"
CHAPTER_STANDARD = "22222222222222222222222222222222"
CHAPTER_ALTERNATE = "33333333333333333333333333333333"
SESSION = "native-track-session"
TOKEN = "synthetic-native-track-token"
TITLE = {"Id": ITEM, "Name": "Native Track Fixture", "Type": "Movie", "RunTimeTicks": 450_000_000}


def fixture_media(folder):
    movie = folder / "tracks.mp4"
    captions = []
    for language, text in [("english", "English embedded caption"), ("french", "Bonjour")]:
        path = folder / f"{language}.srt"
        path.write_text(f"1\n00:00:03,000 --> 00:00:30,000\n{text}\n")
        captions.append(path)
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=12:duration=45",
        "-f", "lavfi", "-i", "sine=frequency=440:duration=45",
        "-f", "lavfi", "-i", "sine=frequency=880:duration=45",
        "-i", str(captions[0]), "-i", str(captions[1]),
        "-map", "0:v", "-map", "1:a", "-map", "2:a", "-map", "3:s", "-map", "4:s",
        "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=jpn",
        "-metadata:s:s:0", "language=eng", "-metadata:s:s:1", "language=fra",
        "-disposition:a:0", "default", "-disposition:a:1", "0",
        "-disposition:s:0", "0", "-disposition:s:1", "0",
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
        "-c:a", "aac", "-c:s", "mov_text", "-movflags", "+faststart", str(movie),
    ], check=True)
    return movie.read_bytes()


def fixture_renditions(folder, source=ALTERNATE):
    # Portable bitmap of BONJOUR, so this fixture can burn in the caption without libass.
    caption_rows = [
        "1110 0110 1001 0011 0110 1001 1110",
        "1001 1001 1101 0001 1001 1001 1001",
        "1001 1001 1101 0001 1001 1001 1001",
        "1110 1001 1011 0001 1001 1001 1110",
        "1001 1001 1011 0001 1001 1001 1010",
        "1001 1001 1001 1001 1001 1001 1001",
        "1110 0110 1001 0110 0110 0110 1001",
    ]
    caption = folder / "french-caption.pgm"
    pixels = bytes(255 if bit == "1" else 0 for row in caption_rows for bit in row)
    caption.write_bytes(f"P5\n{len(caption_rows[0])} {len(caption_rows)}\n255\n".encode() + pixels)
    commands = {
        "japanese-off.mp4": ["-map", "0:v:0", "-map", "0:a:1", "-c", "copy"],
        "french.mp4": ["-loop", "1", "-framerate", "12", "-i", caption.name, "-filter_complex",
                       "[1:v]scale=iw*3:ih*3:flags=neighbor[caption];"
                       "[0:v][caption]overlay=(W-w)/2:H-h-20:enable='between(t,3,30)'[video]",
                       "-map", "[video]", "-map", "0:a:0", "-c:v", "libx264", "-preset", "ultrafast",
                       "-pix_fmt", "yuv420p", "-c:a", "copy", "-shortest"],
    }
    renditions = {}
    query = urlencode({"api_key": TOKEN, "MediaSourceId": source, "PlaySessionId": SESSION})
    for name, arguments in commands.items():
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-i", "tracks.mp4", *arguments,
                        "-movflags", "+faststart", name], cwd=folder, check=True)
        prefix = Path(name).stem
        playlist = f"{prefix}.m3u8"
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-i", name, "-c", "copy", "-f", "hls",
                        "-hls_time", "3", "-hls_playlist_type", "vod", "-hls_segment_filename", f"{prefix}-%02d.ts",
                        playlist], cwd=folder, check=True)
        lines = (folder / playlist).read_text().splitlines()
        local_urls = []
        for line in lines:
            if line and not line.startswith("#"):
                renditions[line] = (folder / line).read_bytes()
                line += "?" + query
            local_urls.append(line)
        renditions[playlist] = ("\n".join(local_urls) + "\n").encode()
    return renditions


def fixture_progressive_delivery(folder):
    source = folder / "mixed-source.mkv"
    delivered = folder / "stream.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(folder / "tracks.mp4"),
        "-map", "0:v:0", "-map", "0:a:1", "-c:v", "libx265", "-preset", "ultrafast",
        "-x265-params", "pools=1:frame-threads=1:log-level=error", "-c:a", "truehd", "-ac", "6", "-strict", "-2", str(source),
    ], check=True)
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(source), "-c:v", "copy", "-tag:v", "hvc1",
        "-c:a", "aac", "-ac", "2", "-movflags", "+faststart", str(delivered),
    ], check=True)
    return delivered.read_bytes()


class Fixture(BaseHTTPRequestHandler):
    @property
    def title_chapters(self):
        return getattr(self.server, "title_chapters", False)

    @property
    def premiere_media(self):
        return getattr(self.server, "premiere_media", False)

    @property
    def premiere_tracks(self):
        return getattr(self.server, "premiere_tracks", False)

    @property
    def playback_information(self):
        return getattr(self.server, "playback_information", False)

    @property
    def standard_source(self):
        return CHAPTER_STANDARD if self.title_chapters else SOURCE

    @property
    def alternate_source(self):
        return CHAPTER_ALTERNATE if self.title_chapters else ALTERNATE

    def reply(self, status, body=b"", mime="application/json", headers=None):
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.end_headers()
        if self.command != "HEAD":
            try:
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def data(self, payload):
        self.reply(200, json.dumps(payload).encode())

    def log_request(self, code="-", size="-"):
        if self.playback_information:
            self.log_message('"%s %s %s" %s %s', self.command, urlsplit(self.path).path, self.request_version, code, size)
        else:
            super().log_request(code, size)

    def authorized(self):
        return f'Token="{TOKEN}"' in self.headers.get("Authorization", "")

    def serve_movie(self, media=None, mime="video/mp4"):
        if media is None:
            media = self.server.movie
        headers = {"Accept-Ranges": "bytes"}
        requested = self.headers.get("Range")
        match = re.fullmatch(r"bytes=(\d+)-(\d*)", requested or "")
        if not match:
            return self.reply(200, media, mime, headers)
        start = int(match[1])
        end = min(int(match[2]) if match[2] else len(media) - 1, len(media) - 1)
        if start > end:
            return self.reply(416, headers={"Content-Range": f"bytes */{len(media)}"})
        headers["Content-Range"] = f"bytes {start}-{end}/{len(media)}"
        self.reply(206, media[start:end + 1], mime, headers)

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if self.playback_information and route.path == "/fixture/playback-information":
            with self.server.playback_information_lock:
                return self.data({
                    "manifestReads": self.server.playback_information_manifest_reads,
                    "mediaReads": self.server.playback_information_media_reads,
                    "sessionReads": self.server.playback_information_session_reads,
                })
        if self.title_chapters and route.path == "/fixture/title-chapters":
            with self.server.chapter_lock:
                return self.data({"startReports": self.server.chapter_reports, "edlSources": self.server.chapter_edl_sources})
        if route.path == "/tracks.mp4":
            return self.serve_movie()
        if route.path == "/System/Info/Public":
            return self.data({"ServerName": "Native Track Fixture"})
        if (self.premiere_tracks or self.playback_information) and route.path.startswith(f"/Videos/{ITEM}/"):
            name = route.path.rsplit("/", 1)[-1]
            source = self.standard_source if self.playback_information else self.alternate_source
            rendition = self.server.renditions.get(name)
            if (rendition and query.get("api_key") == [TOKEN] and query.get("PlaySessionId") == [SESSION]
                    and query.get("MediaSourceId") == [source]):
                if self.playback_information:
                    with self.server.playback_information_lock:
                        if name == "master.m3u8":
                            self.server.playback_information_manifest_reads += 1
                        elif name == "stream.mp4":
                            self.server.playback_information_media_reads += 1
                mime = {".m3u8": "application/vnd.apple.mpegurl", ".mp4": "video/mp4"}.get(Path(name).suffix, "video/mp2t")
                return self.serve_movie(rendition, mime)
            return self.reply(422)
        if route.path == f"/Videos/{ITEM}/stream" and query.get("api_key") == [TOKEN]:
            expected_source = self.alternate_source if self.premiere_media else self.standard_source
            if query.get("PlaySessionId") == [SESSION] and query.get("MediaSourceId") == [expected_source]:
                return self.serve_movie()
        if not self.authorized():
            return self.reply(401)
        if self.playback_information and route.path == "/Sessions":
            with self.server.playback_information_lock:
                self.server.playback_information_session_reads += 1
            return self.data([])
        if self.title_chapters and route.path == f"/Plugins/Edl/ByItem/{ITEM}":
            source = query.get("mediaSourceId", [""])[0]
            with self.server.chapter_lock:
                self.server.chapter_edl_sources.append(source)
            return self.reply(200, b"18 24 0\n", "text/plain") if source == self.alternate_source else self.reply(422)
        if route.path == f"/Users/viewer/Items/{ITEM}":
            fields = set(query.get("Fields", [""])[0].split(","))
            if self.premiere_media and "Chapters" not in fields and not {"MediaSources", "MediaStreams"} <= fields:
                return self.reply(422)
            return self.data(self.premiere_title() if self.premiere_media else TITLE)
        if route.path == "/Users/viewer/Items" and query.get("SearchTerm") == [TITLE["Name"]]:
            return self.data({"Items": [TITLE], "TotalRecordCount": 1})
        if route.path.endswith("/Latest"):
            return self.data([])
        if route.path.startswith(("/Users/", "/Shows/", "/UserItems/")):
            return self.data({"Items": [], "TotalRecordCount": 0})
        self.reply(404)

    def do_POST(self):
        route = urlsplit(self.path).path
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or "{}")
        if route == "/Users/AuthenticateByName" and payload == {"Username": "viewer", "Pw": ""}:
            return self.data({"AccessToken": TOKEN, "User": {"Id": "viewer", "Name": "Viewer"}})
        if not self.authorized():
            return self.reply(401)
        if route == f"/Items/{ITEM}/PlaybackInfo":
            if self.playback_information and self.server.progressive_delivery:
                options = urlencode({"VideoCodec": "copy", "AudioCodec": "aac", "AudioStreamIndex": 1,
                                     "AllowAudioStreamCopy": "false", "TranscodeReasons": "ContainerNotSupported,AudioChannelsNotSupported"})
                return self.data({"PlaySessionId": SESSION, "MediaSources": [{
                    "Id": self.standard_source, "Container": "mkv", "SupportsDirectPlay": False,
                    "TranscodingUrl": f"/Videos/{ITEM}/stream.mp4?{options}", "RunTimeTicks": TITLE["RunTimeTicks"],
                    "MediaStreams": [{"Type": "Video", "Index": 0, "Codec": "hevc"},
                                     {"Type": "Audio", "Index": 1, "Codec": "truehd", "Channels": 6}],
                }]})
            if self.playback_information:
                options = urlencode({"VideoCodec": "h264,hevc", "AudioCodec": "eac3,aac",
                                     "TranscodeReasons": "ContainerNotSupported"})
                return self.data({"PlaySessionId": SESSION, "MediaSources": [{
                    "Id": self.standard_source, "Container": "mpegts", "SupportsDirectPlay": False,
                    "TranscodingUrl": f"/Videos/{ITEM}/master.m3u8?{options}", "RunTimeTicks": TITLE["RunTimeTicks"],
                    "MediaStreams": [{"Type": "Video", "Index": 0, "Codec": "h264"},
                                     {"Type": "Audio", "Index": 2, "Codec": "aac", "Channels": 1}],
                }]})
            if self.premiere_tracks:
                return self.play_track_choices(payload)
            source = self.alternate_source if self.premiere_media else self.standard_source
            if self.premiere_media and payload.get("MediaSourceId") != source:
                return self.reply(422)
            return self.data({"PlaySessionId": SESSION, "MediaSources": [{
                "Id": source, "Container": "mp4", "SupportsDirectPlay": True, "RunTimeTicks": TITLE["RunTimeTicks"],
            }]})
        if route in ("/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"):
            if self.title_chapters and route == "/Sessions/Playing":
                report = {"source": payload.get("MediaSourceId"), "position": payload.get("PositionTicks")}
                with self.server.chapter_lock:
                    self.server.chapter_reports.append(report)
                self.log_message("Chapter start %s", json.dumps(report))
            return self.reply(204)
        self.reply(404)

    def play_track_choices(self, payload):
        if (payload.get("MediaSourceId") != self.alternate_source or payload.get("EnableDirectPlay") is not False
                or payload.get("EnableDirectStream") is not False):
            return self.reply(422)
        audio, subtitle = payload.get("AudioStreamIndex"), payload.get("SubtitleStreamIndex")
        if audio == 2 and subtitle == -1 and "AlwaysBurnInSubtitleWhenTranscoding" not in payload:
            rendition = "japanese-off.m3u8"
        elif audio is None and subtitle == 4 and payload.get("AlwaysBurnInSubtitleWhenTranscoding") is True:
            rendition = "french.m3u8"
        else:
            return self.reply(422)
        return self.data({"PlaySessionId": SESSION, "MediaSources": [{
            "Id": self.alternate_source, "Container": "mp4", "SupportsDirectPlay": False,
            "TranscodingUrl": f"/Videos/{ITEM}/{rendition}", "RunTimeTicks": TITLE["RunTimeTicks"],
        }]})

    def premiere_title(self):
        video = {"Type": "Video", "Index": 0, "Codec": "h264", "Width": 320, "Height": 180, "RealFrameRate": 12}
        title = {**TITLE, "CommunityRating": 7.8, "CriticRating": 82, "MediaSources": [
            {"Id": self.standard_source, "Name": "Standard", "Container": "mp4", "Size": len(self.server.movie),
             "MediaStreams": [video, {"Type": "Audio", "Index": 1, "Codec": "aac", "Title": "Standard English",
                                       "Language": "eng", "Channels": 1}]},
            {"Id": self.alternate_source, "Name": "Alternate", "Container": "mp4", "Size": len(self.server.movie),
             "MediaStreams": [video, {"Type": "Audio", "Index": 2, "Codec": "aac", "Title": "Alternate Japanese",
                                       "Language": "jpn", "Channels": 1},
                              {"Type": "Subtitle", "Index": 3, "Codec": "mov_text", "Language": "eng"}]},
        ]}
        if self.premiere_tracks:
            title["MediaSources"][0]["MediaStreams"].append(
                {"Type": "Subtitle", "Index": 3, "Codec": "mov_text", "Title": "Standard English Captions", "Language": "eng"})
            title["MediaSources"][1]["MediaStreams"].insert(1,
                {"Type": "Audio", "Index": 1, "Codec": "aac", "Title": "Alternate English",
                 "Language": "eng", "Channels": 1, "IsDefault": True})
            title["MediaSources"][1]["MediaStreams"].append(
                {"Type": "Subtitle", "Index": 4, "Codec": "mov_text", "Title": "French Captions", "Language": "fra"})
            title["Chapters"] = [{"Name": "Opening", "StartPositionTicks": 0}]
        if self.title_chapters:
            title["UserData"] = {"PlaybackPositionTicks": 335_000_000}
            title["Chapters"] = [{"Name": "Default Opening", "StartPositionTicks": 0}]
            title["MediaSources"][0]["Chapters"] = [{"Name": "Standard Opening", "StartPositionTicks": 0}]
            title["MediaSources"][1]["Chapters"] = [
                {"Name": "Alternate Opening", "StartPositionTicks": 0},
                {"Name": "Inside the Edit", "StartPositionTicks": 200_000_007},
                {"Name": "After the Edit", "StartPositionTicks": 300_000_000},
            ]
        return title


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--premiere-media", action="store_true")
    parser.add_argument("--premiere-tracks", action="store_true")
    parser.add_argument("--title-chapters", action="store_true")
    playback = parser.add_mutually_exclusive_group()
    playback.add_argument("--playback-information", action="store_true")
    playback.add_argument("--playback-information-progressive", action="store_true")
    args = parser.parse_args()
    playback_information = args.playback_information or args.playback_information_progressive
    if playback_information and (args.premiere_media or args.premiere_tracks or args.title_chapters):
        parser.error("Use one playback information fixture on its own.")
    with TemporaryDirectory(prefix="moonfin-native-tracks-") as work:
        with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
            folder = Path(work)
            server.movie = fixture_media(folder)
            server.premiere_media = args.premiere_media or args.premiere_tracks or args.title_chapters
            server.premiere_tracks = args.premiere_tracks
            server.title_chapters = args.title_chapters
            server.playback_information = playback_information
            server.progressive_delivery = args.playback_information_progressive
            if playback_information:
                server.playback_information_lock = Lock()
                server.playback_information_manifest_reads = 0
                server.playback_information_media_reads = 0
                server.playback_information_session_reads = 0
                if server.progressive_delivery:
                    server.renditions = {"stream.mp4": fixture_progressive_delivery(folder)}
                else:
                    server.renditions = fixture_renditions(folder, SOURCE)
                    server.renditions["master.m3u8"] = server.renditions["japanese-off.m3u8"]
            if args.title_chapters:
                server.chapter_lock = Lock()
                server.chapter_reports = []
                server.chapter_edl_sources = []
            if args.premiere_tracks:
                source = CHAPTER_ALTERNATE if args.title_chapters else ALTERNATE
                server.renditions = fixture_renditions(folder, source)
            print(f"MOONFIN_NATIVE_TRACK_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
