#!/usr/bin/env python3
"""Serve authorized saved recordings and exact Direct Play for the native DVR shelves."""

import argparse
import json
import struct
import zlib
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory
from threading import Event, Lock
from urllib.parse import parse_qs, urlsplit

CINEMA = run_path(Path(__file__).with_name("run-cinema-mode-fixture.py"))
MEDIA = CINEMA["SHARED"]
TOKEN = CINEMA["TOKEN"]
ROUTE = "/LiveTv/Recordings"
SOURCE = "the-recorded-film-source"
TIMERS = "/LiveTv/Timers"
PROGRAMS = "/LiveTv/Programs"
ARTWORK_TAGS = ("fixture-recording-primary-1", "fixture-recording-primary-2")
BACKDROP_TAGS = ("fixture-recording-backdrop-1", "fixture-recording-backdrop-2")
ARTWORK_COLORS = ((232, 31, 181), (24, 191, 116))
HERO_TAGS = ("fixture-saved-hero-original", "fixture-saved-hero-held")
HERO_DENIED = "fixture-saved-hero-denied"
CATEGORIES = [
    ("series", "IsSeries", "Recorded Series Episode", "Episode"),
    ("sports", "IsSports", "Recorded Sports Event", "Movie"),
    ("kids", "IsKids", "Recorded Kids Program", "Movie"),
]


def saved_recordings(provider, categories):
    ids = [str(number) for number in range(51, 56)] if provider == "emby" else [
        f"aaaa000000000000000000000000000{number}" for number in range(1, 6)
    ]
    recent, movie, refused, replaced, older = ids
    recordings = {
        recent: CINEMA["media"](recent, "Recent Documentary Recording", kind="Recording"),
        movie: CINEMA["media"](movie, "Archive Movie Recording", CINEMA["source"](SOURCE, "Recorded Film")),
        refused: CINEMA["media"](refused, "Revoked Movie Recording", kind="Movie"),
        replaced: CINEMA["media"](replaced, "Replaced Movie Recording", kind="Movie"),
        older: CINEMA["media"](older, "Older Channel Recording", kind="Recording"),
    }
    sources = {movie: SOURCE}
    category_ids = {}
    if categories:
        for number, (name, _, title, kind) in enumerate(CATEGORIES, start=6):
            identifier = str(50 + number) if provider == "emby" else f"aaaa000000000000000000000000000{number}"
            source = "recording-source-" + name
            recordings[identifier] = CINEMA["media"](identifier, title, CINEMA["source"](source, title), kind=kind)
            sources[identifier] = source
            category_ids[name] = identifier
    return ids, recordings, sources, category_ids


def upcoming_recordings(provider):
    now = datetime.now(timezone.utc).replace(microsecond=0)

    def identifier(number):
        return str(number) if provider == "emby" else f"beef{number:028x}"

    channel = {"Id": identifier(60), "Name": "DVR Airing Channel", "ChannelNumber": "8.1"}
    timers = {}
    programmes = {}
    for number, title, start, end, status in [
        (61, "Pending Upcoming Timer", 1800, 3600, "New"),
        (62, "Active Upcoming Timer", -300, 3600, "InProgress"),
        (63, "Upcoming Timer Without Airing", 4200, 6000, "New"),
        (64, "Outside Next 24 Hours", 90000, 93600, "New"),
        (65, "Cancelled Upcoming Timer", 3200, 4000, "Cancelled"),
        (66, "Completed Upcoming Timer", -1800, 4000, "Completed"),
        (67, "Failed Upcoming Timer", 2200, 4000, "Error"),
        (68, "Ended Upcoming Timer", -1800, -60, "New"),
        (69, "Unset Upcoming Timer", None, 4000, "New"),
    ]:
        timer_id = identifier(number)
        program_id = identifier(number + 20)
        start_date = (now + timedelta(seconds=start)).isoformat() if start is not None else "0001-01-01T00:00:00.0000000Z"
        end_date = (now + timedelta(seconds=end)).isoformat()
        timer = {"Id": timer_id, "Name": title, "ChannelId": channel["Id"], "ChannelName": channel["Name"],
                 "StartDate": start_date, "EndDate": end_date, "Status": status}
        if number in (61, 62):
            programme = {"Id": program_id, "ChannelId": channel["Id"], "StartDate": start_date, "EndDate": end_date,
                         "Name": title.replace("Timer", "Airing"), "Overview": "Confirmed overview for " + title,
                         "EpisodeTitle": "Exact episode", "ParentIndexNumber": 2, "IndexNumber": 3}
            timer["ProgramInfo"] = {**programme, "Overview": "Unverified embedded summary"}
            if number == 61:
                timer["ProgramId"] = program_id
            programmes[timer_id] = programme
        timers[timer_id] = timer
    return channel, timers, programmes


