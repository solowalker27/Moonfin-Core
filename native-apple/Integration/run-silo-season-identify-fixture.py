#!/usr/bin/env python3
"""Check that identifying a season uses its verified canonical parent series."""

import runpy
from pathlib import Path
from threading import Lock
from urllib.parse import parse_qs, urlsplit

BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
SERIES = "series-imdb-tt9401"
SEASON = "season-imdb-tt9401-1"
EPISODE = "episode-imdb-tt9401-1-1"
REPLACEMENT = "series-tmdb-9812"
PREFIX = f"/api/v2/admin/items/{SERIES}/match/"
PARENT = {"content_id": SERIES, "type": "series", "title": "Fixture Parent Series", "year": 2022}
IDS = {"tmdb": "9812", "tvdb": "519"}
LOCK = Lock()
STATE = {"role": "admin", "season": "current", "accountReads": 0, "seasonReads": [], "parentReads": [],
         "searches": [], "applies": [], "replacements": [], "rejected": []}


class Fixture(BASE["Fixture"]):
    def viewer(self):
        return self.has_profile() and self.headers.get("X-Profile-Id") == "fixture-family"

    def primary_admin(self):
        return self.viewer() and STATE["role"] == "admin"

    def deny(self, reason):
        STATE["rejected"].append(reason)
        return self.response(403)

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path
        if path == "/fixture/season-identify":
            with LOCK:
                return self.json(STATE)
        if path.startswith("/fixture/season-identify-state/"):
            command = path.rsplit("/", 1)[-1]
            changes = {"replace-season-parent": {"season": "mismatched"}, "restore-season": {"season": "current"},
                       "deny-role": {"role": "user"}, "allow-role": {"role": "admin"}}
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
        if path == "/api/v2/user/libraries" and self.viewer():
            return self.json({"items": [{"id": 1, "name": "Shows", "type": "series"}]})
        if path == "/api/v2/catalog" and self.viewer():
            return self.json({"items": [PARENT], "page": {"has_more": False}})
        if path == f"/api/v2/catalog/series/{SERIES}/seasons":
            with LOCK:
                if not self.viewer() or parse_qs(target.query) != {"image_size": ["medium"], "include_artwork": ["true"]}:
                    return self.deny("Wrong series season inventory scope")
                fresh = self.headers.get("Cache-Control") == "no-cache"
                STATE["seasonReads"].append({"fresh": fresh, "season": STATE["season"]})
                owner = SERIES if STATE["season"] == "current" else "series-imdb-tt9999"
                current = {"content_id": SEASON, "title": "Season 1", "season_number": 1, "series_id": owner}
                return self.json({"items": [current, {"content_id": "season-imdb-tt9401-2", "title": "Season 2",
                                                       "season_number": 2, "series_id": SERIES}]})
        if path == f"/api/v2/catalog/items/{SEASON}/episodes" and self.viewer():
            return self.json({"items": [{"content_id": EPISODE, "title": "Fixture Pilot", "season_number": 1,
                                         "episode_number": 1, "series_id": SERIES}]})
        if path == f"/api/v2/catalog/items/{SEASON}":
            with LOCK:
                return self.deny("Season identity was sent through the general title endpoint")
        if path == f"/api/v2/catalog/items/{SERIES}" and self.viewer():
            with LOCK:
                STATE["parentReads"].append(self.headers.get("Cache-Control") == "no-cache")
                return self.json(PARENT)
        if path == f"/api/v2/catalog/items/{REPLACEMENT}":
            with LOCK:
                if not self.primary_admin() or not STATE["applies"] or self.headers.get("Cache-Control") != "no-cache":
                    return self.deny("Unscoped parent replacement readback")
                STATE["replacements"].append(REPLACEMENT)
                return self.json({**PARENT, "content_id": REPLACEMENT, "title": "Verified Parent Match"})
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path.startswith("/api/v2/admin/items/") and "/match/" in path:
            body = self.body()
            with LOCK:
                if (path not in {PREFIX + "search", PREFIX + "apply"} or not self.primary_admin()
                        or STATE["season"] != "current" or not STATE["seasonReads"] or not STATE["seasonReads"][-1]["fresh"]
                        or STATE["seasonReads"][-1]["season"] != "current" or not STATE["parentReads"] or not STATE["parentReads"][-1]):
                    return self.deny("Wrong season, parent, profile, or freshness on Identify Match")
                if path.endswith("/search"):
                    if body != {"title": PARENT["title"], "year": PARENT["year"]}:
                        return self.deny("Wrong parent title lookup")
                    STATE["searches"].append({"path": path, "body": body})
                    candidate = {"title": "Exact Series Candidate", "year": 2021, "content_type": "series",
                                 "provider_ids": IDS, "sources": ["tmdb", "tvdb"], "agreement_hints": []}
                    return self.json({"candidates": [candidate, {**candidate, "title": "Wrong Movie Candidate",
                                                                 "content_type": "movie"}], "truncated": False})
                if body != {"provider_ids": IDS} or STATE["applies"]:
                    return self.deny("Wrong or duplicate parent provider mutation")
                STATE["applies"].append({"path": path, "body": body})
                return self.json({"content_id": REPLACEMENT, "updated": True})
        return super().do_POST()


if __name__ == "__main__":
    main = BASE["main"]
    main.__globals__["Fixture"] = Fixture
    main()
