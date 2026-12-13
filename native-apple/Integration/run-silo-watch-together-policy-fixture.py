#!/usr/bin/env python3
"""Exercise the authenticated stock Silo host guest-playback policy toggle."""

import runpy
from pathlib import Path
from urllib.parse import urlsplit

LOBBY = runpy.run_path(str(Path(__file__).with_name("run-silo-watch-together-fixture.py")))
LOCK = LOBBY["LOCK"]
PREFIX = LOBBY["PREFIX"]
STATE = LOBBY["STATE"]
STATE.update({"policy": "host_only", "policyGeneration": 1, "policyRequests": []})


class PolicyFixture(LOBBY["Fixture"]):
    def do_GET(self):
        if urlsplit(self.path).path == "/fixture/watch-together-policy":
            with LOCK:
                return self.json({key: STATE[key] for key in ("hostID", "policy", "policyRequests", "rejected")})
        return super().do_GET()

    def do_PATCH(self):
        path = urlsplit(self.path).path
        body = self.body()
        with LOCK:
            if (not self.primary() or path != f'{PREFIX}/rooms/{STATE["hostID"]}/policy'
                    or self.headers.get("X-Room-Token") or set(body) != {"guest_control_policy"}):
                return self.reject("guest policy was not scoped to the active room host")
            policy = body["guest_control_policy"]
            requested = ["guest_play_pause", "host_only"]
            count = len(STATE["policyRequests"])
            if count >= len(requested) or policy != requested[count]:
                return self.reject("wrong or duplicate guest policy")
            STATE["policyRequests"].append({"room": STATE["hostID"], "policy": policy})
            STATE["policy"] = policy
            STATE["policyGeneration"] += 1
            room = self.room_snapshot(STATE["hostID"], True, True)
            return self.json({"room": room, "room_access_token": "host-room-proof"})

    def room_snapshot(self, room_id, host, connected=False):
        snapshot = super().room_snapshot(room_id, host, connected)
        if host and room_id == STATE["hostID"]:
            snapshot["guest_control_policy"] = STATE["policy"]
            snapshot["generation"] = STATE["policyGeneration"]
        return snapshot


if __name__ == "__main__":
    main = LOBBY["BASE"]["main"]
    main.__globals__["Fixture"] = PolicyFixture
    main()
