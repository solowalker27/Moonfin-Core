#!/usr/bin/env python3
"""Play actual HLS under the stock-Silo room coordinator and a shifted source clock."""

from datetime import datetime, timedelta, timezone
import json
import re
import runpy
import subprocess
import tempfile
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

STAGE = runpy.run_path(str(Path(__file__).with_name("run-silo-watch-together-stage-fixture.py")))
LOBBY = STAGE["BASE"]
LOCK = STAGE["LOCK"]
STATE = STAGE["STATE"]
PREFIX = STAGE["PREFIX"]
SOURCE = STAGE["PREMIERE"]
SESSION = "room-profile-playback"
ROOT = f"/api/v2/playback/transcode/{SESSION}"
SOURCE_OFFSET = 40
TARGET = 45
CLOCK_OFFSET = timedelta(seconds=0.4)
STATE.update({"roomStarts": [], "roomStops": [], "playbackStarts": [], "attached": [], "readySample": None, "progressSample": None,
              "stopSamples": [], "media": set(), "foreignCommand": False, "clockSamples": 0,
              "transportRequests": [], "appliedRequests": [], "transport": None, "captions": False, "captionReads": []})


def server_time(extra=0):
    return (datetime.now(timezone.utc) + CLOCK_OFFSET + timedelta(seconds=extra)).isoformat(timespec="milliseconds")


