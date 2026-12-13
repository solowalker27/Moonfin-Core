#!/usr/bin/env python3
"""Serve an authoritative stock-Silo staged lobby and readiness frames."""

import json
import runpy
from pathlib import Path
from urllib.parse import urlsplit

BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-watch-together-fixture.py")))
PREFIX = BASE["PREFIX"]
GUEST = BASE["GUEST_ROOM"]
LOCK = BASE["LOCK"]
STATE = BASE["STATE"]
TITLE = "movie-fixture"
PREMIERE = "edition-premiere"
VERSIONS = [{"file_id": "fixture-file", "file_name": "Theatrical.mp4"},
            {"file_id": PREMIERE, "file_name": "Premiere.mp4"}]
STATE.update({"staleEdition": False, "stages": [], "readiness": [], "stagedRooms": {GUEST}, "readyRooms": set()})


class StageFixture(BASE["Fixture"]):
    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/fixture/watch-together-stage":
            with LOCK:
                return self.json({key: STATE[key] for key in ("hostID", "stages", "readiness", "rejected")})
        if path in {"/fixture/retire-edition", "/fixture/restore-edition"}:
            with LOCK:
                STATE["staleEdition"] = path == "/fixture/retire-edition"
                return self.response(204)
        if path == f"/api/v2/catalog/items/{TITLE}" and self.primary():
            return self.json(self.profile_title())
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/api/v2/playback/start" or path.endswith("/playback/start"):
            with LOCK:
                return self.reject("unexpected playback start")
        return super().do_POST()

    def do_PUT(self):
        target = urlsplit(self.path)
        if not (target.path.startswith(PREFIX + "/rooms/") and target.path.endswith("/staged-selection")):
            return super().do_PUT()
        body = self.body()
        room_id = target.path.split("/")[-2]
        with LOCK:
            STATE["stages"].append({"roomID": room_id, "body": body})
            if (not self.primary() or room_id != STATE["hostID"] or STATE["staleEdition"]
                    or body != {"content_id": TITLE, "file_id": PREMIERE}):
                return self.reject("unauthorized or incorrect staged selection")
            STATE["stagedRooms"].add(room_id)
            STATE["readyRooms"].discard(room_id)
            return self.json({"room": self.room_snapshot(room_id, True, True), "room_access_token": "host-room-proof"})

    def profile_title(self):
        with LOCK:
            available = VERSIONS[:1] if STATE["staleEdition"] else VERSIONS
            return {**super().profile_title(), "versions": available}

    def room_snapshot(self, room_id, host, connected=False):
        value = BASE["room"](room_id, host, connected)
        value.update({"phase": "lobby", "playback_state": "idle", "selection_revision": 11})
        if room_id in STATE["stagedRooms"]:
            value.update({"selected_content_id": TITLE, "selected_file_id": PREMIERE, "generation": 2})
        for member in value["members"]:
            if member["is_self"]:
                member["lobby_ready"] = room_id in STATE["readyRooms"]
        return value

    def socket_message(self, room_id, host, payload):
        with LOCK:
            submitted = json.loads(payload)
            if (set(submitted) != {"type", "ready"} or submitted["type"] != "lobby_ready"
                    or not isinstance(submitted["ready"], bool) or room_id not in STATE["stagedRooms"]):
                STATE["rejected"].append("incorrect readiness frame")
                return
            STATE["readiness"].append({"roomID": room_id, "ready": submitted["ready"]})
            if submitted["ready"]:
                STATE["readyRooms"].add(room_id)
            else:
                STATE["readyRooms"].discard(room_id)
            snapshot = self.room_snapshot(room_id, host, True)
        self.send_frame(1, json.dumps({"type": "snapshot", "room": snapshot}).encode())


if __name__ == "__main__":
    main = BASE["BASE"]["main"]
    main.__globals__["Fixture"] = StageFixture
    main()
