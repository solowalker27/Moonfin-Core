#!/usr/bin/env python3
"""Serve same-ID saved listening items through two independently authenticated Jellyfin origins."""

from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import re
from runpy import run_path
from threading import Lock
from urllib.parse import parse_qs, urlsplit

root = Path(__file__).parent
Base = run_path(root / "run-federated-search-fixture.py")["FixtureHandler"]
AUDIO = run_path(root / "run-audiobook-chapters-fixture.py")["media"](150)
ITEM = "shared-audio"
REFUSED = "refused-audio"
MARK = {"alpha": 170_000_000, "beta": 310_000_000}
FRESH_MARK = {"alpha": 210_000_000, "beta": 360_000_000}


def audio_item(server, item_id=ITEM, fresh=False):
    position = FRESH_MARK[server] if fresh else MARK[server]
    title = "Refused" if item_id == REFUSED else "Fresh" if fresh else "Listening"
    return {"Id": item_id, "Type": "Audio", "MediaType": "Audio", "Name": f"{server.title()} {title} Track",
            "RunTimeTicks": 150 * 10_000_000, "Artists": [f"{server.title()} Fixture Artist"],
            "UserData": {"PlaybackPositionTicks": position, "Played": False,
                         "LastPlayedDate": "2026-10-04T12:00:00Z" if server == "alpha" else "2026-10-03T12:00:00Z"}}


class ListeningFixture(Base):
    combined_home_activity = True
    lock = Lock()
    audio_origins = []
    details = []
    starts = []
    streams = []
    denied = []
    unexpected = []

    def log_request(self, code="-", size="-"):
        self.log_message('"%s %s" %s', self.command, urlsplit(self.path).path, code)

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/federated-listening/state":
            with self.lock:
                return self.reply({"audioOrigins": self.audio_origins, "details": self.details, "starts": self.starts,
                                   "streams": self.streams, "denied": self.denied, "unexpected": self.unexpected})
        stream = re.fullmatch(r"/(alpha|beta)/Audio/([^/]+)/stream", target.path)
        if stream:
            return self.serve_audio(stream[1], stream[2], parse_qs(target.query))
        target_parts = target.path.split("/", 2)
        if len(target_parts) == 3 and target_parts[1] in MARK:
            server, path = target_parts[1], "/" + target_parts[2]
            if path in {"/UserItems/Resume", "/Shows/NextUp", "/Users/fixture/Items/Latest"}:
                if not self.authorized(server):
                    return
                fields = parse_qs(target.query)
                if path == "/UserItems/Resume" and fields.get("MediaTypes") == ["Audio"]:
                    if not {"Artists", "AlbumArtist", "UserData"}.issubset(fields.get("Fields", [""])[0].split(",")):
                        return self.send_error(422)
                    with self.lock:
                        self.audio_origins.append(server)
                    titles = [audio_item(server)]
                    if server == "beta":
                        titles.append(audio_item(server, REFUSED))
                    return self.page(titles)
                return self.reply([]) if path.endswith("/Latest") else self.page([])
            detail = re.fullmatch(r"/(?:Users/fixture/)?Items/([^/]+)", path)
            if detail and detail[1] in {ITEM, REFUSED}:
                if not self.authorized(server):
                    return
                if detail[1] == REFUSED:
                    with self.lock:
                        self.denied.append(f"{server}:{detail[1]}")
                    return self.send_error(403)
                with self.lock:
                    self.details.append(f"{server}:{detail[1]}")
                return self.reply(audio_item(server, fresh=True))
        return super().do_GET()

    def do_HEAD(self):
        target = urlsplit(self.path)
        stream = re.fullmatch(r"/(alpha|beta)/Audio/([^/]+)/stream", target.path)
        if stream:
            return self.serve_audio(stream[1], stream[2], parse_qs(target.query))
        return self.send_error(404)

    def do_POST(self):
        target = urlsplit(self.path)
        event = re.fullmatch(r"/(alpha|beta)/(Items/[^/]+/PlaybackInfo|Sessions/Playing(?:/Progress|/Stopped)?)", target.path)
        if not event:
            return super().do_POST()
        server, path = event.groups()
        if not self.authorized(server):
            return
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or "{}")
        if path == f"Items/{ITEM}/PlaybackInfo" and server == "alpha":
            return self.reply({"MediaSources": [{"Id": "alpha-source", "Container": "wav",
                                                  "RunTimeTicks": 150 * 10_000_000, "SupportsDirectPlay": True}],
                               "PlaySessionId": "alpha-listening"})
        if path.startswith("Sessions/Playing") and server == "alpha" and payload.get("ItemId") == ITEM:
            if path == "Sessions/Playing":
                with self.lock:
                    self.starts.append({"origin": server, "item": ITEM, "ticks": payload.get("PositionTicks")})
            return self.reply({})
        with self.lock:
            self.unexpected.append(f"{server}:{path}")
        return self.send_error(422)

    def serve_audio(self, server, item, query):
        if (server != "alpha" or item != ITEM or query.get("api_key") != ["alpha-fixture-token"]
                or query.get("MediaSourceId") != ["alpha-source"] or query.get("PlaySessionId") != ["alpha-listening"]):
            with self.lock:
                self.unexpected.append(f"stream:{server}:{item}")
            return self.send_error(403)
        with self.lock:
            self.streams.append(f"{server}:{item}")
        data = AUDIO
        start, end = 0, len(data) - 1
        requested = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        if requested:
            start = int(requested[1])
            end = min(end, int(requested[2])) if requested[2] else end
            if start > end:
                return self.send_error(416)
        self.send_response(206 if requested else 200)
        self.send_header("Content-Type", "audio/wav")
        self.send_header("Content-Length", str(end - start + 1))
        self.send_header("Accept-Ranges", "bytes")
        if requested:
            self.send_header("Content-Range", f"bytes {start}-{end}/{len(data)}")
        self.end_headers()
        if self.command == "GET":
            self.wfile.write(data[start:end + 1])


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), ListeningFixture) as server:
        print(f"MOONFIN_FEDERATED_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
