#!/usr/bin/env python3
"""Serve a disposable Silo metadata refresh endpoint matching the pinned job contract."""

import runpy
from pathlib import Path
from threading import Lock
from urllib.parse import urlsplit

BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
ITEM_ID = "movie-fixture"
REFRESH = f"/api/v2/admin/items/{ITEM_ID}/refresh-metadata"
LOCK = Lock()
STATE = {"role": "admin", "kind": "movie", "acceptedStatus": 202,
         "writes": [], "jobs": [], "unexpectedRequests": [], "accountReads": 0}


class Fixture(BASE["Fixture"]):
    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/fixture/refresh-receipt":
            with LOCK:
                return self.json(STATE)
        if path.startswith("/fixture/refresh-state/"):
            command = path.rsplit("/", 1)[1]
            changes = {"not-admin": {"role": "user"},
                       "wrong-kind": {"role": "admin", "kind": "series"},
                       "correct-kind": {"kind": "movie"},
                       "bad-ack": {"acceptedStatus": 200}}
            if command not in changes:
                return self.response(404)
            with LOCK:
                STATE.update(changes[command])
                return self.response(204)
        if path == "/api/v2/account/me" and self.has_account():
            with LOCK:
                STATE["accountReads"] += 1
                return self.json({"id": "viewer", "username": "viewer", "role": STATE["role"],
                                  "password_change_required": False})
        if path == f"/api/v2/catalog/items/{ITEM_ID}" and self.has_profile():
            with LOCK:
                return self.json({**self.profile_title(), "type": STATE["kind"]})
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path != REFRESH:
            return super().do_POST()
        body = self.body()
        with LOCK:
            STATE["writes"].append(body)
            if (not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family"
                    or STATE["role"] != "admin" or STATE["kind"] != "movie"
                    or set(body) != {"mode"} or body["mode"] not in {"quick", "complete"}):
                STATE["unexpectedRequests"].append(self.path)
                return self.json({"code": "permission_denied"}, 403)

            status = STATE["acceptedStatus"]
            job = "job-" + body["mode"]
            if status == 202:
                STATE["jobs"].append(job)
            return self.json({"id": job, "kind": "item_metadata_refresh", "state": "queued", "terminal": False,
                              "cancelable": True, "created_at": "2026-01-02T03:04:05.000Z", "library_ids": [],
                              "artifact_size_bytes": 0, "public_link_supported": False}, status)


if __name__ == "__main__":
    main = BASE["main"]
    main.__globals__["Fixture"] = Fixture
    main()