class PlaybackFixture(STAGE["StageFixture"]):
    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/fixture/watch-together-enable-captions":
            with LOCK:
                STATE["captions"] = True
            return self.response(204)
        if target.path.startswith("/api/v2/stream/") and "/subtitles/" in target.path:
            with LOCK:
                if (not STATE["captions"] or not self.primary() or target.path != f"/api/v2/stream/{SESSION}/subtitles/2.vtt"
                        or parse_qs(target.query) != {"file_id": [SOURCE]} or not STATE["playbackStarts"] or STATE["stopSamples"]):
                    return self.reject("caption did not belong to the active host lease and file")
                STATE["captionReads"].append(2)
            return self.response(200, b"WEBVTT\n\n00:00:44.000 --> 00:01:05.000\nRoom English captions\n", "text/vtt")
        if target.path == "/fixture/watch-together-playback":
            with LOCK:
                receipt = {name: STATE[name] for name in ("hostID", "roomStarts", "roomStops", "ended", "playbackStarts", "attached", "readySample",
                            "progressSample", "stopSamples", "rejected", "foreignCommand", "clockSamples",
                            "transportRequests", "appliedRequests", "captionReads")}
                return self.json({**receipt, "media": sorted(STATE["media"])})
        if target.path == "/api/v2/playback/capabilities" and self.primary():
            return self.json({"allowed": True, "protocol_versions": [3], "installation_id": "fixture-install",
                              "features": ["fixed_media_file_v1", "watch_party_coordinator_v1"]})
        if target.path.startswith(ROOT + "/"):
            return self.stream_media(target)
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path.endswith("/member-state"):
            body = self.body()
            with LOCK:
                if (path != f'{PREFIX}/rooms/{STATE["hostID"]}/member-state' or not self.primary()
                        or self.headers.get("X-Room-Token") != "host-room-proof" or body != {"content_ids": [STAGE["TITLE"]]}):
                    return self.reject("wrong staged-title history authority")
            member = {"profile_id": "fixture-family", "state": "unseen"}
            return self.json({"members": [member], "items": [{"content_id": STAGE["TITLE"], "members": [member]}]})
        if path.startswith(PREFIX + "/rooms/") and path.endswith("/playback/start"):
            room_id = path.split("/")[-3]
            with LOCK:
                STATE["roomStarts"].append(room_id)
                if (not self.primary() or room_id != STATE["hostID"] or room_id not in STATE["stagedRooms"]
                        or int(self.headers.get("Content-Length", "0")) != 0):
                    return self.reject("unauthorized room start")
                return self.json({"room": self.room_snapshot(room_id, True, True), "room_access_token": "host-room-proof"})
        if path.startswith(PREFIX + "/rooms/") and path.endswith("/playback/stop"):
            room_id = path.split("/")[-3]
            with LOCK:
                if (not self.primary() or STATE["roomStarts"] != [room_id] or STATE["roomStops"]
                        or int(self.headers.get("Content-Length", "0")) != 0):
                    return self.reject("unauthorized room stop")
                STATE["roomStops"].append(room_id)
                return self.json({"room": self.room_snapshot(room_id, True, True), "room_access_token": "host-room-proof"})
        if path == "/api/v2/playback/start":
            body = self.body()
            with LOCK:
                expected = (self.primary() and STATE["roomStarts"] == [STATE["hostID"]] and body.get("file_id") == SOURCE
                            and body.get("profile_id") == "fixture-family" and body.get("allow_alternate_versions") is False
                            and body.get("protocol_version") == 3 and body.get("installation_id") == "fixture-install")
                if not expected:
                    return self.reject("incorrect profile or fixed file for local playback")
                STATE["playbackStarts"].append({"file": body["file_id"], "profile": body["profile_id"],
                                                "position": body.get("start_position")})
                plan = {"delivery": "server_transcode_hls", "effective_media_file_id": SOURCE,
                        "stream": {"url": f"{ROOT}/main.m3u8?st=room-hls", "container": "mpegts", "protocol": "hls"},
                        "timeline": {"player_start_seconds": 0, "timeline_offset_seconds": SOURCE_OFFSET}}
                if STATE["captions"]:
                    plan["subtitle"] = {"mode": "render", "inventory": [
                        {"track_id": f"file:{SOURCE}:subtitle:2", "combined_index": 2, "source": "external", "delivery": "sidecar",
                         "label": "Room English", "url": f"/api/v2/stream/{SESSION}/subtitles/2.vtt?file_id={SOURCE}"},
                        {"track_id": f"file:{SOURCE}:subtitle:3", "combined_index": 3, "source": "external", "delivery": "sidecar",
                         "label": "Wrong playback session", "url": f"/api/v2/stream/retired/subtitles/3.vtt?file_id={SOURCE}"},
                    ]}
                return self.json({"outcome": "playable", "session_id": SESSION, "playback_plan": plan}, 201)
        if path == f"/api/v2/playback/{SESSION}/progress":
            if not self.primary():
                with LOCK:
                    return self.reject("unscoped playback progress")
            self.body()
            return self.response(204)
        return super().do_POST()

    def do_DELETE(self):
        if urlsplit(self.path).path == f"/api/v2/playback/{SESSION}":
            body = self.body()
            with LOCK:
                if not self.primary() or body.get("installation_id") != "fixture-install" or not body.get("stop_id"):
                    return self.reject("unscoped playback stop")
                STATE["stopSamples"].append(body.get("position"))
                return self.response(204)
        return super().do_DELETE()

    def room_snapshot(self, room_id, host, connected=False):
        value = super().room_snapshot(room_id, host, connected)
        if host and room_id in STATE["roomStops"]:
            value.update({"phase": "lobby", "playback_state": "idle", "is_paused": True,
                          "selection_revision": 13, "generation": 5, "anchor_position_seconds": 0})
            return value
        if host and room_id in STATE["roomStarts"]:
            now_playing = STATE["readySample"] is not None
            value.update({"phase": "playing", "playback_state": "playing" if now_playing else "waiting",
                          "is_paused": not now_playing, "selection_revision": 12, "generation": 4 if now_playing else 3,
                          "anchor_position_seconds": TARGET if now_playing else 0, "anchor_updated_at": server_time()})
            if STATE["transport"]:
                command = STATE["transport"]
                value.update({"playback_state": command["state"], "is_paused": command["state"] != "playing",
                              "generation": 4 + len(STATE["transportRequests"]),
                              "anchor_position_seconds": command["position"]})
            if STATE["attached"]:
                value["attached_session_id"] = SESSION
            for member in value["members"]:
                member["lobby_ready"] = False
                if member["is_self"]:
                    member["is_ready"] = now_playing
        return value

    def socket_message(self, room_id, host, payload):
        received = json.loads(payload)
        kind = received.get("type")
        if kind == "ping":
            with LOCK:
                STATE["clockSamples"] += 1
            self.event({"type": "pong", "client_sent_at": received["client_sent_at"],
                        "server_received_at": server_time(), "server_sent_at": server_time()})
            return
        if kind == "lobby_ready":
            return super().socket_message(room_id, host, payload)
        if kind == "attach_session":
            with LOCK:
                session = received.get("session_id")
                if not host or room_id not in STATE["roomStarts"] or session != SESSION or not STATE["playbackStarts"]:
                    STATE["rejected"].append("foreign session attached")
                    return
                STATE["attached"].append(session)
                snapshot = self.room_snapshot(room_id, host, True)
                STATE["foreignCommand"] = True
            self.event({"type": "snapshot", "room": snapshot})
            self.transport("other-profile-session", "foreign-command", "seek", 50, "waiting")
            self.transport(SESSION, "initial-seek", "seek", TARGET, "waiting")
            return
        if kind == "transport_request":
            return self.transport_request(room_id, host, received)
        if kind not in {"state_report", "ready"}:
            with LOCK:
                STATE["rejected"].append("unknown room playback event")
            return
        with LOCK:
            if not host or room_id not in STATE["roomStarts"] or received.get("session_id") != SESSION or not STATE["attached"]:
                STATE["rejected"].append("foreign playback report")
                return
            if kind == "ready" or received.get("is_ready") is True:
                valid = (received.get("command_id") == "initial-seek" and received.get("is_paused") is True
                         and abs(received.get("position_seconds", 0) - TARGET) < 0.4 and STATE["media"])
                if not valid:
                    STATE["rejected"].append("ready before authoritative source seek and HLS media")
                    return
                if STATE["readySample"] is not None:
                    return
                STATE["readySample"] = received
                snapshot = self.room_snapshot(room_id, host, True)
            else:
                if (STATE["readySample"] is not None and received.get("command_id") == "authoritative-play"
                        and received.get("is_paused") is False and received.get("position_seconds", 0) > TARGET + 0.35
                        and STATE["progressSample"] is None):
                    STATE["progressSample"] = received
                command = STATE["transport"]
                if command and received.get("command_id") == command["id"]:
                    position = received.get("position_seconds", 0)
                    playing = command["state"] == "playing"
                    reached = position > command["position"] + 0.15 if playing else abs(position - command["position"]) < 0.4
                    if reached and received.get("is_paused") is (not playing) and command["id"] not in STATE["appliedRequests"]:
                        STATE["appliedRequests"].append(command["id"])
                return
        self.event({"type": "snapshot", "room": snapshot})
        self.transport(SESSION, "authoritative-play", "play", TARGET, "playing")

    def transport_request(self, room_id, host, message):
        with LOCK:
            requests = STATE["transportRequests"]
            states = [("pause", "paused", False), ("seek", "paused", True), ("play", "playing", True)]
            if not host or room_id != STATE["hostID"] or not STATE["attached"] or len(requests) >= len(states):
                STATE["rejected"].append("unscoped room transport request")
                return
            action, state, was_paused = states[len(requests)]
            position = message.get("position_seconds")
            if (set(message) != {"type", "action", "position_seconds", "is_paused"}
                    or message.get("action") != action or message.get("is_paused") is not was_paused
                    or type(position) not in (float, int) or not 43 <= position <= 62
                    or (action == "play" and abs(position - requests[-1]["position_seconds"]) >= 0.01)):
                STATE["rejected"].append(f"incorrect room transport for {action}: {message}")
                return
            requests.append(message)
            command = {"id": "room-" + action, "state": state, "position": position}
            STATE["transport"] = command
            snapshot = self.room_snapshot(room_id, host, True)
        self.event({"type": "snapshot", "room": snapshot})
        self.transport(SESSION, command["id"], action, position, state)

    def event(self, value):
        self.send_frame(1, json.dumps(value).encode())

    def transport(self, session, command, action, position, state):
        self.event({"type": "transport_command", "command": {
            "command_id": command, "session_id": session, "selection_revision": 12, "action": action,
            "position_seconds": position, "execute_at": server_time(0.15), "playback_state": state}})

    def stream_media(self, target):
        query = parse_qs(target.query)
        name = target.path.rsplit("/", 1)[-1]
        if (query != {"st": ["room-hls"], "token": ["fixture-access"]}
                or not re.fullmatch(r"main\.m3u8|segment[0-9]+\.ts", name)):
            return self.response(403)
        file = MEDIA / name
        if not file.is_file():
            return self.response(404)
        if name == "main.m3u8":
            manifest = "\n".join(line if line.startswith("#") or not line else line + "?st=room-hls&token=fixture-access"
                                 for line in file.read_text().splitlines()) + "\n"
            return self.response(200, manifest.encode(), "application/vnd.apple.mpegurl")
        with LOCK:
            STATE["media"].add(name)
        return self.response(200, file.read_bytes(), "video/mp2t")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="silo-room-hls-") as directory:
        MEDIA = Path(directory)
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=160x90:rate=24",
                        "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000", "-t", "25", "-c:v", "libx264",
                        "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-g", "24", "-sc_threshold", "0", "-c:a", "aac",
                        "-hls_time", "1", "-hls_list_size", "0", "-hls_flags", "independent_segments",
                        "-hls_segment_filename", str(MEDIA / "segment%03d.ts"), str(MEDIA / "main.m3u8")], check=True)
        main = LOBBY["BASE"]["main"]
        main.__globals__["Fixture"] = PlaybackFixture
        main()
