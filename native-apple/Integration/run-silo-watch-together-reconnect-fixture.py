#!/usr/bin/env python3
"""Expire one stock Silo room lane while the two real HLS sessions are playing."""

from datetime import datetime
import json
import runpy
import socket
import struct
import uuid
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

PAIR_FILE = Path(__file__).with_name("run-silo-watch-together-pair-fixture.py")
PAIR = runpy.run_path(str(PAIR_FILE))
BASE, LOCK, STATE, PREFIX, PROFILES, FILE = (PAIR[key] for key in ("BASE", "LOCK", "STATE", "PREFIX", "PROFILES", "FILE"))
RENEWED = "host-recovered-room-proof"
RECOVERY = {"mode": None, "original_socket": None, "checks": [], "tickets": [], "attachments": [], "delivered": False,
            "resynced": [], "hostReportsBeforeCommand": []}


class ReconnectFixture(PAIR["PairFixture"]):
    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/fixture/watch-together-drop-host":
            mode = parse_qs(target.query).get("mode", [])
            with LOCK:
                if (RECOVERY["mode"] is not None or len(mode) != 1 or mode[0] not in {"recover", "changed", "revoked"}
                        or STATE["playback"] != "playing" or set(STATE["attached"]) != {"host", "guest"}):
                    return self.reject_pair("Out-of-order socket expiration")
                channel = STATE["channels"]["host"]
                RECOVERY.update({"mode": mode[0], "original_socket": channel})
            try:
                channel.send_frame(8, struct.pack("!H", 4003) + b"lifetime_ended")
                channel.connection.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            return self.response(204)
        if target.path == "/fixture/watch-together-reconnect":
            with LOCK:
                report = {key: RECOVERY[key] for key in ("checks", "tickets", "attachments", "delivered", "resynced",
                                                        "hostReportsBeforeCommand")}
                return self.json({**report, "opened": STATE["opened"], "released": STATE["released"],
                                  "starts": STATE["roomStarts"], "rejected": STATE["rejected"],
                                  "room": STATE["room"], "revision": STATE["revision"]})
        if target.path == "/fixture/watch-together-authorize-recovered-playback":
            with LOCK:
                if (RECOVERY["mode"] != "recover" or len(RECOVERY["attachments"]) != 1 or RECOVERY["delivered"]
                        or STATE["channels"].get("host") is RECOVERY["original_socket"]):
                    return self.reject_pair("Reconnection lacked the exact replacement attachment")
                RECOVERY["delivered"] = True
                now = PAIR["server_time"](0.25)
                elapsed = (datetime.fromisoformat(now) - datetime.fromisoformat(STATE["anchor"])).total_seconds()
                position = STATE["position"] + max(0, elapsed)
                channel = STATE["channels"]["host"]
                events = [(channel, self.transport_command("host-playback", "recovered-host-play", "play", position, "playing", now))]
            self.emit(events)
            return self.response(204)
        if target.path == f'{PREFIX}/rooms/{STATE["room"]}':
            with LOCK:
                if (not RECOVERY["mode"] or self.profile() != "host" or target.query
                        or self.headers.get("X-Room-Token") != "host-room-proof"
                        or self.headers.get("Cache-Control") != "no-cache"):
                    return self.reject_pair("Unverified room, profile, or membership proof during recovery")
                mode = RECOVERY["mode"]
                if mode == "revoked":
                    RECOVERY["checks"].append(403)
                    return self.response(403)
                if mode == "recover" and not RECOVERY["checks"]:
                    RECOVERY["checks"].append(503)
                    return self.response(503)
                if RECOVERY["checks"].count(200):
                    return self.reject_pair("Unexpected redundant room proof refresh")
                RECOVERY["checks"].append(200)
                response = self.access("host")
                response["room_access_token"] = RENEWED
                if mode == "changed":
                    response["room"].update({"generation": STATE["generation"] + 1, "selection_revision": STATE["revision"] + 1,
                                             "selected_file_id": "new-edition", "attached_session_id": None})
                return self.json(response)
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == f'{PREFIX}/rooms/{STATE["room"]}/ws-ticket' and RECOVERY["mode"]:
            body = self.body()
            with LOCK:
                if (RECOVERY["mode"] != "recover" or self.profile() != "host" or body
                        or self.headers.get("X-Room-Token") != RENEWED or RECOVERY["checks"] != [503, 200]
                        or RECOVERY["tickets"]):
                    return self.reject_pair("A replacement ticket must use confirmed same-room membership")
                ticket = uuid.uuid4().hex
                STATE["tickets"][ticket] = (STATE["room"], "host")
                RECOVERY["tickets"].append(STATE["room"])
                return self.json({"ticket": ticket, "protocol": "silo.room.v2", "expires_in": 30, "max_connection_seconds": 300})
        return super().do_POST()

    def socket_connected(self, room_id, host):
        if not host or RECOVERY["mode"] != "recover":
            return super().socket_connected(room_id, host)
        with LOCK:
            STATE["channels"]["host"] = self
            partial = self.room_snapshot(room_id, True, True)
            partial["members"] = [member for member in partial["members"] if not member["is_self"]]
            partial["member_count"] = len(partial["members"])
        self.emit([(self, {"type": "snapshot", "room": partial})])

    def socket_message(self, room_id, host, payload):
        frame = json.loads(payload)
        if host and RECOVERY["mode"] and frame.get("type") == "attach_session":
            with LOCK:
                if (RECOVERY["mode"] != "recover" or self is RECOVERY["original_socket"] or STATE["channels"]["host"] is not self
                        or room_id != STATE["room"] or frame != {"type": "attach_session", "session_id": "host-playback"}
                        or STATE["attached"]["host"] != "host-playback" or STATE["released"] or RECOVERY["attachments"]):
                    return self.reject_pair("Replacement lane reattached a different or released session")
                RECOVERY["attachments"].append({"room": room_id, "session": "host-playback", "revision": STATE["revision"]})
                events = self.snapshot_events()
            self.emit(events)
            return
        if host and RECOVERY["mode"] and self is not RECOVERY["original_socket"] and frame.get("type") == "state_report":
            with LOCK:
                if not RECOVERY["delivered"]:
                    RECOVERY["hostReportsBeforeCommand"].append(frame.get("command_id"))
                elif frame.get("command_id") == "recovered-host-play" and frame.get("is_paused") is False:
                    RECOVERY["resynced"].append(frame["position_seconds"])
        return super().socket_message(room_id, host, payload)


if __name__ == "__main__":
    PAIR["run"](ReconnectFixture)
