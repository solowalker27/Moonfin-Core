#!/usr/bin/env python3
"""Play synthetic media and record the native sender's loopback Cast session."""

from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory
from threading import Lock
from urllib.parse import parse_qs, urlsplit


SHARED = run_path(Path(__file__).with_name("run-native-track-fixture.py"))
ITEM, TOKEN, SOURCE = (SHARED[key] for key in ("ITEM", "TOKEN", "SOURCE"))
CAST_SESSION = "fixture-cast-session"


class Fixture(SHARED["Fixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/fixture/cast-receipt":
            with self.server.lock:
                return self.data({"castNegotiations": self.server.negotiations, "loads": self.server.loads,
                                  "commands": self.server.commands})
        query = parse_qs(route.query)
        if route.path == f"/Videos/{ITEM}/stream" and query.get("PlaySessionId") == [CAST_SESSION]:
            if (query.get("api_key") != [TOKEN] or query.get("MediaSourceId") != [SOURCE]
                    or query.get("Static") != ["true"]):
                return self.reply(422)
            with self.server.lock:
                self.server.receiver_read = True
            return self.serve_movie()
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path not in (f"/Items/{ITEM}/PlaybackInfo", "/fixture/cast-load", "/fixture/cast-command"):
            return super().do_POST()
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or "{}")
        if path == f"/Items/{ITEM}/PlaybackInfo":
            if not self.authorized():
                return self.reply(401)
            profile = payload.get("DeviceProfile", {})
            if profile.get("Name") != "Moonfin Chromecast":
                return self.response(SHARED["SESSION"])
            h264 = next((entry for entry in profile.get("CodecProfiles", []) if entry.get("Codec") == "h264"), {})
            conditions = {entry["Property"]: entry["Value"] for entry in h264.get("Conditions", [])}
            if (profile.get("MaxStreamingBitrate") != 20_000_000 or conditions.get("VideoLevel") != "41"
                    or "10" in conditions.get("VideoProfile", "") or profile.get("SubtitleProfiles") != []
                    or payload.get("UserId") != "viewer" or payload.get("MediaSourceId") != SOURCE):
                return self.reply(422)
            with self.server.lock:
                self.server.negotiations += 1
            return self.response(CAST_SESSION)
        with self.server.lock:
            if path == "/fixture/cast-load":
                if set(payload) != {"receiver", "contentType", "position"} or payload["receiver"] != "fixture-receiver":
                    return self.reply(422)
                self.server.loads.append({**payload, "sawPlayableStream": self.server.receiver_read})
            else:
                command = payload.get("command")
                if command not in {"pause", "play", "seek", "stop"} or not self.server.loads:
                    return self.reply(422)
                if command == "seek" and not isinstance(payload.get("position"), (float, int)):
                    return self.reply(422)
                self.server.commands.append(command)
        self.reply(204)

    def response(self, session):
        self.data({"PlaySessionId": session, "MediaSources": [{
            "Id": SOURCE, "Container": "mp4", "SupportsDirectPlay": True,
            "RunTimeTicks": SHARED["TITLE"]["RunTimeTicks"],
        }]})


if __name__ == "__main__":
    with TemporaryDirectory(prefix="moonfin-cast-media-") as folder:
        media = SHARED["fixture_media"](Path(folder))
        with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
            server.movie = media
            server.lock = Lock()
            server.negotiations = 0
            server.receiver_read = False
            server.loads = []
            server.commands = []
            print(f"MOONFIN_CHROMECAST_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
            server.serve_forever()
