#!/usr/bin/env python3
"""Run two authenticated Silo members against separate windows of the same real HLS source."""

from datetime import datetime, timedelta, timezone
import json
import re
import runpy
import subprocess
import tempfile
import uuid
from pathlib import Path
from threading import Event, Lock
from urllib.parse import parse_qs, urlsplit

LOBBY = runpy.run_path(str(Path(__file__).with_name("run-silo-watch-together-fixture.py")))
BASE = LOBBY["BASE"]
PREFIX = LOBBY["PREFIX"]
LOCK = LOBBY["LOCK"]
FILE = "301"
TITLE = "movie-fixture"
POSITION = 45
PAUSE_POSITION = 47
PROFILES = {"host": "fixture-family", "guest": "fixture-viewer"}
PINS = {"host": "1234", "guest": "2468"}
OFFSETS = {"host": 40, "guest": 38}
STATE = {"room": None, "selected": False, "phase": "lobby", "playback": "idle", "generation": 1, "revision": 11,
         "position": 0, "anchor": None, "tickets": {}, "channels": {}, "roomStarts": [], "opened": {},
         "attached": {}, "readiness": {}, "progress": {}, "paused": {}, "media": {}, "released": {},
         "rejected": [], "foreign": [], "requests": [], "acknowledged": {},
         "guestControls": False, "pending": None, "command": None, "roomStops": [], "openedEpochs": {},
         "releaseAttempts": {}, "releaseGates": {}, "staleCommands": [], "staleReports": []}


def server_time(delay=0):
    return (datetime.now(timezone.utc) + timedelta(seconds=0.4 + delay)).isoformat(timespec="milliseconds")


