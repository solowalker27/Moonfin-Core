#!/usr/bin/env python3
"""Negotiate synthetic Jellyfin sources and record authenticated playback handoffs."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock
from urllib.parse import parse_qs, urlsplit


TOKEN = "synthetic-aether-token"
ORDINARY = "11111111111111111111111111111111"
EDITED = "22222222222222222222222222222222"
SOURCE = "33333333333333333333333333333333"
ALTERNATE = "44444444444444444444444444444444"
DIRECT_SESSION = {ORDINARY: "fixture-play-session", EDITED: "fixture-edited-probe"}
EDITED_NATIVE = "fixture-edited-native"
TITLE = {"Id": ORDINARY, "Name": "Fixture Matroska", "Type": "Movie", "RunTimeTicks": 180_000_000}
EVENTS = {
    "/Sessions/Playing": "start",
    "/Sessions/Playing/Progress": "progress",
    "/Sessions/Playing/Stopped": "stop",
}


class Fixture(BaseHTTPRequestHandler):
    def authorized(self):
        return f'Token="{TOKEN}"' in self.headers.get("Authorization", "")

    def reply(self, status, data=b"", mime="application/json", headers=None):
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(data)))
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        if self.command != "HEAD":
            try:
                self.wfile.write(data)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def json(self, status, payload):
        self.reply(status, json.dumps(payload).encode())

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        target = urlsplit(self.path)
        fields = target.path.strip("/").split("/")
        query = parse_qs(target.query)
        if target.path == "/System/Info/Public":
            return self.json(200, {"ServerName": "Compatibility Fixture"})
        if self.authorized():
            if target.path == f"/Users/viewer/Items/{ORDINARY}":
                return self.json(200, TITLE)
            if target.path == "/Users/viewer/Items" and query.get("SearchTerm") == [TITLE["Name"]]:
                return self.json(200, {"Items": [TITLE], "TotalRecordCount": 1})
            if target.path.endswith("/Latest"):
                return self.json(200, [])
            if target.path.startswith(("/Users/", "/Shows/", "/UserItems/")):
                return self.json(200, {"Items": [], "TotalRecordCount": 0})
        if target.path == "/fixture/state":
            items = query.get("item", [""])
            with self.server.lock:
                state = self.server.items.get(items[0])
                if state is not None:
                    return self.json(200, state)
            return self.reply(404)
        if len(fields) == 4 and fields[:3] == ["Plugins", "Edl", "ByItem"]:
            if not self.authorized():
                return self.reply(401)
            item = fields[3]
            if item not in self.server.items:
                return self.reply(404)
            source = query.get("mediaSourceId", [""])[0]
            with self.server.lock:
                self.server.items[item]["editChecks"].append(source)
            if item == EDITED and source == SOURCE:
                return self.reply(200, b"1 2 0\n4 6 1\n", "text/plain")
            return self.reply(404)
        if len(fields) != 3 or fields[0] != "Videos" or fields[1] not in self.server.items:
            return self.reply(404)
        item = fields[1]
        if fields[2] == "stream":
            session = DIRECT_SESSION[item]
            content, mime = self.server.matroska, "video/x-matroska"
        elif item == EDITED and fields[2] == "transcoded.mp4":
            session = EDITED_NATIVE
            content, mime = self.server.mp4, "video/mp4"
        else:
            return self.reply(404)
        if query.get("api_key") != [TOKEN] or query.get("PlaySessionId") != [session]:
            return self.reply(401)
        if fields[2] == "stream" and self.command == "GET":
            with self.server.lock:
                self.server.items[item]["mediaFetches"] += 1
        self.serve_media(content, mime)

    def serve_media(self, media, mime):
        headers = {"Accept-Ranges": "bytes"}
        match = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        if not match:
            return self.reply(200, media, mime, headers)
        start = int(match[1])
        end = min(int(match[2]) if match[2] else len(media) - 1, len(media) - 1)
        if start > end:
            return self.reply(416, headers={"Content-Range": f"bytes */{len(media)}"})
        headers["Content-Range"] = f"bytes {start}-{end}/{len(media)}"
        self.reply(206, media[start:end + 1], mime, headers)

    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or "{}")
        path = urlsplit(self.path).path
        if path == "/Users/AuthenticateByName" and data == {"Username": "viewer", "Pw": ""}:
            return self.json(200, {"AccessToken": TOKEN, "User": {"Id": "viewer", "Name": "Viewer"}})
        if not self.authorized():
            return self.reply(401)
        fields = path.strip("/").split("/")
        if len(fields) == 3 and fields[0] == "Items" and fields[2] == "PlaybackInfo":
            if fields[1] not in self.server.items:
                return self.reply(404)
            return self.negotiate(fields[1], data)
        event = EVENTS.get(path)
        item = data.get("ItemId")
        if not event or item not in self.server.items:
            return self.reply(404)
        with self.server.lock:
            self.server.items[item]["events"].append({
                "event": event, "session": data.get("PlaySessionId"), "source": data.get("MediaSourceId"),
                "method": data.get("PlayMethod"), "ticks": data.get("PositionTicks"), "paused": data.get("IsPaused"),
            })
        self.reply(204)

    def do_DELETE(self):
        target = urlsplit(self.path)
        if self.authorized() and target.path == "/Videos/ActiveEncodings":
            return self.reply(204)
        self.reply(404)

    def negotiate(self, item, data):
        profiles = data.get("DeviceProfile", {}).get("DirectPlayProfiles", [])
        can_direct = any(
            "mkv" in value.get("Container", "").split(",")
            and "h264" in value.get("VideoCodec", "").split(",")
            and "aac" in value.get("AudioCodec", "").split(",")
            for value in profiles
        )
        with self.server.lock:
            state = self.server.items[item]
            state["matroskaProfiles"].append(can_direct)
            state["requestedSources"].append(data.get("MediaSourceId", ""))
        source = {"Id": SOURCE, "SupportsDirectPlay": can_direct, "RunTimeTicks": 180_000_000, "Container": "mkv"}
        session = DIRECT_SESSION[item]
        if item == EDITED and not can_direct:
            session = EDITED_NATIVE
            source["TranscodingUrl"] = f"/Videos/{EDITED}/transcoded.mp4"
            # A different default ordering catches a second negotiation that lost the selected version.
            return self.json(200, {"PlaySessionId": session,
                                   "MediaSources": [{"Id": ALTERNATE, "SupportsDirectPlay": False}, source]})
        return self.json(200, {"PlaySessionId": session, "MediaSources": [source]})


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--video-timeline", action="store_true",
                        help="Use a longer compatibility stream while retaining the provider’s original duration metadata")
    args = parser.parse_args()
    demo = Path(__file__).resolve().parents[1] / "Resources" / "Demo.mp4"
    with TemporaryDirectory(prefix="moonfin-aether-matroska.") as folder:
        matroska = Path(folder) / "clip.mkv"
        inputs = ["-stream_loop", "10"] if args.video_timeline else []
        limit = ["-t", "180"] if args.video_timeline else []
        subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", *inputs, "-i", str(demo),
                        *limit, "-c", "copy", str(matroska)], check=True)
        with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
            server.matroska = matroska.read_bytes()
            server.mp4 = demo.read_bytes()
            server.lock = Lock()
            server.items = {item: {"events": [], "mediaFetches": 0, "matroskaProfiles": [],
                                   "requestedSources": [], "editChecks": []} for item in (ORDINARY, EDITED)}
            key = "MOONFIN_AETHER_TIMELINE_FIXTURE_URL" if args.video_timeline else "MOONFIN_AETHER_COMPATIBILITY_FIXTURE_URL"
            print(f"{key}=http://127.0.0.1:{server.server_address[1]}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
