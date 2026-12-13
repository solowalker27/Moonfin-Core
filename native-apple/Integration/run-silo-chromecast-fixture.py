#!/usr/bin/env python3
"""Exercise a profile-owned Silo Chromecast lease against a loopback server."""

import os
import runpy
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


NATIVE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
LOCAL = "fixture-session"
REOPENED = "fixture-reopened-session"
REMOTE = "fixture-cast-session"
OFFSET = 40
RECEIVER = "fixture-receiver"
MEDIA = f"/api/v2/playback/transcode/{REMOTE}/master.m3u8"
MANIFEST = b"#EXTM3U\n#EXT-X-TARGETDURATION:75\n#EXTINF:75,\nsegment.ts?st=cast-signed&token=fixture-access\n#EXT-X-ENDLIST\n"
REFUSE_LOCAL_STOP = os.environ.get("MOONFIN_SILO_FIXTURE_REFUSE_LOCAL_STOP") == "1"


class Fixture(NATIVE["Fixture"]):
    def cast_state(self):
        if not hasattr(self.server, "cast_state"):
            self.server.cast_state = {"starts": [], "loads": [], "commands": [], "reports": [], "reads": 0,
                                      "refusedStops": 0, "abortedReceiverStops": 0}
        return self.server.cast_state

    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/fixture/silo-cast-receipt":
            with self.server.state_lock:
                return self.json(self.cast_state())
        if route.path == f"/api/v2/stream/{REOPENED}":
            if parse_qs(route.query) != {"st": ["fixture-signed"], "token": ["fixture-access"]}:
                return self.response(401)
            return self.media()
        if route.path == MEDIA:
            if (parse_qs(route.query) != {"st": ["cast-signed"], "token": ["fixture-access"]}
                    or any(self.headers.get(name) for name in ("Authorization", "X-Profile-Id", "X-Profile-Token"))):
                return self.response(401)
            with self.server.state_lock:
                state = self.cast_state()
                if len(state["starts"]) != 2:
                    return self.response(422)
                state["reads"] += 1
            return self.response(200, MANIFEST, "application/vnd.apple.mpegurl")
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        fixture_paths = {"/fixture/cast-load", "/fixture/cast-command"}
        report_paths = {f"/api/v2/playback/{session}/progress" for session in (LOCAL, REMOTE, REOPENED)}
        if path != "/api/v2/playback/start" and path not in fixture_paths | report_paths:
            return super().do_POST()
        body = self.body()
        if path in fixture_paths:
            return self.cast_command(path, body)
        if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
            return self.response(401)
        if path in report_paths:
            return self.record_report(path.split("/")[-2], "progress", body)
        return self.start(body)

    def do_DELETE(self):
        path = urlsplit(self.path).path
        session = path.rsplit("/", 1)[-1]
        if session not in (LOCAL, REMOTE, REOPENED) or path != f"/api/v2/playback/{session}":
            return super().do_DELETE()
        body = self.body()
        if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
            return self.response(401)
        return self.record_report(session, "stop", body)

    def start(self, body):
        context = body.get("client_playback_context", {})
        device = context.get("device", {})
        remote = device.get("platform") == "chromecast"
        position = body.get("start_position")
        if (body.get("file_id") != "fixture-file" or body.get("installation_id") != "fixture-install"
                or body.get("profile_id") != "fixture-family" or body.get("protocol_version") != 3
                or type(position) not in (int, float) or not body.get("playback_attempt_id")):
            return self.response(422)
        if remote:
            deliveries = context.get("deliveries", {})
            hls = deliveries.get("hls", {})
            if (device != {"platform": "chromecast", "manufacturer": "Google"} or context.get("form_factor") != "tv"
                    or deliveries.get("progressive", {}).get("supported_on_device") is not False
                    or hls.get("supported_on_device") is not True or hls.get("video_codecs") != ["h264"]
                    or hls.get("audio_decode_codecs") != ["aac", "mp3"] or position < OFFSET):
                return self.response(422)
        elif device.get("platform") != "ios":
            return self.response(422)
        with self.server.state_lock:
            state = self.cast_state()
            reopened = REFUSE_LOCAL_STOP and not remote and len(state["starts"]) == 2 and state["abortedReceiverStops"] == 1
            if not reopened and len(state["starts"]) != int(remote):
                return self.response(422)
            session = REMOTE if remote else REOPENED if reopened else LOCAL
            state["starts"].append({"position": position, "file": body["file_id"], "receiver": remote, "session": session})
        stream = (f"{MEDIA}?st=cast-signed" if remote else f"/api/v2/stream/{session}?st=fixture-signed")
        return self.json({"outcome": "playable", "session_id": session, "playback_plan": {
            "delivery": "server_transcode_hls" if remote else "original_http",
            "stream": {"url": stream, "container": "hls" if remote else "mp4", "headers": {}},
            "effective_media_file_id": "fixture-file",
            "timeline": {"player_start_seconds": position - OFFSET if remote else 0,
                         "timeline_offset_seconds": OFFSET if remote else 60},
        }}, 201)

    def cast_command(self, path, body):
        with self.server.state_lock:
            state = self.cast_state()
            if path == "/fixture/cast-load":
                if (body.get("receiver") != RECEIVER or body.get("contentType") != "application/x-mpegURL"
                        or not state["reads"] or body.get("position") != state["starts"][-1]["position"] - OFFSET):
                    return self.response(422)
                state["loads"].append(body)
            else:
                if not state["loads"] or body.get("command") not in ("pause", "play", "seek", "stop"):
                    return self.response(422)
                state["commands"].append(body)
        return self.response(204)

    def record_report(self, session, event, body):
        with self.server.state_lock:
            state = self.cast_state()
            previous = [row for row in state["reports"] if row["session"] == session]
            if body.get("installation_id") != "fixture-install" or any(row["event"] == "stop" for row in previous):
                return self.response(422)
            if event == "stop" and not body.get("stop_id"):
                return self.response(422)
            if REFUSE_LOCAL_STOP and session == LOCAL and event == "stop":
                state["refusedStops"] += 1
                return self.json({"code": "fixture_stop_refused"}, 403)
            if session == REMOTE and event == "stop" and set(body) == {"installation_id", "stop_id"}:
                if not REFUSE_LOCAL_STOP or state["refusedStops"] != 1 or state["abortedReceiverStops"] or previous:
                    return self.response(422)
                state["abortedReceiverStops"] += 1
                return self.response(204)
            if session == REMOTE and (not state["loads"] or not any(row["session"] == LOCAL and row["event"] == "stop"
                                                                   for row in state["reports"])):
                return self.response(422)
            sequence = body.get("sequence")
            if type(sequence) is not int or sequence <= max((row["sequence"] for row in previous), default=0):
                return self.response(422)
            position = body.get("position")
            if type(position) not in (int, float) or position < OFFSET:
                return self.response(422)
            state["reports"].append({"session": session, "event": event, "position": position,
                                     "paused": body.get("is_paused") is True, "sequence": sequence})
        return self.response(204)


if __name__ == "__main__":
    main = NATIVE["main"]
    main.__globals__["Fixture"] = Fixture
    main()
