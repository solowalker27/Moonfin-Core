#!/usr/bin/env python3
"""Present scoped title history to an explicitly staged stock Silo lobby."""

import runpy
from pathlib import Path
from urllib.parse import urlsplit

STAGE = runpy.run_path(str(Path(__file__).with_name("run-silo-watch-together-stage-fixture.py")))
LOBBY, PREFIX, LOCK, STATE, TITLE = (STAGE[key] for key in ("BASE", "PREFIX", "LOCK", "STATE", "TITLE"))
READS = []


class ResumeFixture(STAGE["StageFixture"]):
    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/fixture/watch-together-resume":
            with LOCK:
                return self.json({"room": STATE["hostID"], "reads": READS, "rejected": STATE["rejected"]})
        if target.path == PREFIX + "/capabilities" and self.primary():
            return self.json({"state": "available", "allowed": True, "socket_protocol": "silo.room.v2",
                              "staged_selection": True, "lobby_ready": True, "member_state": True,
                              "max_member_state_ids": 1})
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path.endswith("/member-state"):
            body = self.body()
            with LOCK:
                room = STATE["hostID"]
                if (path != f"{PREFIX}/rooms/{room}/member-state" or not self.primary()
                        or self.headers.get("X-Room-Token") != "host-room-proof" or room not in STATE["stagedRooms"]
                        or body != {"content_ids": [TITLE]}):
                    return self.reject("invalid staged-title history authority")
                READS.append({"room": room, "content": body["content_ids"]})
                members = [{"profile_id": "fixture-family", "state": "in_progress", "position_seconds": 54, "duration_seconds": 68},
                           {"profile_id": "provider-peer", "state": "in_progress", "position_seconds": 45.7, "duration_seconds": 68},
                           {"profile_id": "not-in-this-room", "state": "in_progress", "position_seconds": 31, "duration_seconds": 68}]
                return self.json({"members": [{"profile_id": member["profile_id"]} for member in members[:2]],
                                  "items": [{"content_id": TITLE, "members": members}]})
        return super().do_POST()


if __name__ == "__main__":
    main = LOBBY["BASE"]["main"]
    main.__globals__["Fixture"] = ResumeFixture
    main()
