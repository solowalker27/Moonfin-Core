#!/usr/bin/env python3
"""Serve an uncertain stock Silo deletion and an authenticated room-list reconciliation."""

import runpy
from pathlib import Path
from urllib.parse import urlsplit

VOTING = runpy.run_path(str(Path(__file__).with_name("run-silo-watch-together-suggestions-fixture.py")))
BASE, LOCK, STATE, ROUTE, ROOM = (VOTING[key] for key in ("BASE", "LOCK", "STATE", "ROUTE", "ROOM"))
REMOVE = STATE["rows"][0]["id"]
KEEP = STATE["rows"][1]["id"]
STATE["votes"].update({REMOVE: {"host"}, KEEP: {"guest"}})
STATE["rows"][1]["vote_count"] = 1
REMOVAL = {"writes": [], "heldReads": 0, "released": False}


class RemoveFixture(VOTING["Fixture"]):
    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/fixture/watch-together-removal":
            with LOCK:
                return self.json({**REMOVAL, "room": ROOM, "rows": STATE["rows"], "reads": STATE["reads"],
                                  "votes": {row: sorted(roles) for row, roles in STATE["votes"].items()},
                                  "voteRequests": STATE["voteRequests"], "rejected": STATE["rejected"]})
        if path == "/fixture/watch-together-release-removal-list":
            with LOCK:
                if not REMOVAL["heldReads"]:
                    return self.deny("No uncertain deletion to reconcile")
                REMOVAL["released"] = True
            return self.response(204)
        if path == ROUTE + "/suggestions":
            with LOCK:
                if REMOVAL["writes"] and not REMOVAL["released"]:
                    role = self.role()
                    if not role or self.headers.get("X-Room-Token") != VOTING["PROOFS"][role]:
                        return self.deny("Unscoped reconciliation")
                    REMOVAL["heldReads"] += 1
                    return self.response(503)
        return super().do_GET()

    def do_DELETE(self):
        path = urlsplit(self.path).path
        if path.startswith(ROUTE + "/suggestions/") and not path.endswith("/vote"):
            with LOCK:
                if (path != f"{ROUTE}/suggestions/{REMOVE}" or self.role() != "host" or REMOVAL["writes"]
                        or self.headers.get("X-Room-Token") != VOTING["PROOFS"]["host"]
                        or int(self.headers.get("Content-Length", "0")) != 0
                        or sum(read["role"] == "host" and read["cursor"] == VOTING["CURSOR"] for read in STATE["reads"]) < 2):
                    return self.deny("Wrong, duplicate, or unverified proposal deletion")
                REMOVAL["writes"].append({"room": ROOM, "role": "host", "suggestion": REMOVE})
                STATE["rows"] = [row for row in STATE["rows"] if row["id"] != REMOVE]
                STATE["votes"].pop(REMOVE)
                # A committed removal outlives the failed response and missing socket delivery.
                return self.response(503)
        return super().do_DELETE()


if __name__ == "__main__":
    main = BASE["main"]
    main.__globals__["Fixture"] = RemoveFixture
    main()