def primary_png(color):
    width, height = 96, 64

    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))

    def scanline():
        return b"\x00" + bytes(color) * width

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(scanline() * height)) + chunk(b"IEND", b""))


class Fixture(CINEMA["Fixture"]):
    def record(self, key, value):
        with self.server.lock:
            self.server.state[key].append(value)

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        path = route.path
        if path == "/fixture/saved-state":
            with self.server.lock:
                return self.data(self.server.state)
        if self.server.detail_hero and path.startswith("/Items/") and "/Images/" in path:
            return self.saved_recording_hero(path, query)
        if self.server.artwork and path == "/fixture/recording-image-redirect-target":
            self.record("artworkRedirectHits", path)
            return self.reply(418)
        if self.server.artwork and path.startswith("/Items/") and "/Images/" in path:
            return self.recording_image(path, query)
        if path == "/Moonfin/Ping" or path == "/Moonfin/LiveTv/Recordings/Incomplete":
            if not self.headers.get("Authorization", "").startswith("MediaBrowser ") or f'Token="{TOKEN}"' not in self.headers.get("Authorization", ""):
                return self.reply(401)
            if path == "/Moonfin/Ping":
                return self.data({"incompleteRecordingsSupported": True})
            received = set(query.get("itemIds", [""])[0].split(","))
            if not received or not received.issubset(self.server.recordings):
                return self.reply(403)
            self.record("incompleteReads", sorted(received))
            incomplete = {self.server.recent_id, self.server.category_ids.get("series")}
            return self.data([
                {"itemId": identifier, "recordedMinutes": 10, "expectedMinutes": 30}
                for identifier in sorted(received & incomplete)
            ])
        if path in ("/Users/Me", "/Users/viewer"):
            if not self.authorized():
                return self.reply(401)
            return self.data({"Id": "viewer", "Name": "Viewer", "Policy": {"EnableLiveTvManagement": True}})
        if path == "/LiveTv/Channels":
            if not self.authorized():
                return self.reply(401)
            if self.server.upcoming and self.server.phase != "lineup-revoked":
                if query not in ({"UserId": ["viewer"], "AddCurrentProgram": ["true"], "EnableUserData": ["true"]},
                                 {"UserId": ["viewer"], "Limit": ["1"]}):
                    self.record("invalidReads", self.path)
                    return self.reply(422)
                return self.data({"Items": [self.server.upcoming_channel], "TotalRecordCount": 1})
            return self.data({"Items": [], "TotalRecordCount": 0})
        if path == TIMERS:
            if not self.authorized() or query != {"UserId": ["viewer"]}:
                self.record("invalidReads", self.path)
                return self.reply(403)
            if not self.server.upcoming:
                return self.data({"Items": [], "TotalRecordCount": 0})
            self.record("timerLists", self.server.phase)
            return self.data({"Items": list(self.server.upcoming_timers.values()), "TotalRecordCount": len(self.server.upcoming_timers)})
        if self.server.upcoming and path.startswith(TIMERS + "/"):
            identifier = path.removeprefix(TIMERS + "/")
            if not self.authorized() or query or identifier not in self.server.upcoming_programmes:
                self.record("invalidReads", self.path)
                return self.reply(403)
            self.record("timerDetails", {"id": identifier, "phase": self.server.phase})
            if self.server.phase == "revoked":
                return self.reply(403)
            timer = self.server.upcoming_timers[identifier]
            if self.server.phase == "timer-replaced":
                timer = {**timer, "ProgramId": self.server.upcoming_channel["Id"], "ProgramInfo": None}
            return self.data(timer)
        if self.server.upcoming and path.startswith(PROGRAMS + "/"):
            identifier = path.removeprefix(PROGRAMS + "/")
            programme = next((value for value in self.server.upcoming_programmes.values()
                              if value["Id"] == identifier), None)
            if not self.authorized() or query != {"UserId": ["viewer"]} or programme is None:
                self.record("invalidReads", self.path)
                return self.reply(403)
            self.record("programDetails", {"id": identifier, "phase": self.server.phase})
            if self.server.phase == "program-moved":
                start = datetime.fromisoformat(programme["StartDate"])
                programme = {**programme, "StartDate": (start + timedelta(minutes=1)).isoformat()}
            if self.server.phase == "program-replaced":
                programme = {**programme, "Id": self.server.upcoming_channel["Id"]}
            return self.data(programme)
        if self.server.upcoming and (path == PROGRAMS or path.startswith("/LiveStreams/") or path.endswith(".m3u8")):
            self.record("invalidReads", self.path)
            return self.reply(403)
        if path == ROUTE:
            if not self.authorized():
                return self.reply(401)
            shared = {"UserId": ["viewer"], "Fields": ["Overview"], "EnableImages": ["true"]}
            if query == dict(shared, Limit=["40"]):
                scope, ids = "recent", [self.server.recent_id]
            elif query == dict(shared, Limit=["60"], IsMovie=["true"]):
                scope, ids = "movies", [self.server.movie_id]
                if not self.server.category_ids:
                    ids = [self.server.refused_id, self.server.replaced_id] + ids
            elif query == {"UserId": ["viewer"]}:
                scope, ids = "all", list(self.server.recordings)
            else:
                scope = next((name for name, flag, _, _ in CATEGORIES
                              if query == dict(shared, Limit=["60"], **{flag: ["true"]})), None)
                if scope is None:
                    self.record("invalidReads", self.path)
                    return self.reply(422)
                ids = [self.server.category_ids[scope]] if scope in self.server.category_ids else []
            self.record("collections", scope)
            return self.data({"Items": [self.server.recordings[identifier] for identifier in ids], "TotalRecordCount": len(ids)})
        if path.startswith(ROUTE + "/"):
            identifier = path.removeprefix(ROUTE + "/")
            if not self.authorized() or query != {"UserId": ["viewer"]} or identifier not in self.server.recordings:
                self.record("invalidReads", path)
                return self.reply(403)
            self.record("details", identifier)
            if identifier == self.server.refused_id:
                return self.reply(403)
            if identifier == self.server.replaced_id:
                return self.data(self.server.recordings[self.server.movie_id])
            if identifier == self.server.movie_id:
                self.record("movieDetailPhases", self.server.detail_phase)
                if self.server.detail_phase == "revoked":
                    return self.reply(403)
                if self.server.detail_phase == "replaced":
                    return self.data(self.server.recordings[self.server.older_id])
            item = self.server.recordings[identifier]
            if self.server.detail_hero:
                item = {**item, "ParentBackdropItemId": self.server.refused_id,
                        "ParentBackdropImageTags": ["fixture-disallowed-parent-hero"]}
                if identifier == self.server.movie_id:
                    item["BackdropImageTags"] = [HERO_TAGS[self.server.hero_version], "fixture-unselected-hero-index-one"]
                if identifier == self.server.recent_id:
                    item["BackdropImageTags"] = [HERO_DENIED]
            if self.server.resume and identifier == self.server.movie_id:
                item = {**item, "UserData": {"PlaybackPositionTicks": self.server.bookmark, "Played": False}}
            if self.server.favorite:
                with self.server.lock:
                    favorite = identifier in self.server.favorites
                    self.server.state["favoriteEvents"].append({
                        "method": "GET", "path": path, "user": "viewer", "enabled": favorite,
                    })
                item = {**item, "UserData": {**item.get("UserData", {}), "IsFavorite": favorite}}
            return self.data({**item, "Overview": "Exact saved synopsis for " + item["Name"],
                              "EpisodeTitle": "Fixture broadcast edition", "ChannelName": "Fixture DVR Channel",
                              "StartDate": "2026-01-08T13:00:00Z", "EndDate": "2026-01-08T13:45:00Z"})
        if path.startswith("/Videos/") and path.endswith("/stream"):
            identifier = path.split("/")[2]
            source = self.server.playable_sources.get(identifier)
            with self.server.lock:
                session = self.server.sessions.get(query.get("PlaySessionId", [""])[0])
            if (
                source is None or session != (identifier, source)
                or query.get("MediaSourceId") != [source] or query.get("api_key") != [TOKEN]
                or query.get("Static") != ["true"]
            ):
                self.record("invalidReads", path)
                return self.reply(403)
            if self.command == "GET":
                self.record("streams", identifier)
            return self.serve_movie()
        return super().do_GET()

    def saved_recording_hero(self, path, query):
        identifier = path.split("/")[2]
        tag = query.get("tag", [None])[0]
        version = self.server.hero_version
        tags = {self.server.movie_id: HERO_TAGS[version], self.server.recent_id: HERO_DENIED}
        if (not self.authorized() or self.headers.get("Accept") != "image/*"
                or path != f"/Items/{identifier}/Images/Backdrop/0" or not tag or tag != tags.get(identifier)
                or query != {"tag": [tag], "maxWidth": ["800"], "maxHeight": ["800"]}):
            self.record("invalidReads", self.path)
            return self.reply(403)
        self.record("heroReads", {"id": identifier, "tag": tag, "route": path,
                                  "version": version if identifier == self.server.movie_id else None})
        if identifier == self.server.recent_id:
            return self.reply(403)
        if version == 1 and not self.server.release_hero.wait(timeout=30):
            return self.reply(503)
        png = primary_png(ARTWORK_COLORS[version])
        try:
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(png)))
            self.end_headers()
            self.wfile.write(png)
        except (BrokenPipeError, ConnectionResetError):
            pass
        self.record("heroCompletions", tag)

    def recording_image(self, path, query):
        components = path.split("/")
        identifier = components[2]
        tag = query.get("tag", [None])[0]
        tags = self.server.recorded_artwork_tags
        suffix = ["Images", "Backdrop", "0"] if self.server.backdrop else ["Images", "Primary"]
        scale = "400" if self.server.backdrop else "300"
        available = {self.server.recent_id: tags,
                     self.server.refused_id: ("fixture-recording-denied",),
                     self.server.replaced_id: ("fixture-recording-redirect",)}
        expected_query = {"tag": [tag], "maxWidth": [scale], "maxHeight": [scale]}
        if (not self.authorized() or self.headers.get("Accept") != "image/*" or components[3:] != suffix
                or tag not in available.get(identifier, ()) or query != expected_query):
            self.record("invalidReads", self.path)
            return self.reply(403)
        with self.server.lock:
            version = self.server.artwork_version if identifier == self.server.recent_id else None
            self.server.state["artworkReads"].append({"id": identifier, "tag": tag, "route": path, "version": version})
        if identifier == self.server.refused_id:
            return self.reply(403)
        if identifier == self.server.replaced_id:
            self.send_response(302)
            self.send_header("Location", "/fixture/recording-image-redirect-target")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if version == 1 and not self.server.release_artwork.wait(timeout=20):
            return self.reply(503)
        png = primary_png(ARTWORK_COLORS[version])
        self.send_response(200)
        self.send_header("Content-Type", "image/png")
        self.send_header("Content-Length", str(len(png)))
        self.end_headers()
        try:
            self.wfile.write(png)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_POST(self):
        route = urlsplit(self.path)
        path = route.path
        if self.server.favorite and (path.startswith("/UserFavoriteItems/") or "/FavoriteItems/" in path):
            return self.change_favorite(route)
        if self.server.detail_hero and path == "/fixture/hold-saved-hero":
            self.server.hero_version = 1
            return self.reply(204)
        if self.server.detail_hero and path == "/fixture/release-saved-hero":
            self.server.release_hero.set()
            return self.reply(204)
        if self.server.resume and path == "/fixture/advance-recorded-bookmark":
            self.server.bookmark = 160_000_000
            return self.reply(204)
        if path.startswith("/fixture/recorded-detail/"):
            phase = path.removeprefix("/fixture/recorded-detail/")
            if phase not in ("valid", "revoked", "replaced"):
                return self.reply(404)
            self.server.detail_phase = phase
            return self.reply(204)
        if self.server.artwork and path == "/fixture/recording-image-replace":
            with self.server.lock:
                item = self.server.recordings[self.server.recent_id]
                self.server.artwork_version = 1
                if self.server.backdrop:
                    item["BackdropImageTags"] = [self.server.recorded_artwork_tags[1], "fixture-unselected-backdrop-index-one"]
                else:
                    item["ImageTags"] = {"Primary": ARTWORK_TAGS[1]}
            return self.reply(204)
        if self.server.artwork and path == "/fixture/recording-image-release":
            self.server.release_artwork.set()
            return self.reply(204)
        if self.server.upcoming and path.startswith("/fixture/upcoming/"):
            phase = path.removeprefix("/fixture/upcoming/")
            if phase not in ("valid", "revoked", "lineup-revoked", "timer-replaced", "program-moved", "program-replaced"):
                return self.reply(404)
            self.server.phase = phase
            return self.reply(204)
        if path.startswith("/Items/") and path.endswith("/PlaybackInfo"):
            identifier = path.split("/")[2]
            self.record("negotiations", identifier)
            if identifier not in self.server.playable_sources or parse_qs(route.query).get("userId") != ["viewer"]:
                return self.reply(403)
            return super().do_POST()
        phases = {"/Sessions/Playing": "start", "/Sessions/Playing/Progress": "progress", "/Sessions/Playing/Stopped": "stop"}
        if path in phases:
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or "{}")
            with self.server.lock:
                session = self.server.sessions.get(body.get("PlaySessionId"))
            identifier = body.get("ItemId")
            source = self.server.playable_sources.get(identifier)
            if not self.authorized() or source is None or session != (identifier, source) or body.get("MediaSourceId") != source:
                self.record("invalidWrites", path)
                return self.reply(403)
            self.record("reports", {"phase": phases[path], "id": identifier, "position": body.get("PositionTicks")})
            return self.reply(204)
        if path.startswith("/LiveTv/") or path.startswith("/Moonfin/LiveTv/"):
            self.record("invalidWrites", path)
            return self.reply(403)
        return super().do_POST()

    def do_DELETE(self):
        route = urlsplit(self.path)
        if self.server.favorite:
            return self.change_favorite(route)
        self.record("invalidWrites", route.path)
        return self.reply(403)

    def change_favorite(self, route):
        identifier = self.server.movie_id
        container = "/Users/viewer/FavoriteItems/" if self.server.provider == "emby" else "/UserFavoriteItems/"
        if (not self.authorized() or route.query or route.path != container + identifier
                or self.server.detail_phase != "valid"):
            self.record("invalidWrites", route.path)
            return self.reply(403)
        enabled = self.command == "POST"
        with self.server.lock:
            if enabled:
                self.server.favorites.add(identifier)
            else:
                self.server.favorites.discard(identifier)
            self.server.state["favoriteEvents"].append({
                "method": self.command, "path": route.path, "user": "viewer", "enabled": enabled,
            })
        return self.data({"ItemId": identifier, "IsFavorite": enabled})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("provider", choices=("jellyfin", "emby"))
    parser.add_argument("--categories", action="store_true")
    parser.add_argument("--next-24", action="store_true")
    parser.add_argument("--resume", action="store_true")
    parser.add_argument("--artwork", action="store_true")
    parser.add_argument("--backdrop", action="store_true")
    parser.add_argument("--detail-hero", action="store_true")
    parser.add_argument("--favorite", action="store_true")
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-saved-recordings-") as work:
        movie = MEDIA["fixture_media"](Path(work))
        with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
            server.movie = movie
            server.provider = args.provider
            server.resume = args.resume
            server.bookmark = 120_000_000
            server.upcoming = args.next_24
            server.artwork = args.artwork or args.backdrop
            server.backdrop = args.backdrop
            server.detail_hero = args.detail_hero
            server.favorite = args.favorite
            server.favorites = set()
            server.hero_version = 0
            server.release_hero = Event()
            server.phase = "valid"
            server.detail_phase = "valid"
            if args.next_24:
                server.upcoming_channel, server.upcoming_timers, server.upcoming_programmes = upcoming_recordings(args.provider)
            ids, server.recordings, server.playable_sources, server.category_ids = saved_recordings(args.provider, args.categories)
            server.recent_id, server.movie_id, server.refused_id, server.replaced_id, server.older_id = ids
            if server.artwork:
                server.release_artwork = Event()
                server.artwork_version = 0
                if not server.backdrop:
                    server.recorded_artwork_tags = ARTWORK_TAGS
                elif args.provider == "jellyfin":
                    server.recorded_artwork_tags = (BACKDROP_TAGS[0], BACKDROP_TAGS[0])
                else:
                    server.recorded_artwork_tags = BACKDROP_TAGS
                for identifier, tags in (
                    (server.recent_id, {"Primary": ARTWORK_TAGS[0]}),
                    (server.refused_id, {"Primary": "fixture-recording-denied"}),
                    (server.replaced_id, {"Primary": "fixture-recording-redirect"}),
                    (server.older_id, {"Thumb": "fixture-recording-thumb", "Primary": "fixture-recording-lower-priority"}),
                ):
                    item = server.recordings[identifier]
                    if args.backdrop:
                        backdrop_tag = BACKDROP_TAGS[0] if identifier == server.recent_id else tags["Primary"]
                        item["ImageTags"] = {"Thumb": "fixture-own-thumb", "Primary": "fixture-lower-priority-primary"}
                        item["BackdropImageTags"] = ["" if identifier == server.older_id else backdrop_tag,
                                                     "fixture-unselected-backdrop-index-one"]
                    else:
                        item["ImageTags"] = tags
                        if "Thumb" not in tags:
                            item["BackdropImageTags"] = ["fixture-backdrop-without-thumb-priority"]
            server.apple_tv = False
            server.titles = {**CINEMA["TITLES"], **server.recordings}
            server.lock = Lock()
            server.sessions = {}
            server.intro_requests = []
            server.events = []
            server.state = {field: [] for field in (
                "collections", "details", "streams", "negotiations", "reports",
                "invalidReads", "invalidWrites", "incompleteReads",
                "timerLists", "timerDetails", "programDetails",
                "artworkReads", "artworkRedirectHits",
                "movieDetailPhases",
                "heroReads", "heroCompletions",
                "favoriteEvents",
            )}
            print(f"http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
