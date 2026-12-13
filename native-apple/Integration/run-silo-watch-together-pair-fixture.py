#!/usr/bin/env python3
"""Run two authenticated Silo members against separate windows of the same real HLS source."""

from datetime import datetime, timedelta, timezone
import json
import re
import runpy
import subprocess
import tempfile
import time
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
SUGGESTION = "cc772ecd-ea70-4fab-8bd2-d1dd3631c398"
POSITION = 45
PAUSE_POSITION = 47
PROFILES = {"host": "fixture-family", "guest": "fixture-viewer"}
PINS = {"host": "1234", "guest": "2468"}
OFFSETS = {"host": 40, "guest": 38}
FIRST_SEEK_ORIGIN = {"host": 0, "guest": 4}
REANCHORED_ORIGIN = {"host": 43, "guest": 42}
LATE_JOIN_ANCHOR = 5
REFUSED_SEEK = 40
SHARED_SEEK = 45
STATE = {"room": None, "selected": False, "phase": "lobby", "playback": "idle", "generation": 1, "revision": 11,
         "position": 0, "anchor": None, "tickets": {}, "channels": {}, "roomStarts": [], "opened": {},
         "attached": {}, "readiness": {}, "progress": {}, "paused": {}, "media": {}, "released": {},
         "rejected": [], "foreign": [], "requests": [], "acknowledged": {},
         "guestControls": False, "fromVote": False, "mode": "host_pick", "modeWrites": [], "pending": None, "command": None, "roomStops": [], "openedEpochs": {},
         "releaseAttempts": {}, "releaseGates": {}, "staleCommands": [], "staleReports": [],
         "sourceSeek": False, "resume": False, "resumeHistory": 45.7, "resumeReads": [], "resumeRequests": [],
         "captions": False, "captionReads": [], "heldCaption": None,
         "resumeCommitted": False, "startPositions": {}, "attempts": {}, "replans": [], "transports": {}, "transportMarker": {}, "policyRequests": []}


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
                        "staleCommands", "staleReports", "startPositions", "replans", "policyRequests", "modeWrites",
                        "resumeReads", "resumeRequests", "captionReads")
                media = {role: sorted(files) for role, files in STATE["media"].items()}
                return self.json({**{key: STATE[key] for key in keys}, "media": media})
        if path == "/fixture/watch-together-enable-personal-captions":
            with LOCK:
                if STATE["room"] is not None:
                    return self.reject_pair("Late caption fixture setup")
                STATE["captions"] = True
            return self.response(204)
        if path == "/fixture/watch-together-release-personal-caption":
            with LOCK:
                if STATE["heldCaption"] is None:
                    return self.reject_pair("No pending personalized caption response")
                STATE["heldCaption"].set()
            return self.response(204)
        if path.startswith("/api/v2/stream/") and "/subtitles/" in path:
            return self.personal_caption(target)
        if path in {"/fixture/watch-together-enable-resume", "/fixture/watch-together-enable-resume-outside"}:
            with LOCK:
                if STATE["room"] is not None:
                    return self.reject_pair("Late resume fixture setup")
                STATE["resume"] = True
                STATE["resumeOutside"] = path.endswith("-outside")
                if STATE["resumeOutside"]:
                    STATE["resumeHistory"] = 74.7
            return self.response(204)
        if path == "/fixture/watch-together-change-resume-history":
            with LOCK:
                if not STATE["resume"] or STATE["roomStarts"] or STATE["resumeReads"] != [45.7]:
                    return self.reject_pair("History revision setup was out of order")
                STATE["resumeHistory"] = 46.7
            return self.response(204)
        if path == "/fixture/watch-together-confirm-resume":
            with LOCK:
                if not STATE["resume"] or STATE["resumeCommitted"] or len(STATE["resumeRequests"]) != 1:
                    return self.reject_pair("A current initial seek was not requested")
                STATE.update({"resumeCommitted": True, "position": int(STATE["resumeHistory"]),
                              "anchor": server_time(0.40), "generation": STATE["generation"] + 1, "readiness": {}})
                events = self.transport_events("shared-resume-seek", "seek", STATE["position"])
            self.emit(events)
            return self.response(204)
        if path == "/fixture/watch-together-enable-vote-suggestion":
            with LOCK:
                if STATE["room"] is not None:
                    return self.reject_pair("Late vote fixture setup")
                STATE.update({"fromVote": True, "mode": "vote"})
            return self.response(204)
        if path == "/fixture/watch-together-enable-source-seek":
            with LOCK:
                if STATE["room"] is not None:
                    return self.reject_pair("Late source fixture setup")
                STATE["sourceSeek"] = True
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
                if STATE["sourceSeek"]:
                    if set(STATE["transports"].values()) != {"reanchor-host", "reanchor-guest"}:
                        return self.reject_pair("Both players must apply the source re-anchor first")
                elif len(STATE["roomStarts"]) != 2 or len(STATE["progress"]) != 2:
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
                              "staged_selection": True, "lobby_ready": True, "stop_playback": True,
                              "selection_mode_switch": STATE["fromVote"], "member_state": STATE["resume"],
                              "max_member_state_ids": 1 if STATE["resume"] else 0})
        if path == f'{PREFIX}/rooms/{STATE["room"]}/suggestions':
            role = self.profile()
            with LOCK:
                if (not STATE["fromVote"] or STATE["mode"] != "vote" or not role
                        or self.headers.get("X-Room-Token") != role + "-room-proof" or parse_qs(target.query) != {"limit": ["100"]}):
                    return self.reject_pair("Wrong vote suggestion scope")
            return self.json({"items": [{"id": SUGGESTION, "content_id": TITLE, "title": "Shared Movie",
                                        "created_at": "2026-01-02T03:04:05Z", "vote_count": 1, "voted_by_me": role == "guest"}],
                              "page": {"has_more": False}})
        if path == f"/api/v2/catalog/items/{TITLE}" and self.profile():
            return self.json({"content_id": TITLE, "type": "movie", "title": "Shared Movie", "year": 2026,
                              "versions": [{"file_id": FILE, "file_name": "Same Edition.mp4"}]})
        if path == "/api/v2/playback/capabilities" and self.profile():
            features = ["fixed_media_file_v1", "watch_party_coordinator_v1"]
            if STATE["sourceSeek"]:
                features.append("seek_reanchor_v1")
            return self.json({"allowed": True, "protocol_versions": [3], "installation_id": "pair-install",
                              "features": features})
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
                if role != "host" or body.get("selection_mode") != STATE["mode"]:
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
            if path == f'{PREFIX}/rooms/{STATE["room"]}/member-state':
                if (not STATE["resume"] or STATE["phase"] != "lobby" or not STATE["selected"] or role != "host"
                        or self.headers.get("X-Room-Token") != "host-room-proof" or body != {"content_ids": [TITLE]}):
                    return self.reject_pair("Unscoped staged-title room history")
                history = STATE["resumeHistory"]
                STATE["resumeReads"].append(history)
                host_position, duration = (82, 90) if STATE["resumeOutside"] else (54, 68)
                members = [{"profile_id": PROFILES["host"], "state": "in_progress", "position_seconds": host_position, "duration_seconds": duration},
                           {"profile_id": PROFILES["guest"], "state": "in_progress", "position_seconds": history, "duration_seconds": duration},
                           {"profile_id": "retired-guest", "state": "in_progress", "position_seconds": 32, "duration_seconds": 68}]
                return self.json({"members": [{"profile_id": member["profile_id"]} for member in members[:2]],
                                  "items": [{"content_id": TITLE, "members": members}]})
            if path == f'{PREFIX}/rooms/{STATE["room"]}/playback/start':
                expected_reads = [74.7, 74.7] if STATE.get("resumeOutside") else [45.7, 46.7, 46.7]
                if (role != "host" or not STATE["selected"] or STATE["phase"] != "lobby"
                        or int(self.headers.get("Content-Length", "0")) != 0
                        or (STATE["roomStarts"] and "host-playback" not in STATE["released"])
                        or (STATE["resume"] and STATE["resumeReads"] != expected_reads)):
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
                if STATE["sourceSeek"]:
                    STATE["startPositions"][role] = body.get("start_position")
                    STATE["attempts"][role] = body.get("playback_attempt_id")
                    STATE["transports"][role] = "initial-" + role
                    hls = body.get("client_playback_context", {}).get("deliveries", {}).get("hls", {})
                    STATE["transportMarker"][role] = "hls_transport_marker_v1" in hls.get("features", [])
                    expected_position = 0 if role == "host" else LATE_JOIN_ANCHOR
                    if body.get("start_position") != expected_position or not STATE["attempts"][role]:
                        return self.reject_pair("Late join did not request the authoritative room anchor")
                    return self.json(self.source_plan(role, session, anchored=False), 201)
                plan = {"delivery": "server_transcode_hls", "effective_media_file_id": FILE,
                        "stream": {"url": f"/api/v2/playback/transcode/{session}/main.m3u8?st={role}-hls", "container": "mpegts",
                                   "protocol": "hls"},
                        "timeline": {"player_start_seconds": 0, "timeline_offset_seconds": 0 if STATE["resume"] else OFFSETS[role]}}
                if STATE["captions"]:
                    choices = [(2, "English"), (3, "Delayed English")] if role == "host" else [(4, "French")]
                    tracks = [self.caption_track(session, index, title) for index, title in choices]
                    tracks.append(self.caption_track("retired-playback", 9, "Previously attached session"))
                    plan["subtitle"] = {"mode": "render", "inventory": tracks}
                return self.json({"outcome": "playable", "session_id": session, "playback_plan": plan}, 201)
            elif STATE["sourceSeek"] and path == f"/api/v2/playback/{self.session_id(role)}/replan":
                return self.source_replan(role, body)
            elif path == f"/api/v2/playback/{self.session_id(role)}/progress":
                return self.response(204)
            else:
                return self.reject_pair(path)
        self.emit(events)
        return self.json(answer)

    @staticmethod
    def caption_track(session, index, label):
        return {"track_id": f"file:{FILE}:subtitle:{index}", "combined_index": index, "label": label,
                "source": "external", "delivery": "sidecar",
                "url": f"/api/v2/stream/{session}/subtitles/{index}.vtt?file_id={FILE}"}

    def personal_caption(self, target):
        role = self.profile()
        match = re.fullmatch(r"/api/v2/stream/((?:host|guest)-playback)/subtitles/(\d+)\.vtt", target.path)
        with LOCK:
            if not STATE["captions"] or role is None or not match:
                return self.reject_pair("Invalid caption authority or route")
            session, digit = match.groups()
            index = int(digit)
            choices = {2: "Host English captions", 3: "Late retired caption"} if role == "host" else {4: "Guest French captions"}
            if (STATE["attached"].get(role) != session or STATE["opened"].get(role, {}).get("session") != session
                    or session in STATE["released"] or index not in choices or parse_qs(target.query) != {"file_id": [FILE]}):
                return self.reject_pair("Caption did not belong to the current viewer, session, and file")
            STATE["captionReads"].append({"role": role, "session": session, "index": index, "file": FILE})
            held = Event() if index == 3 else None
            if held is not None:
                STATE["heldCaption"] = held
        if held is not None and not held.wait(12):
            return self.response(503)
        data = f"WEBVTT\n\n00:00:44.000 --> 00:00:59.000\n{choices[index]}\n".encode()
        return self.response(200, data, "text/vtt")

    def source_replan(self, role, body):
        position = body.get("position_seconds")
        session = self.session_id(role)
        if (STATE["attached"].get(role) != session or body.get("operation") != "seek_reanchor"
                or not STATE["transportMarker"].get(role)
                or body.get("installation_id") != "pair-install" or body.get("playback_attempt_id") != STATE["attempts"][role]
                or body.get("failed_plan_id") != "plan-initial-" + role or body.get("plan_attempt_key") != "key-initial-" + role
                or not body.get("plan_attempt_id") or not body.get("replan_request_id") or body.get("attempt_count") != 1
                or body.get("attempted_plan_keys") != [] or "failure" in body or position not in {REFUSED_SEEK, SHARED_SEEK}
                or any(entry["role"] == role and entry["position"] == position for entry in STATE["replans"])):
            return self.reject_pair("Wrong room source re-anchor authority or plan")
        accepted = position == SHARED_SEEK
        STATE["replans"].append({"role": role, "session": session, "position": position, "accepted": accepted})
        if not accepted:
            return self.json({"outcome": "adaptation_unavailable", "session_id": session})
        STATE["transports"][role] = "reanchor-" + role
        return self.json(self.source_plan(role, session, anchored=True))

    def source_plan(self, role, session, *, anchored):
        origin = (REANCHORED_ORIGIN if anchored else FIRST_SEEK_ORIGIN)[role]
        position = SHARED_SEEK if anchored else STATE["startPositions"][role]
        transport = STATE["transports"][role]
        return {"outcome": "playable", "session_id": session, "playback_plan": {
            "session_id": session, "plan_id": "plan-" + transport, "plan_attempt_key": "key-" + transport,
            "delivery": "server_remux_hls", "effective_media_file_id": FILE,
            "stream": {"url": f"/api/v2/playback/transcode/{session}/main.m3u8?st={role}-hls&silo_transport={transport}",
                       "container": "mpegts", "protocol": "hls"},
            "timeline": {"player_start_seconds": position - origin, "timeline_offset_seconds": origin,
                         "can_seek_anywhere": False, "seek_window_start_seconds": origin},
            "source": {"duration_seconds": 68}}}

    def do_PATCH(self):
        path = urlsplit(self.path).path
        body = self.body()
        if path == f'{PREFIX}/rooms/{STATE["room"]}/selection-mode':
            with LOCK:
                if (self.profile() != "host" or self.headers.get("X-Room-Token") or STATE["mode"] != "vote"
                        or STATE["phase"] != "lobby" or body != {"selection_mode": "host_pick"}):
                    return self.reject_pair("Unexpected or unscoped vote mode switch")
                STATE["modeWrites"].append("host_pick")
                STATE["mode"] = "host_pick"
                STATE["generation"] += 1
                answer = self.access("host")
                events = self.snapshot_events()
            self.emit(events)
            return self.json(answer)
        with LOCK:
            if (self.profile() != "host" or path != f'{PREFIX}/rooms/{STATE["room"]}/policy'
                    or self.headers.get("X-Room-Token") or set(body) != {"guest_control_policy"}):
                return self.reject_pair("Wrong room or profile for policy update")
            expected = ["guest_play_pause", "guest_play_pause", "host_only"]
            count = len(STATE["policyRequests"])
            policy = body["guest_control_policy"]
            if count >= len(expected) or policy != expected[count]:
                return self.reject_pair("Unexpected or repeated policy update")
            STATE["policyRequests"].append(["host", policy])
            STATE["guestControls"] = policy == "guest_play_pause"
            STATE["generation"] += 1
            answer = self.access("host")
            if count == 0:
                # A competing host update commits before this earlier response is delivered.
                STATE["guestControls"] = False
                STATE["generation"] += 1
            events = self.snapshot_events()
        self.emit(events)
        if count == 0:
            time.sleep(0.25)
        return self.json(answer)

    def do_PUT(self):
        path = urlsplit(self.path).path
        body = self.body()
        with LOCK:
            if (self.profile() != "host" or path != f'{PREFIX}/rooms/{STATE["room"]}/staged-selection'
                    or STATE["mode"] != "host_pick" or body != {"content_id": TITLE, "file_id": FILE}):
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
                      "selection_mode": STATE["mode"],
                      "is_paused": STATE["playback"] != "playing", "anchor_position_seconds": STATE["position"],
                      "anchor_updated_at": STATE["anchor"] or server_time(), "host_connected": "host" in STATE["channels"],
                      "attached_session_id": STATE["attached"].get(viewer),
                      "guest_control_policy": "guest_play_pause" if STATE["guestControls"] else "host_only",
                      "self_can_control_transport": host or (STATE["phase"] == "playing" and STATE["guestControls"])})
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
                if not STATE["resume"]:
                    self.record_transport(message, room_id, role, session)
                    return
                expected = {"type": "transport_request", "action": "seek",
                            "position_seconds": int(STATE["resumeHistory"]), "is_paused": False}
                if (role != "host" or message != expected or room_id != STATE["room"]
                        or STATE["attached"].get(role) != session or STATE["channels"].get(role) is not self
                        or role in STATE["readiness"] or STATE["playback"] != "waiting" or STATE["resumeRequests"]):
                    STATE["rejected"].append("Attachment, epoch, or initial resume authorization did not match")
                    return
                STATE["resumeRequests"].append({"role": role, "action": message["action"], "session": session,
                                               "revision": STATE["revision"], "position": message["position_seconds"],
                                               "paused": message["is_paused"], "hostReady": role in STATE["readiness"]})
                return
            if kind == "attach_session":
                if room_id != STATE["room"] or role not in STATE["opened"] or message.get("session_id") != session:
                    STATE["rejected"].append("Foreign attachment")
                    return
                STATE["attached"][role] = session
                other = "guest" if host else "host"
                STATE["foreign"].append(role)
                snapshot = (self, {"type": "snapshot", "room": self.room_snapshot(room_id, host, True)})
                if STATE["sourceSeek"] and role == "guest" and STATE["playback"] == "playing":
                    elapsed = (datetime.fromisoformat(server_time(0.20)) - datetime.fromisoformat(STATE["anchor"])).total_seconds()
                    actual = LATE_JOIN_ANCHOR + max(0, elapsed)
                    events = [snapshot, (self, self.transport_command(session, "late-guest-play", "play", actual,
                                                                     "playing", server_time(0.20)))]
                else:
                    target = LATE_JOIN_ANCHOR if STATE["sourceSeek"] else POSITION
                    identifier = "shared-initial-seek"
                    if STATE["resume"]:
                        target = STATE["position"]
                        if STATE["resumeCommitted"]:
                            identifier = "shared-resume-seek"
                    events = [snapshot,
                              (self, self.transport_command(self.session_id(other), "foreign", "seek", 52, "waiting", server_time(0.15))),
                              (self, self.transport_command(session, identifier, "seek", target, "waiting", server_time(0.25)))]
            elif kind == "state_report":
                if STATE["attached"].get(role) != session or message.get("session_id") != session:
                    STATE["rejected"].append("Foreign room playback report")
                    return
                target = LATE_JOIN_ANCHOR if STATE["sourceSeek"] else POSITION
                expected_command = "shared-initial-seek"
                if STATE["resume"]:
                    target = STATE["position"]
                    if STATE["resumeCommitted"]:
                        expected_command = "shared-resume-seek"
                if message.get("is_ready") is True:
                    if STATE["resume"] and not STATE["resumeCommitted"] and role == "host":
                        STATE["rejected"].append("Host reported ready at zero before its explicit resume")
                        return
                    if STATE["resumeCommitted"] and role == "guest" and message.get("command_id") == "shared-initial-seek":
                        return
                    if (message.get("command_id") != expected_command or message.get("is_paused") is not True
                            or abs(message.get("position_seconds", 0) - target) >= 0.4 or not STATE["media"].get(role)):
                        STATE["rejected"].append("Readiness was sent before the viewer reached the shared source")
                        return
                    STATE["readiness"].setdefault(role, message)
                    needed = 1 if STATE["sourceSeek"] else 2
                    if len(STATE["readiness"]) != needed or STATE["playback"] != "waiting":
                        return
                    STATE.update({"playback": "playing", "position": target, "anchor": server_time(0.40), "generation": STATE["generation"] + 1})
                    events = self.transport_events("shared-play", "play", target)
                else:
                    if (message.get("command_id") in {"shared-play", "late-guest-play"} and message.get("is_paused") is False
                            and message.get("position_seconds", 0) > target + 0.4):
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
        if STATE["sourceSeek"]:
            count = len(STATE["requests"])
            if (role != "host" or room_id != STATE["room"] or STATE["attached"].get(role) != session
                    or STATE["pending"] is not None or count > 1 or STATE["playback"] != "playing"
                    or message != {"type": "transport_request", "action": "seek", "is_paused": False,
                                   "position_seconds": [REFUSED_SEEK, SHARED_SEEK][count]}):
                STATE["rejected"].append("Unexpected authority or source position for room seek")
                return
            STATE["requests"].append({**message, "role": role})
            label = "seek-refused" if count == 0 else "seek-reanchored"
            STATE["pending"] = ("seek", message["position_seconds"], "playing", label)
            return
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
        expected_query = {"st": [role + "-hls"], "token": [role + "-access"]}
        directory = "resume" if STATE["resume"] else role
        transport_query = ""
        if STATE["sourceSeek"]:
            transport = parse_qs(target.query).get("silo_transport", [None])[0]
            if transport != STATE["transports"].get(role) or transport not in {"initial-" + role, "reanchor-" + role}:
                return self.response(404)
            expected_query["silo_transport"] = [transport]
            directory = transport
            transport_query = "&silo_transport=" + transport
        if parse_qs(target.query) != expected_query:
            with LOCK:
                return self.reject_pair("Cross-profile HLS request")
        path = MEDIA / directory / filename
        if filename == "main.m3u8":
            suffix = f"?st={role}-hls&token={role}-access" + transport_query
            manifest = "\n".join(line if line.startswith("#") or not line else line + suffix
                                 for line in path.read_text().splitlines()) + "\n"
            return self.response(200, manifest.encode(), "application/vnd.apple.mpegurl")
        with LOCK:
            if session == self.session_id(role) and STATE["phase"] == "playing":
                STATE["media"].setdefault(role, set()).add(filename)
        return self.response(200, path.read_bytes(), "video/mp2t")


