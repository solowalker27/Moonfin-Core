#!/usr/bin/env python3
"""Supply one real Latest item and authorized synthetic art for the native Top Shelf."""

import argparse
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
import re
from tempfile import TemporaryDirectory
from threading import Lock
from urllib.parse import parse_qs, urlencode, urlsplit
from uuid import UUID


TITLE = run_path(Path(__file__).with_name("run-tvos-title-links-fixture.py"))
SHELVES = run_path(Path(__file__).with_name("run-dvr-saved-shelves-fixture.py"))
IDENTIFIER = TITLE["COLD"]
TOKEN = TITLE["TOKEN"]
MOVIE = {**TITLE["item"](IDENTIFIER, "Fixture Top Shelf Movie"), "BackdropImageTags": ["fixture-top-shelf-art"]}
TITLE["TITLES"][IDENTIFIER] = MOVIE
WARM = TITLE["WARM"]
SECOND = {**TITLE["TITLES"][WARM], "BackdropImageTags": ["fixture-home-second-art"]}
SERIES = "66666666666666666666666666666666"
TITLE["TITLES"][SERIES] = {**TITLE["item"](SERIES, "Fixture Top Shelf Series"), "Type": "Series"}
IMAGE = SHELVES["primary_png"]((30, 160, 122))
SECOND_IMAGE = SHELVES["primary_png"]((41, 99, 198))


class TopShelfFixture(TITLE["Fixture"]):
    def do_GET(self):
        url = urlsplit(self.path)
        if url.path.startswith("/Videos/"):
            return self.serve_video(url, headers_only=False)
        if self.server.home_media_bar and url.path == f"/Items/{WARM}/Images/Backdrop/0":
            query = parse_qs(url.query)
            if query.get("ApiKey") != [TOKEN] or query.get("tag") != ["fixture-home-second-art"]:
                self.track("invalid", url.path)
                return self.data({}, 401)
            return self.send_artwork(SECOND_IMAGE)
        if url.path == f"/Items/{IDENTIFIER}/Images/Backdrop/0":
            query = parse_qs(url.query)
            image_url = {"tag": ["fixture-top-shelf-art"], "maxWidth": ["1280"], "maxHeight": ["720"]}
            auth = self.headers.get("Authorization", "")
            if query == image_url and auth.startswith("MediaBrowser ") and f'Token="{TOKEN}"' in auth:
                self.track("topShelfArtwork", IDENTIFIER)
            elif query != {"maxWidth": ["1200"], "quality": ["88"], "ApiKey": [TOKEN], "tag": ["fixture-top-shelf-art"]}:
                self.track("invalid", url.path)
                return self.data({}, 401)
            return self.send_artwork(IMAGE)
        if url.path.endswith("/Items/Latest") and f'Token="{TOKEN}"' in self.headers.get("Authorization", ""):
            if self.server.home_media_bar and parse_qs(url.query).get("Fields") == ["Overview,Genres,UserData,ProviderIds"]:
                return self.data([MOVIE, SECOND])
            return self.data([MOVIE])
        if url.path == f"/Users/{TITLE['VIEWER']}/Items/Resume" or url.path == "/UserItems/Resume":
            return self.page([TITLE["TITLES"][TITLE["ANCHOR"]]])
        super().do_GET()

    def send_artwork(self, image):
        self.send_response(200)
        self.send_header("Content-Type", "image/png")
        self.send_header("Content-Length", str(len(image)))
        self.end_headers()
        self.wfile.write(image)


    def do_HEAD(self):
        return self.serve_video(urlsplit(self.path), headers_only=True)

    def do_POST(self):
        url = urlsplit(self.path)
        if not self.server.device or not (url.path.endswith("/PlaybackInfo") or url.path.startswith("/Sessions/Playing")):
            return super().do_POST()
        authorization = self.headers.get("Authorization", "")
        if not authorization.startswith("MediaBrowser ") or f'Token="{TOKEN}"' not in authorization:
            self.track("invalid", url.path)
            return self.data({}, 401)
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
        if match := re.fullmatch(r"/Items/([^/]+)/PlaybackInfo", url.path):
            item = match[1]
            if (item not in (IDENTIFIER, WARM) or payload.get("UserId") != TITLE["VIEWER"]
                    or parse_qs(url.query).get("userId") != [TITLE["VIEWER"]]
                    or not payload.get("EnableDirectPlay")):
                self.track("invalid", url.path)
                return self.data({}, 403)
            self.track("playback", {"event": "negotiate", "item": item, "source": f"source-{item}"})
            return self.data({"PlaySessionId": f"session-{item}", "MediaSources": [
                {"Id": f"source-{item}", "Container": "mp4", "SupportsDirectPlay": True, "RunTimeTicks": 900_000_000}
            ]})
        item = payload.get("ItemId")
        if (item not in (IDENTIFIER, WARM) or payload.get("MediaSourceId") != f"source-{item}"
                or payload.get("PlaySessionId") != f"session-{item}"):
            self.track("invalid", url.path)
            return self.data({}, 422)
        event = {"/Sessions/Playing": "start", "/Sessions/Playing/Stopped": "stop"}.get(url.path)
        if event:
            self.track("playback", {"event": event, "item": item, "source": f"source-{item}"})
        return self.data({})

    def serve_video(self, url, headers_only):
        match = re.fullmatch(r"/Videos/([^/]+)/stream", url.path)
        if not self.server.video or not match:
            return self.send_error(404)
        item = match[1]
        query = parse_qs(url.query)
        if (item not in (IDENTIFIER, WARM) or query.get("api_key") != [TOKEN]
                or query.get("Static") != ["true"] or query.get("MediaSourceId") != [f"source-{item}"]
                or query.get("PlaySessionId") != [f"session-{item}"]):
            self.track("invalid", url.path)
            return self.send_error(403)
        video = self.server.video
        size = len(video)
        start, end = 0, size - 1
        interval = self.headers.get("Range")
        if interval:
            byte_range = re.fullmatch(r"bytes=(\d+)-(\d*)", interval)
            if not byte_range:
                return self.send_error(416)
            start = int(byte_range[1])
            if byte_range[2]:
                end = min(end, int(byte_range[2]))
            if start > end:
                return self.send_error(416)
        self.send_response(206 if interval else 200)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Content-Length", str(end - start + 1))
        self.send_header("Accept-Ranges", "bytes")
        if interval:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        if not headers_only:
            self.track("streams", item)
            try:
                self.wfile.write(video[start:end + 1])
            except (BrokenPipeError, ConnectionResetError):
                pass


