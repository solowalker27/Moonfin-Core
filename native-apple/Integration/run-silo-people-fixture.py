#!/usr/bin/env python3
"""Serve title credits and two authenticated pages of one person's filmography."""

import argparse
import base64
import runpy
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
PERSON = "123004"
CREDITS = {
    "cast": [
        {"person_id": "cast-later", "name": "Casey Rowan", "character": "Navigator", "order": 7},
        {"person_id": int(PERSON), "name": "Alex Vale", "character": "Captain Meridian", "order": 0},
        {"person_id": "actor-encore", "name": "Jamie North", "character": "Pilot", "order": 0},
        {"person_id": PERSON, "name": "Duplicate Lead", "character": "Stand-In", "order": 8},
        {"name": "Unlinked Narrator", "character": "Narrator"},
    ],
    "crew": [
        {"person_id": "crew-editor", "name": "Ira Lane", "job": "Editor"},
        {"person_id": "crew-maker", "name": "Emery Cole", "job": "Director"},
        {"person_id": "crew-camera", "name": "Camera Only", "job": "Gaffer"},
    ],
}
FIRST = {"content_id": "movie-crew-first", "type": "movie", "title": "Latest Expedition"}
SECOND = {"content_id": "movie-crew-next", "type": "movie", "title": "Earlier Expedition"}
PIXEL = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a8sQAAAAASUVORK5CYII=")


class PeopleFixture(BASE["Fixture"]):
    def authorized(self):
        return self.has_profile() and self.headers.get("X-Profile-Id") == "fixture-family"

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        path = route.path
        if path == "/fixture/people":
            with self.server.state_lock:
                self.json({"people": self.server.people_reads, "cursors": self.server.filmography_cursors,
                           "openedTitles": self.server.opened_titles, "rejections": self.server.rejections})
        elif path == "/api/v2/catalog/items/movie-fixture" and self.authorized():
            self.json({**BASE["TITLE"], **CREDITS})
        elif path == f"/api/v2/catalog/items/{SECOND['content_id']}" and self.authorized():
            with self.server.state_lock:
                self.server.opened_titles.append(SECOND["content_id"])
            self.json({**SECOND, "overview": "The profile's older expedition is available in the local library."})
        elif path == f"/api/v2/catalog/people/{PERSON}":
            if not self.authorized() or query:
                self.reject_people()
                return
            with self.server.state_lock:
                self.server.people_reads.append(PERSON)
            self.json({"id": int(PERSON), "name": "Alex Vale", "bio": "Captain Meridian led the second expedition.",
                       "birth_date": "1975-01-22", "birthplace": "Cedar Point",
                       "imdb_id": "nm0085312", "tmdb_id": 70851,
                       "photo_url": "/api/v2/artwork/people/fixture.png?sig=portrait"})
        elif path == "/api/v2/catalog" and query.get("source") == ["person"]:
            self.filmography(query)
        elif path == "/api/v2/artwork/people/fixture.png" and query == {"sig": ["portrait"]}:
            self.response(200, PIXEL, "image/png")
        else:
            super().do_GET()

    def reject_people(self):
        with self.server.state_lock:
            self.server.rejections += 1
        self.json({"code": "person_access_denied"}, 403)

    def filmography(self, query):
        cursor = query.pop("cursor", None)
        expected = {"source": ["person"], "person_id": [PERSON], "sort": ["-release_date"],
                    "image_size": ["medium"], "limit": ["100"]}
        if not self.authorized() or query != expected or cursor not in (None, ["older-person-page"]):
            self.reject_people()
            return
        with self.server.state_lock:
            self.server.filmography_cursors.append(cursor[0] if cursor else None)
        if cursor is None:
            self.json({"items": [FIRST], "page": {"has_more": True, "next_cursor": "older-person-page"}})
        else:
            self.json({"items": [FIRST, SECOND, {"content_id": "season-person", "type": "season", "title": "Season Container"}],
                       "page": {"has_more": True, "next_cursor": "older-person-page"}})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8112)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), PeopleFixture) as server:
        server.state_lock = threading.Lock()
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        server.people_reads = []
        server.filmography_cursors = []
        server.opened_titles = []
        server.rejections = 0
        print(f"MOONFIN_SILO_PEOPLE_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
