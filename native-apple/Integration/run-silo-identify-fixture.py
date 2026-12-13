#!/usr/bin/env python3
"""Serve pinned Silo Identify Match responses and distinct replacement item identities."""

import json
import runpy
from pathlib import Path
from threading import Lock
from urllib.parse import urlsplit

BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
ORIGINAL = "movie-fixture"
DESTINATION = "movie-tmdb-9812"
UNVERIFIED = "movie-tmdb-unverified"
ADMIN = f"/api/v2/admin/items/{ORIGINAL}/match/"
LOCK = Lock()
STATE = {"version": 0, "readable": False, "role": "admin", "searches": [], "applies": [],
         "readback": [], "rejected": []}


class Fixture(BASE["Fixture"]):
    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/fixture/identify-receipt":
            with LOCK:
                return self.json(STATE)
        if path.startswith("/fixture/identify-state/"):
            command = path.rsplit("/", 1)[1]
            changes = {"replace-candidate": {"version": 1}, "restore-readback": {"readable": True},
                       "deny-role": {"role": "user"}, "allow-role": {"role": "admin"}}
            if command not in changes:
                return self.response(404)
            with LOCK:
                STATE.update(changes[command])
                return self.response(204)
        if path == "/api/v2/account/me" and self.has_account():
            with LOCK:
                return self.json({"id": "viewer", "username": "viewer", "role": STATE["role"],
                                  "password_change_required": False})
        if path.startswith("/api/v2/catalog/items/"):
            item_id = path.rsplit("/", 1)[1]
            with LOCK:
                if STATE["applies"]:
                    STATE["readback"][-1].append(item_id)
                if item_id in {DESTINATION, UNVERIFIED}:
                    if not self.authorized():
                        return self.response(403)
                    if item_id == UNVERIFIED:
                        return self.json({**self.profile_title(), "content_id": "movie-decoy", "title": "Unverified Decoy"})
                    return self.json({**self.profile_title(), "content_id": DESTINATION, "title": "Verified Rematched Movie"})
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path not in {ADMIN + "search", ADMIN + "apply"}:
            return super().do_POST()
        body = self.body()
        with LOCK:
            if not self.authorized():
                STATE["rejected"].append(path)
                return self.response(403)
            if path.endswith("/search"):
                expected = {"title": "Fixture Movie", "year": 2026}
                if body != expected:
                    STATE["rejected"].append(json.dumps(body, sort_keys=True))
                    return self.response(422)
                STATE["searches"].append(body)
                candidate = {"title": "Exact Provider Result", "year": 2025, "content_type": "movie",
                             "overview": "A synthetic provider summary.", "provider_ids": self.provider_ids(),
                             "sources": ["tmdb", "imdb"], "agreement_hints": []}
                decoy = {**candidate, "title": "Wrong Content Type", "content_type": "series"}
                return self.json({"candidates": [candidate, decoy], "truncated": False})
            STATE["applies"].append(body)
            STATE["readback"].append([])
            if body != {"provider_ids": self.provider_ids()}:
                STATE["rejected"].append(json.dumps(body, sort_keys=True))
                return self.response(422)
            return self.json({"content_id": DESTINATION if STATE["readable"] else UNVERIFIED, "updated": True})

    def authorized(self):
        return STATE["role"] == "admin" and self.has_profile() and self.headers.get("X-Profile-Id") == "fixture-family"

    @staticmethod
    def provider_ids():
        return {"tmdb": "9812" if STATE["version"] else "191", "imdb": "tt0295701"}


if __name__ == "__main__":
    main = BASE["main"]
    main.__globals__["Fixture"] = Fixture
    main()
