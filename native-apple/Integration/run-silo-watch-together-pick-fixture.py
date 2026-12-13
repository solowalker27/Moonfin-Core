#!/usr/bin/env python3
"""Verify host staging from a stock vote lobby without a playback mutation."""

import json
import runpy
from pathlib import Path
from urllib.parse import urlsplit

VOTING = runpy.run_path(str(Path(__file__).with_name("run-silo-watch-together-suggestions-fixture.py")))
BASE, LOCK, STATE, ROUTE, ROOM, CONTENT = (VOTING[key] for key in ("BASE", "LOCK", "STATE", "ROUTE", "ROOM", "CONTENT"))
ROW = "5a1189ef-831e-4428-9caf-1a5dc42f331e"
PREMIERE = "392"
STATE["rows"][0].update({"content_id": CONTENT["content_id"], "title": CONTENT["title"], "subtitle": "2026"})
STATE["votes"][ROW] = {"guest"}
CURRENT = {"mode": "vote", "generation": 11, "revision": 7, "selected": None, "writes": [], "denied": False,
           "freshTitleReads": 0}


class PickFixture(VOTING["Fixture"]):
    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/fixture/watch-together-pick":
            with LOCK:
                return self.json({**CURRENT, "room": ROOM, "rows": STATE["rows"], "guestVotes": [
                    row for row, roles in STATE["votes"].items() if "guest" in roles], "rejected": STATE["rejected"]})
        if path == "/fixture/watch-together-deny-stage":
            with LOCK:
                CURRENT["denied"] = True
                return self.response(204)
        if path == "/api/v2/catalog/items/901" and self.role() == "host":
            with LOCK:
                CURRENT["freshTitleReads"] += self.headers.get("Cache-Control") == "no-cache"
            return self.json({**CONTENT, "versions": [{"file_id": "391", "file_name": "Theatrical.mp4"},
                                                      {"file_id": PREMIERE, "file_name": "Premiere.mp4"}]})
        return super().do_GET()

    def do_PATCH(self):
        path = urlsplit(self.path).path
        body = self.body()
        with LOCK:
            if (path != ROUTE + "/selection-mode" or self.role() != "host" or self.headers.get("X-Room-Token")
                    or CURRENT["mode"] != "vote" or CURRENT["freshTitleReads"] < 2 or body != {"selection_mode": "host_pick"}):
                return self.deny("invalid selection mode write")
            CURRENT["writes"].append({"action": "selection-mode", "room": ROOM, "generation": CURRENT["generation"],
                                      "body": body})
            CURRENT.update({"mode": "host_pick", "generation": 12, "selected": None})
            channels, receipt = self.snapshots_and_receipt()
        self.publish_snapshots(channels)
        return self.json(receipt)

    def do_PUT(self):
        path = urlsplit(self.path).path
        body = self.body()
        with LOCK:
            if (path != ROUTE + "/staged-selection" or self.role() != "host" or self.headers.get("X-Room-Token")
                    or CURRENT["mode"] != "host_pick" or len(CURRENT["writes"]) != 1
                    or CURRENT["freshTitleReads"] < 3 or body != {"content_id": CONTENT["content_id"], "file_id": PREMIERE}):
                return self.deny("invalid staged selection write")
            CURRENT["writes"].append({"action": "staged-selection", "room": ROOM, "generation": CURRENT["generation"],
                                      "body": body})
            if CURRENT["denied"]:
                return self.response(409)
            CURRENT.update({"generation": 13, "selected": body})
            channels, receipt = self.snapshots_and_receipt()
        self.publish_snapshots(channels)
        return self.json(receipt)

    def do_POST(self):
        path = urlsplit(self.path).path
        if path.endswith(("/suggestions/promote", "/playback/start")):
            self.body()
            with LOCK:
                return self.deny("unexpected playback write")
        return super().do_POST()

    def snapshots_and_receipt(self):
        channels = [(channel, self.room_snapshot(ROOM, role == "host")) for role, channel in STATE["channels"].items()]
        return channels, {"room": self.room_snapshot(ROOM, True), "room_access_token": VOTING["PROOFS"]["host"]}

    def publish_snapshots(self, channels):
        for channel, snapshot in channels:
            try:
                channel.send_frame(1, json.dumps({"type": "snapshot", "room": snapshot}).encode())
            except OSError:
                pass

    def room_snapshot(self, room_id, host, connected=False):
        snapshot = super().room_snapshot(room_id, host, connected)
        snapshot.update({"selection_mode": CURRENT["mode"], "generation": CURRENT["generation"],
                         "selection_revision": CURRENT["revision"]})
        if CURRENT["selected"]:
            snapshot.update({"selected_content_id": CONTENT["content_id"], "selected_file_id": PREMIERE})
        return snapshot


if __name__ == "__main__":
    main = BASE["main"]
    main.__globals__["Fixture"] = PickFixture
    main()