def run(fixture=PairFixture):
    global MEDIA
    with tempfile.TemporaryDirectory(prefix="silo-room-pair-hls-") as folder:
        MEDIA = Path(folder)
        source = MEDIA / "source.mp4"
        command = ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error"]
        subprocess.run(command + ["-f", "lavfi", "-i", "testsrc2=size=160x90:rate=24", "-f", "lavfi",
                        "-i", "sine=frequency=440:sample_rate=48000", "-t", "68", "-c:v", "libx264",
                        "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-g", "24", "-sc_threshold", "0",
                        "-c:a", "aac", str(source)], check=True)
        windows = [(role, offset, 68 - offset) for role, offset in OFFSETS.items()] + [("resume", 0, 68)]
        windows += [("initial-" + role, offset, 20 - offset) for role, offset in FIRST_SEEK_ORIGIN.items()]
        windows += [("reanchor-" + role, offset, 68 - offset) for role, offset in REANCHORED_ORIGIN.items()]
        for name, offset, duration in windows:
            output = MEDIA / name
            output.mkdir()
            subprocess.run(command + ["-ss", str(offset), "-i", str(source), "-t", str(duration), "-c", "copy", "-hls_time", "1",
                            "-hls_list_size", "0", "-hls_flags", "independent_segments",
                            "-hls_segment_filename", str(output / "segment%03d.ts"),
                            str(output / "main.m3u8")], check=True)
        main = BASE["main"]
        main.__globals__["Fixture"] = fixture
        main()


if __name__ == "__main__":
    run()