def play_links(address):
    def scoped(item, *, server=address, viewer=TITLE["VIEWER"]):
        return "moonfin://play?" + urlencode({"id": item, "serverId": server, "userId": viewer})

    return {
        "play-warm": scoped(WARM),
        "play-while-playing": scoped(WARM),
        "play-denied": scoped(TITLE["DENIED"]),
        "play-wrong-item": scoped(TITLE["WRONG"]),
        "play-other-viewer": scoped(WARM, viewer=TITLE["OTHER"]),
        "play-other-server": scoped(WARM, server=address + "/elsewhere"),
        "play-series": scoped(SERIES),
        "play-missing-scope": f"moonfin://play?id={WARM}",
        "play-duplicate": scoped(WARM) + f"&id={IDENTIFIER}",
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", type=UUID, help="Run Play tests on a dedicated simulator.")
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--home-media-bar", action="store_true", help="Supply two authorized Home Banner titles.")
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-topshelf-video-") as scratch:
        video = None
        if args.device:
            fixture = run_path(Path(__file__).with_name("run-episode-browser-fixture.py"))
            video = fixture["generate_movie"](Path(scratch) / "topshelf.mp4", duration=90)
        with ThreadingHTTPServer(("127.0.0.1", args.port), TopShelfFixture) as server:
            server.lock = Lock()
            server.device = str(args.device).upper() if args.device else None
            server.video = video
            server.home_media_bar = args.home_media_bar
            address = f"http://127.0.0.1:{server.server_port}"
            server.links = play_links(address) if server.device else {}
            server.receipt = {key: [] for key in ("links", "details", "invalid", "writes", "topShelfArtwork", "playback", "streams")}
            print(address, flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
