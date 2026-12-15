"""Loopback-only deterministic responses for a single stopped Plex HLS resource."""

import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Lock
from time import monotonic
from urllib.parse import parse_qs, urlsplit

TOKEN = "stock-plex-synthetic-viewer"
DEVICE = "plex-episode-browser"
TITLE = "81"
LOGICAL = "AE1B0439-E279-423E-9F3B-99EEACB07940"
ENCODER = "3CCD2979-A013-44F9-851C-801AE93B7B62"
HLS = "/video/:/transcode/universal"
PLAYLIST = b"#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\n00000.ts\n"
MODES = {
    "settles": (200, 404),
    "still-active": (200, 200),
    "unauthorized": (401,),
    "forbidden": (403,),
    "unavailable": (503,),
    "other-body": (200,),
    "already-absent": (404,),
    "stop-refused": (),
    "timeline-refused": (),
}


class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        url = urlsplit(self.path)
        parts = url.path.split("/", 2)
        if len(parts) != 3 or parts[1] not in MODES:
            self.send_error(404)
            return
        _, mode, route = parts
        route = "/" + route
        if route == "/fixture/state":
            with self.server.lock:
                payload = json.dumps(self.server.events[mode]).encode()
            self.reply(200, payload, "application/json")
            return
        query = parse_qs(url.query)
        if self.headers.get("X-Plex-Token") != TOKEN or self.headers.get("X-Plex-Client-Identifier") != DEVICE:
            self.record(mode, "invalid-auth", 403)
            self.send_error(403)
            return
        if route == "/:/timeline" and query == {
            "ratingKey": [TITLE], "key": [f"/library/metadata/{TITLE}"], "state": ["stopped"],
            "time": ["120000"], "duration": ["120000"], "X-Plex-Session-Identifier": [LOGICAL],
        }:
            code = 503 if mode == "timeline-refused" else 200
            self.record(mode, "timeline", code)
            self.reply(code)
            return
        if route == HLS + "/stop" and query == {"session": [ENCODER], "X-Plex-Session-Identifier": [ENCODER]}:
            code = 503 if mode == "stop-refused" else 200
            self.record(mode, "stop", code)
            self.reply(code)
            return
        if route != HLS + f"/session/{ENCODER}/base/index.m3u8" or query.get("X-Plex-Token") != [TOKEN]:
            self.record(mode, "invalid-resource", 403)
            self.send_error(403)
            return
        with self.server.lock:
            events = self.server.events[mode]
            reads = sum(row["action"] == "playlist" for row in events)
            if reads >= len(MODES[mode]) or [row["action"] for row in events[:2]] != ["timeline", "stop"]:
                code = 409
            else:
                code = MODES[mode][reads]
            events.append({"action": "playlist", "status": code, "recordedAt": monotonic()})
        body = b"<html>Not a playlist</html>" if mode == "other-body" else PLAYLIST
        self.reply(code, body if code == 200 else b"", "application/vnd.apple.mpegurl")

    def record(self, mode, action, status):
        with self.server.lock:
            self.server.events[mode].append({"action": action, "status": status, "recordedAt": monotonic()})

    def reply(self, code, body=b"", content_type="text/plain"):
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.lock = Lock()
        server.events = {mode: [] for mode in MODES}
        print(f"MOONFIN_PLEX_ENCODER_RELEASE_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