class PairFixture(LOBBY["Fixture"]):
    def __init__(self, *args, **kwargs):
        self.frame_lock = Lock()
        super().__init__(*args, **kwargs)

    def account(self):
        return next((role for role in PROFILES if self.headers.get("Authorization") == "Bearer " + role + "-access"), None)

    def profile(self):
        account = self.account()
        if (account and self.headers.get("X-Profile-Id") == PROFILES[account]
                and self.headers.get("X-Profile-Token") == account + "-pin-proof"):
            return account
        return None

    def reject_pair(self, reason):
        STATE["rejected"].append(reason)
        return self.response(403)

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path
        if path == "/fixture/watch-together-pair":
            with LOCK:
                keys = ("roomStarts", "opened", "attached", "readiness", "progress", "paused", "released", "rejected", "foreign",
                        "requests", "acknowledged", "roomStops", "openedEpochs", "releaseAttempts",
                        "staleCommands", "staleReports")
                media = {role: sorted(files) for role, files in STATE["media"].items()}
                return self.json({**{key: STATE[key] for key in keys}, "media": media})
        if path == "/fixture/watch-together-guest-controls":
            with LOCK:
                STATE["guestControls"] = True
                STATE["generation"] += 1
                events = self.snapshot_events()
            self.emit(events)
            return self.response(204)
        if path == "/fixture/watch-together-transport":
            with LOCK:
                request = STATE["pending"]
                if request is None:
                    return self.reject_pair("No pending transport request")
                action, position, playback, command_id = request
                STATE.update({"playback": playback, "position": position, "anchor": server_time(0.20),
                              "generation": STATE["generation"] + 1, "pending": None, "command": request})
                events = self.transport_events(command_id, action, position)
            self.emit(events)
            return self.response(204)
        if path == "/fixture/watch-together-hold-releases":
            with LOCK:
                STATE["releaseGates"] = {session["session"]: Event() for session in STATE["opened"].values()}
            return self.response(204)
        if path.startswith("/fixture/watch-together-release-"):
            role = path.rsplit("-", 1)[-1]
            with LOCK:
                gate = STATE["releaseGates"].get(role + "-playback")
                if gate is None:
                    return self.reject_pair("Unknown fixture release")
                gate.set()
            return self.response(204)
        if path == "/fixture/watch-together-stale-command":
            with LOCK:
                if len(STATE["roomStarts"]) != 2 or len(STATE["progress"]) != 2:
                    return self.reject_pair("Replayed transport before both players advanced")
                events = []
                for role, channel in STATE["channels"].items():
                    session = STATE["attached"][role]
                    command = self.transport_command(session, "stale-pause", "pause", 52, "paused", server_time())
                    command["command"]["selection_revision"] = STATE["revision"] - 2
                    STATE["staleCommands"].append(role)
                    events.append((channel, command))
            self.emit(events)
            return self.response(204)
        if path == "/api/v2/profiles" and (role := self.account()):
            return self.json({"items": [{"id": PROFILES[role], "name": role.title(), "has_pin": True, "is_primary": True}]})
        if path.startswith(PREFIX + "/rooms/") and path.endswith("/ws"):
            return self.open_socket(target)
        if path == PREFIX + "/capabilities" and self.profile():
            return self.json({"state": "available", "allowed": True, "socket_protocol": "silo.room.v2",
                              "staged_selection": True, "lobby_ready": True, "stop_playback": True})
        if path == f"/api/v2/catalog/items/{TITLE}" and self.profile():
            return self.json({"content_id": TITLE, "type": "movie", "title": "Shared Movie", "year": 2026,
                              "versions": [{"file_id": FILE, "file_name": "Same Edition.mp4"}]})
        if path == "/api/v2/playback/capabilities" and self.profile():
            return self.json({"allowed": True, "protocol_versions": [3], "installation_id": "pair-install",
                              "features": ["fixed_media_file_v1", "watch_party_coordinator_v1"]})
        if path.startswith("/api/v2/playback/transcode/"):
            return self.media(target)
        with LOCK:
            return self.reject_pair(path)

    def do_POST(self):
        path = urlsplit(self.path).path
        body = self.body()
        if path == "/api/v2/auth/login":
            role = body.get("username")
            if role not in PROFILES or body.get("password") != "fixture-password":
                return self.response(401)
            return self.json({"access_token": role + "-access", "refresh_token": role + "-refresh", "expires_in": 3600,
                              "user": {"id": role + "-account", "username": role}})
        if path.startswith("/api/v2/profiles/") and path.endswith("/verify-pin"):
            role = self.account()
            if role and path.split("/")[-2] == PROFILES[role] and body == {"pin": PINS[role]}:
                return self.json({"valid": True, "profile_token": role + "-pin-proof"})
            return self.response(403)

        role = self.profile()
        with LOCK:
            if role is None:
                return self.reject_pair("Unscoped " + path)
            if path == PREFIX + "/rooms":
                if role != "host" or body.get("selection_mode") != "host_pick":
                    return self.reject_pair("Non-host create")
                STATE["room"] = str(uuid.UUID(body["room_id"]))
                return self.json(self.access(role), 201)
            if path == PREFIX + "/join":
                if role != "guest" or not STATE["room"] or body != {"code": "PAIR1234"}:
                    return self.reject_pair("Wrong room join")
                return self.json(self.access(role))
            if path == f'{PREFIX}/rooms/{STATE["room"]}/ws-ticket':
                if self.headers.get("X-Room-Token") != role + "-room-proof":
                    return self.reject_pair("Wrong member room proof")
                ticket = uuid.uuid4().hex
                STATE["tickets"][ticket] = (STATE["room"], role)
                return self.json({"ticket": ticket, "protocol": "silo.room.v2", "expires_in": 30, "max_connection_seconds": 300})
            if path == f'{PREFIX}/rooms/{STATE["room"]}/playback/start':
                if (role != "host" or not STATE["selected"] or STATE["phase"] != "lobby"
                        or int(self.headers.get("Content-Length", "0")) != 0
                        or (STATE["roomStarts"] and "host-playback" not in STATE["released"])):
                    return self.reject_pair("Unapproved or overlapping room start")
                STATE["roomStarts"].append(role)
                STATE.update({"phase": "playing", "playback": "waiting", "generation": STATE["generation"] + 1,
                              "revision": STATE["revision"] + 1, "position": 0, "anchor": server_time()})
                events = self.snapshot_events()
                answer = self.access(role)
            elif path == f'{PREFIX}/rooms/{STATE["room"]}/playback/stop':
                if (role != "host" or STATE["phase"] != "playing" or STATE["roomStops"]
                        or int(self.headers.get("Content-Length", "0")) != 0):
                    return self.reject_pair("Non-host, stale, or duplicate room stop")
                STATE["roomStops"].append(role)
                STATE.update({"phase": "lobby", "playback": "idle", "generation": STATE["generation"] + 1,
                              "revision": STATE["revision"] + 1, "position": 0, "anchor": server_time(), "opened": {},
                              "attached": {}, "readiness": {}, "progress": {}, "media": {}, "command": None, "pending": None})
                events = self.snapshot_events()
                answer = self.access(role)
            elif path == "/api/v2/playback/start":
                if (STATE["phase"] != "playing" or role in STATE["opened"] or body.get("file_id") != FILE
                        or body.get("profile_id") != PROFILES[role] or body.get("allow_alternate_versions") is not False
                        or body.get("installation_id") != "pair-install"
                        or (len(STATE["roomStarts"]) > 1 and role + "-playback" not in STATE["released"])):
                    return self.reject_pair("Wrong per-profile fixed-file playback request or a prior active lease")
                session = self.session_id(role)
                STATE["opened"][role] = {"session": session, "fileID": body["file_id"], "profileID": body["profile_id"]}
                STATE["openedEpochs"][session] = STATE["revision"]
                return self.json({"outcome": "playable", "session_id": session, "playback_plan": {
                    "delivery": "server_transcode_hls", "effective_media_file_id": FILE,
                    "stream": {"url": f"/api/v2/playback/transcode/{session}/main.m3u8?st={role}-hls",
                               "container": "mpegts", "protocol": "hls"},
                    "timeline": {"player_start_seconds": 0, "timeline_offset_seconds": OFFSETS[role]}}}, 201)
            elif path == f"/api/v2/playback/{self.session_id(role)}/progress":
                return self.response(204)
            else:
                return self.reject_pair(path)
        self.emit(events)
        return self.json(answer)

    def do_PUT(self):
        path = urlsplit(self.path).path
        body = self.body()
        with LOCK:
            if (self.profile() != "host" or path != f'{PREFIX}/rooms/{STATE["room"]}/staged-selection'
                    or body != {"content_id": TITLE, "file_id": FILE}):
                return self.reject_pair("Wrong selection or participant")
            STATE["selected"] = True
            STATE["generation"] += 1
            events = self.snapshot_events()
            answer = self.access("host")
        self.emit(events)
        return self.json(answer)

    def do_DELETE(self):
        path = urlsplit(self.path).path
        role = self.profile()
        with LOCK:
            if role == "host" and path == f'{PREFIX}/rooms/{STATE["room"]}':
                STATE["phase"] = "ended"
                return self.response(204)
            session = path.rsplit("/", 1)[-1]
            if (not role or path != f"/api/v2/playback/{session}" or session not in STATE["openedEpochs"]
                    or session not in {role + "-playback", role + "-playback-replay"}):
                return self.reject_pair("Foreign playback stop")
            if session in STATE["releaseAttempts"]:
                return self.reject_pair("Playback lease stopped twice")
            body = self.body()
            if body.get("installation_id") != "pair-install" or not body.get("stop_id"):
                return self.reject_pair("Wrong playback cleanup scope")
            STATE["releaseAttempts"][session] = role
            gate = STATE["releaseGates"].get(session)
        if gate is not None and not gate.wait(timeout=25):
            return self.response(503)
        with LOCK:
            STATE["released"][session] = role
        return self.response(204)

    @staticmethod
    def session_id(role):
        return role + ("-playback-replay" if len(STATE["roomStarts"]) > 1 else "-playback")

    def access(self, role):
        return {"room": self.room_snapshot(STATE["room"], role == "host", True),
                "room_access_token": role + "-room-proof"}

    def accept_socket_member(self, ticket, room_id):
        member = STATE["tickets"].pop(ticket, None)
        if member is None or member[0] != room_id:
            return None
        return member[1] == "host"

    def socket_connected(self, room_id, host):
        with LOCK:
            STATE["channels"]["host" if host else "guest"] = self
            events = self.snapshot_events()
        self.emit(events)

    def socket_disconnected(self, room_id, host):
        role = "host" if host else "guest"
        with LOCK:
            if STATE["channels"].get(role) is self:
                STATE["channels"].pop(role, None)

    def room_snapshot(self, room_id, host, connected=False):
        viewer = "host" if host else "guest"
        value = LOBBY["room"](room_id, host, False)
        value.update({"code": "PAIR1234", "phase": STATE["phase"], "playback_state": STATE["playback"],
                      "selection_revision": STATE["revision"], "generation": STATE["generation"],
                      "is_paused": STATE["playback"] != "playing", "anchor_position_seconds": STATE["position"],
                      "anchor_updated_at": STATE["anchor"] or server_time(), "host_connected": "host" in STATE["channels"],
                      "attached_session_id": STATE["attached"].get(viewer),
                      "guest_control_policy": "guest_play_pause" if STATE["guestControls"] else "host_only",
                      "self_can_control_transport": host or STATE["guestControls"]})
        if STATE["selected"]:
            value.update({"selected_content_id": TITLE, "selected_file_id": FILE})
        value["members"] = [dict(LOBBY["member"](profile_id, role.title(), role == "host", role == viewer),
                                 is_ready=role in STATE["readiness"]) for role, profile_id in PROFILES.items()
                            if role in STATE["channels"]]
        value["member_count"] = len(value["members"])
        return value

    def socket_message(self, room_id, host, payload):
        role = "host" if host else "guest"
        message = json.loads(payload)
        kind = message.get("type")
        if kind == "ping":
            self.emit([(self, {"type": "pong", "client_sent_at": message["client_sent_at"],
                              "server_received_at": server_time(), "server_sent_at": server_time()})])
            return
        with LOCK:
            session = self.session_id(role)
            if kind == "transport_request":
                self.record_transport(message, room_id, role, session)
                return
            if kind == "attach_session":
                if room_id != STATE["room"] or role not in STATE["opened"] or message.get("session_id") != session:
                    STATE["rejected"].append("Foreign attachment")
                    return
                STATE["attached"][role] = session
                other = "guest" if host else "host"
                STATE["foreign"].append(role)
                events = [(self, {"type": "snapshot", "room": self.room_snapshot(room_id, host, True)}),
                          (self, self.transport_command(self.session_id(other), "foreign", "seek", 52, "waiting", server_time(0.15))),
                          (self, self.transport_command(session, "shared-initial-seek", "seek", POSITION, "waiting", server_time(0.25)))]
            elif kind == "state_report":
                if STATE["attached"].get(role) != session or message.get("session_id") != session:
                    STATE["rejected"].append("Foreign room playback report")
                    return
                if message.get("is_ready") is True:
                    if (message.get("command_id") != "shared-initial-seek" or message.get("is_paused") is not True
                            or abs(message.get("position_seconds", 0) - POSITION) >= 0.4 or not STATE["media"].get(role)):
                        STATE["rejected"].append("Readiness was sent before the viewer reached the shared source")
                        return
                    STATE["readiness"].setdefault(role, message)
                    if len(STATE["readiness"]) != 2 or STATE["playback"] != "waiting":
                        return
                    STATE.update({"playback": "playing", "position": POSITION, "anchor": server_time(0.40), "generation": STATE["generation"] + 1})
                    events = self.transport_events("shared-play", "play", POSITION)
                else:
                    if (message.get("command_id") == "shared-play" and message.get("is_paused") is False
                            and message.get("position_seconds", 0) > POSITION + 0.4):
                        STATE["progress"][role] = message
                    if message.get("command_id") == "stale-pause":
                        STATE["staleReports"].append(role)
                    if STATE["command"]:
                        _, position, playback, command_id = STATE["command"]
                        actual = message.get("position_seconds", 0)
                        playing = playback == "playing"
                        reached = actual > position + 0.15 if playing else abs(actual - position) < 0.4
                        if message.get("command_id") == command_id and message.get("is_paused") is (not playing) and reached:
                            seen = STATE["acknowledged"].setdefault(command_id, [])
                            if role not in seen:
                                seen.append(role)
                            if command_id == "host-pause":
                                STATE["paused"][role] = message
                    return
            else:
                STATE["rejected"].append("Unexpected socket message " + str(kind))
                return
        self.emit(events)

    def record_transport(self, message, room_id, role, session):
        expected = [("host", "pause", False, "paused", PAUSE_POSITION), ("host", "seek", True, "paused", 51),
                    ("host", "play", True, "playing", 51), ("guest", "pause", False, "paused", 53)]
        count = len(STATE["requests"])
        if (room_id != STATE["room"] or STATE["channels"].get(role) is not self
                or STATE["attached"].get(role) != session or role not in STATE["readiness"]
                or STATE["pending"] is not None or count >= len(expected)):
            STATE["rejected"].append("Retired or duplicate transport request")
            return
        requester, action, was_paused, playback, position = expected[count]
        requested = message.get("position_seconds")
        if (set(message) != {"type", "action", "position_seconds", "is_paused"}
                or role != requester or message.get("action") != action or message.get("is_paused") is not was_paused
                or (role == "guest" and not STATE["guestControls"])
                or type(requested) not in (float, int) or not 45 <= requested < 60
                or (action in {"seek", "play"} and abs(requested - position) >= 0.01)):
            STATE["rejected"].append("Unauthorized transport or incorrect source position")
            return
        STATE["requests"].append({**message, "role": role})
        STATE["pending"] = (action, position, playback, role + "-" + action)

    def send_frame(self, opcode, payload):
        with self.frame_lock:
            super().send_frame(opcode, payload)

    def snapshot_events(self):
        return [(channel, {"type": "snapshot", "room": self.room_snapshot(STATE["room"], role == "host", True)})
                for role, channel in STATE["channels"].items()]

    def transport_events(self, command_id, action, position):
        events = self.snapshot_events()
        for role, channel in STATE["channels"].items():
            events.append((channel, self.transport_command(self.session_id(role), command_id, action, position,
                                                  STATE["playback"], STATE["anchor"])))
        return events

    @staticmethod
    def transport_command(session, command_id, action, position, playback, anchor):
        return {"type": "transport_command", "command": {"session_id": session, "command_id": command_id,
                "action": action, "position_seconds": position, "selection_revision": STATE["revision"],
                "playback_state": playback, "execute_at": anchor}}

    @staticmethod
    def emit(events):
        for channel, frame in events:
            try:
                channel.send_frame(1, json.dumps(frame).encode())
            except OSError:
                pass

    def media(self, target):
        match = re.fullmatch(r"/api/v2/playback/transcode/((host|guest)-playback(?:-replay)?)/(main\.m3u8|segment[0-9]+\.ts)", target.path)
        if not match:
            return self.response(404)
        session, role, filename = match.groups()
        with LOCK:
            if session not in STATE["openedEpochs"]:
                return self.reject_pair("An unknown playback session fetched HLS")
        if parse_qs(target.query) != {"st": [role + "-hls"], "token": [role + "-access"]}:
            with LOCK:
                return self.reject_pair("Cross-profile HLS request")
        path = MEDIA / role / filename
        if filename == "main.m3u8":
            manifest = "\n".join(line if line.startswith("#") or not line else line + f"?st={role}-hls&token={role}-access"
                                 for line in path.read_text().splitlines()) + "\n"
            return self.response(200, manifest.encode(), "application/vnd.apple.mpegurl")
        with LOCK:
            if session == self.session_id(role) and STATE["phase"] == "playing":
                STATE["media"].setdefault(role, set()).add(filename)
        return self.response(200, path.read_bytes(), "video/mp2t")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="silo-room-pair-hls-") as folder:
        MEDIA = Path(folder)
        source = MEDIA / "source.mp4"
        command = ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error"]
        subprocess.run(command + ["-f", "lavfi", "-i", "testsrc2=size=160x90:rate=24", "-f", "lavfi",
                        "-i", "sine=frequency=440:sample_rate=48000", "-t", "68", "-c:v", "libx264",
                        "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-g", "24", "-sc_threshold", "0",
                        "-c:a", "aac", str(source)], check=True)
        for role, offset in OFFSETS.items():
            output = MEDIA / role
            output.mkdir()
            subprocess.run(command + ["-ss", str(offset), "-i", str(source), "-c", "copy", "-hls_time", "1",
                            "-hls_list_size", "0", "-hls_flags", "independent_segments",
                            "-hls_segment_filename", str(output / "segment%03d.ts"),
                            str(output / "main.m3u8")], check=True)
        main = BASE["main"]
        main.__globals__["Fixture"] = PairFixture
        main()
