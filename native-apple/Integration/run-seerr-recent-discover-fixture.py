#!/usr/bin/env python3
"""Serve the two Seerr recent Discover feeds for distinct signed Jellyfin viewers."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Event, Lock
from urllib.parse import parse_qs, urlsplit
import json

ROOT = "/Moonfin/Seerr/Api"
USERS = {
    "viewer": {"id": 31, "displayName": "Fixture Viewer", "permissions": 32},
    "reviewer": {"id": 32, "displayName": "Fixture Reviewer", "permissions": 67_108_880},
}
TITLES = {
    4: {"id": 4, "title": "Trending Sample"},
    64: {"id": 64, "title": "Adult Trending Result", "adult": True},
    65: {"id": 65, "title": "Available Trending Result", "mediaInfo": {"status": 5}},
    90: {"id": 90, "title": "Exact Watchlist Movie Details"},
    74: {"id": 74, "title": "New Library Film", "mediaInfo": {"status": 5}},
    85: {"id": 85, "title": "Own Recent Request", "mediaInfo": {"status": 2}},
    87: {"id": 87, "title": "Another Viewer's Request", "mediaInfo": {"status": 2}},
}
EXPANDED_SHELVES = {
    "/discover/movies": [
        {"id": 934, "title": "Popular Exact Movie"},
        {"id": 934, "title": "Duplicate Popular Movie"},
        {"id": 935, "mediaType": "tv", "name": "Wrong Kind Popular Series"},
        {"id": 936, "title": "Already Available Movie", "mediaInfo": {"status": 5}},
        {"id": 937, "title": "Partially Available Movie", "mediaInfo": {"status": 4}},
        {"id": 938, "title": "Adult Popular Movie", "adult": True},
        {"id": 939, "title": "Blocked Popular Movie", "mediaInfo": {"status": 6}},
    ],
    "/discover/tv": [{"id": 934, "name": "Popular Exact Series"}],
    "/discover/movies/upcoming": [{"id": 941, "title": "Upcoming Exact Movie"}],
    "/discover/tv/upcoming": [{"id": 942, "name": "Upcoming Exact Series"}],
}
CATEGORY_GENRES = {
    "/discover/genreslider/movie": [
        {"id": 28, "name": "Fixture Movie Action", "backdrops": ["/movie-category.jpg"]},
        {"id": 28, "name": "Duplicate Fixture Movie Action"},
        {"id": 0, "name": "Invalid Fixture Genre"},
    ],
    "/discover/genreslider/tv": [{"id": 28, "name": "Fixture Series Action"}],
}
CATEGORY_FILTERS = {
    ("/discover/movies", "genre", "28"): (951, "Category Movie", "title", "movie"),
    ("/discover/tv", "genre", "28"): (951, "Category Series", "name", "tv"),
    ("/discover/movies", "studio", "2"): (953, "Category Studio Movie", "title", "movie"),
    ("/discover/tv", "network", "213"): (954, "Category Network Series", "name", "tv"),
}
INLINE_SOURCES = [
    {"id": 82, "type": 13, "order": 3, "title": "Inline Film Shelf", "data": "2301"},
    {"id": 83, "type": 20, "order": 1, "title": "Disabled Inline Shelf", "data": "US,77", "enabled": False},
    {"id": 84, "type": 4, "title": "Duplicate Built-In Shelf"},
    {"id": 21, "type": 21, "order": 0, "title": "Inline Series Shelf", "data": "GB,10"},
    {"id": 82, "type": 13, "title": "Duplicate Inline Shelf", "data": "4422"},
]

REQUESTS = [
    {"id": 54, "type": "movie", "status": 1, "requestedBy": {"id": 99},
     "media": {"id": 511, "tmdbId": 87, "status": 2}},
    {"id": 52, "type": "movie", "status": 1, "requestedBy": USERS["viewer"],
     "media": {"id": 510, "tmdbId": 85, "status": 2}},
]


def issue(identifier, owner, status, kind, title, message):
    return {
        "id": identifier, "createdBy": USERS[owner], "status": status, "issueType": 1,
        "media": {"id": identifier + 100, "mediaType": kind, "tmdbId": identifier + 620, "title": title},
        "comments": [{"id": identifier + 500, "message": message, "user": USERS[owner]}],
    }


class Fixture(BaseHTTPRequestHandler):
    discover_shelves = False
    shortcuts = False
    browse_result_filters = False
    owned_issue_status = False
    genre_browse = False
    genre_held = Event()
    genre_released = Event()
    genre_finished = Event()
    issues = {
        81: issue(81, "viewer", 1, "movie", "Exact Film Issue", "Originally reported picture judder."),
        82: issue(82, "reviewer", 1, "tv", "Another Viewer's Issue", "Another viewer's report."),
        83: issue(83, "viewer", 2, "movie", "Previously Resolved Issue", "Already resolved."),
        84: issue(84, "viewer", 1, "tv", "Stale Issue Status", "An earlier open report."),
    }
    issue_events = []
    expanded_shelves = False
    category_shelves = False
    inline_managed_shelves = False
    inline_managed_continuation = False
    managed_rail_retry = False
    hold_watchlist = Event()
    watchlist_held = Event()
    watchlist_released = Event()
    fail_managed_settings = Event()
    hold_managed_page = Event()
    managed_page_held = Event()
    managed_page_released = Event()
    managed_page_finished = Event()
    state_lock = Lock()
    reads = []
    mutations = []
    unauthorized = []

    def observe(self, username, path, query):
        with self.state_lock:
            self.reads.append({"user": username, "path": path, "requestedBy": query.get("requestedBy", [None])[0],
                               "query": {key: values[0] for key, values in query.items() if len(values) == 1}})

    def do_PUT(self):
        if self.discover_shelves or self.owned_issue_status:
            with self.state_lock:
                self.mutations.append(f"PUT {urlsplit(self.path).path}")
        self.respond({}, 404)

    def do_DELETE(self):
        if self.discover_shelves or self.owned_issue_status:
            with self.state_lock:
                self.mutations.append(f"DELETE {urlsplit(self.path).path}")
        self.respond({}, 404)

    def respond(self, value, status=200):
        body = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        path = urlsplit(self.path).path
        if self.owned_issue_status and path.startswith(ROOT + "/issue/"):
            owner = 'Token="fixture-viewer"' in self.headers.get("Authorization", "")
            identifier, _, change = path.removeprefix(ROOT + "/issue/").partition("/")
            item_id = int(identifier) if identifier.isdigit() else 0
            with self.state_lock:
                item = self.issues.get(item_id)
                self.issue_events.append({"method": "POST", "id": item_id, "change": change, "viewer": owner})
                if owner and item and item["createdBy"]["id"] == USERS["viewer"]["id"] and change in ("open", "resolved"):
                    item["status"] = 1 if change == "open" else 2
                    self.respond(item)
                else:
                    self.respond({}, 403)
            return
        if path != "/Users/AuthenticateByName":
            if self.discover_shelves or self.owned_issue_status:
                with self.state_lock:
                    self.mutations.append(f"POST {urlsplit(self.path).path}")
            self.respond({}, 404)
            return
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        username = payload.get("Username")
        if username not in USERS or payload != {"Username": username, "Pw": ""}:
            self.respond({}, 401)
            return
        self.respond({"User": {"Id": username, "Name": USERS[username]["displayName"]},
                      "AccessToken": f"fixture-{username}"})

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        if self.discover_shelves and path.startswith("/shelf-fixture/"):
            choice = path.rsplit("/", 1)[-1]
            if choice == "state":
                with self.state_lock:
                    self.respond({"reads": self.reads, "mutations": self.mutations, "unauthorized": self.unauthorized,
                                  "held": self.watchlist_held.is_set(), "managedHeld": self.managed_page_held.is_set(),
                                  "managedFinished": self.managed_page_finished.is_set(),
                                  "genreHeld": self.genre_held.is_set(), "genreFinished": self.genre_finished.is_set()})
            elif self.genre_browse and choice == "release-genre":
                self.genre_released.set()
                self.respond({"released": True})
            elif choice == "hold":
                self.hold_watchlist.set()
                self.respond({"holding": True})
            elif choice == "release":
                self.watchlist_released.set()
                self.respond({"released": True})
            elif self.inline_managed_shelves and choice == "fail-managed-settings":
                self.fail_managed_settings.set()
                self.respond({"failing": True})
            elif self.inline_managed_shelves and choice == "hold-managed-page":
                self.hold_managed_page.set()
                self.respond({"holding": True})
            elif self.inline_managed_shelves and choice == "release-managed-page":
                self.managed_page_released.set()
                self.respond({"released": True})
            else:
                self.respond({}, 404)
            return
        if path == "/System/Info/Public":
            self.respond({"ServerName": "Seerr Recent Discover Fixture"})
            return
        auth = self.headers.get("Authorization", "")
        username = next((name for name in USERS if f'Token="fixture-{name}"' in auth), None)
        if username is None:
            if (self.category_shelves or self.inline_managed_shelves or self.genre_browse) and path.startswith(ROOT + "/"):
                with self.state_lock:
                    self.unauthorized.append(path.removeprefix(ROOT))
            self.respond({}, 401)
            return
        if self.owned_issue_status and path == "/fixture/owned-issue-state":
            if username != "viewer":
                self.respond({}, 403)
                return
            with self.state_lock:
                self.respond({
                    "reads": [read for read in self.reads if read["path"].startswith("/issue")],
                    "events": self.issue_events,
                    "unexpectedMutations": self.mutations,
                    "statuses": {key: item["status"] for key, item in self.issues.items()},
                })
            return
        if (self.discover_shelves or self.owned_issue_status) and path.startswith(ROOT + "/"):
            self.observe(username, path.removeprefix(ROOT), parse_qs(url.query))
        if path == "/Moonfin/Seerr/Status":
            self.respond({"enabled": True, "authenticated": True, "seerrUserId": USERS[username]["id"]})
        elif path == f"/Users/{username}/Items/Latest":
            self.respond([])
        elif path.startswith(("/Items", "/Shows", "/UserItems/Resume",
                              f"/Users/{username}/Items", f"/Users/{username}/Views")):
            self.respond({"Items": [], "TotalRecordCount": 0})
        elif path == ROOT + "/auth/me":
            user = USERS[username]
            if self.shortcuts and username == "reviewer":
                user = dict(user, permissions=user["permissions"] | 2_097_152)
            if self.owned_issue_status and username == "viewer":
                user = dict(user, permissions=user["permissions"] | 2_097_152 | 4_194_304)
            self.respond(user)
        elif self.owned_issue_status and (path == ROOT + "/issue" or path.startswith(ROOT + "/issue/")):
            self.read_issue(username, path.removeprefix(ROOT), parse_qs(url.query))
        elif self.owned_issue_status and path == ROOT + "/movie/701":
            self.respond({"id": 701, "title": "Exact Film Issue"})
        elif self.inline_managed_shelves and path == ROOT + "/settings/discover":
            if url.query:
                self.respond({}, 422)
            elif username == "viewer" and self.fail_managed_settings.is_set():
                self.fail_managed_settings.clear()
                self.respond({}, 503)
            elif username == "reviewer":
                self.respond([dict(INLINE_SOURCES[0], title="Reviewer Managed Shelf", data="2311")])
            else:
                self.respond(INLINE_SOURCES)
        elif self.inline_managed_shelves and path in (ROOT + "/discover/movies", ROOT + "/discover/tv") and any(
                key in parse_qs(url.query) for key in ("keywords", "watchRegion")):
            self.managed_page(username, path.removeprefix(ROOT), parse_qs(url.query))
        elif self.inline_managed_shelves and path == ROOT + "/movie/965":
            self.respond({"id": 965, "title": "Exact Inline Managed Film Details"})
        elif self.genre_browse and path.removeprefix(ROOT) in ("/discover/genreslider/movie", "/genres/movie"):
            self.respond([{"id": 18, "name": "Drama"}, {"id": 28, "name": "Action"}])
        elif self.genre_browse and path.removeprefix(ROOT) in ("/discover/genreslider/tv", "/genres/tv"):
            self.respond([{"id": 18, "name": "Drama"}, {"id": 10759, "name": "Action & Adventure"}])
        elif self.genre_browse and path == ROOT + "/languages":
            self.respond([{"iso_639_1": "en", "name": "English"}])
        elif self.genre_browse and path in (ROOT + "/discover/movies", ROOT + "/discover/tv"):
            self.genre_page(path.removeprefix(ROOT), parse_qs(url.query))
        elif self.genre_browse and path == ROOT + "/tv/9811":
            self.respond({"id": 9811, "name": "Exact Anchored Series Details"})
        elif self.inline_managed_shelves and path.removeprefix(ROOT) in CATEGORY_GENRES:
            self.respond([])
        elif self.category_shelves and path.removeprefix(ROOT) in CATEGORY_GENRES:
            route = path.removeprefix(ROOT)
            if url.query:
                self.respond({}, 422)
                return
            with self.state_lock:
                attempt = sum(entry["path"] == route and entry["user"] == username for entry in self.reads)
            if route.endswith("/tv") and attempt == 1:
                self.respond({}, 503)
                return
            self.respond(CATEGORY_GENRES[route])
        elif self.category_shelves and path in (ROOT + "/discover/movies", ROOT + "/discover/tv") and any(
                key in parse_qs(url.query) for key in ("genre", "studio", "network")):
            self.category_page(path.removeprefix(ROOT), parse_qs(url.query))
        elif self.category_shelves and path == ROOT + "/movie/955":
            self.respond({"id": 955, "title": "Exact Category Movie Details"})
        elif self.category_shelves and path == ROOT + "/tv/951":
            self.respond({"id": 951, "name": "Exact Category Series Details"})
        elif self.browse_result_filters and path in (ROOT + "/discover/movies", ROOT + "/discover/tv"):
            self.browse_result_filter_page(path.removeprefix(ROOT), parse_qs(url.query))
        elif self.browse_result_filters and path == ROOT + "/movie/914":
            self.respond({"id": 914, "title": "Exact Filtered Movie Details", "mediaInfo": {"status": 4}})
        elif self.browse_result_filters and path == ROOT + "/tv/914":
            self.respond({"id": 914, "name": "Exact Filtered Series Details", "mediaInfo": {"status": 5}})
        elif self.shortcuts and path in (ROOT + "/discover/movies", ROOT + "/discover/tv"):
            self.shortcut_browse(path.removeprefix(ROOT), parse_qs(url.query))
        elif self.shortcuts and path == ROOT + "/genres/movie":
            self.respond([{"id": 18, "name": "Drama"}])
        elif self.shortcuts and path == ROOT + "/languages":
            self.respond([{"iso_639_1": "en", "name": "English"}])
        elif self.expanded_shelves and path.removeprefix(ROOT) in EXPANDED_SHELVES:
            if parse_qs(url.query) != {"page": ["1"]}:
                self.respond({}, 422)
                return
            self.respond({"page": 1, "totalPages": 1, "results": EXPANDED_SHELVES[path.removeprefix(ROOT)]})
        elif self.expanded_shelves and path == ROOT + "/movie/934":
            self.respond({"id": 934, "title": "Exact Popular Movie Details"})
        elif self.expanded_shelves and path == ROOT + "/tv/934":
            self.respond({"id": 934, "name": "Exact Popular Series Details"})
        elif path == ROOT + "/discover/trending":
            entries = [TITLES[key] for key in ((4, 64, 65) if self.discover_shelves else (4,))]
            if self.shortcuts:
                entries = [dict(entries[0], backdropPath="/movie-shortcut.jpg"),
                           {"id": 4, "name": "Trending Series", "mediaType": "tv", "backdropPath": "/series-shortcut.jpg"},
                           *entries[1:]]
            self.respond({"page": 1, "totalPages": 1, "results": entries})
        elif self.discover_shelves and path == ROOT + "/discover/watchlist":
            if parse_qs(url.query) != {"page": ["1"]}:
                self.respond({}, 422)
                return
            if username == "reviewer" and self.hold_watchlist.is_set():
                self.watchlist_held.set()
                self.watchlist_released.wait(timeout=90)
            identifier, title = ((90, "Reviewer Watchlist Card") if username == "reviewer"
                                 else (91, "Viewer Watchlist Card"))
            try:
                self.respond({"page": 1, "totalPages": 1, "results": [
                    {"tmdbId": identifier, "title": title, "mediaType": "movie"},
                ]})
            except (BrokenPipeError, ConnectionResetError):
                pass
        elif path == ROOT + "/media":
            if username != "reviewer" or parse_qs(url.query) != {
                    "filter": ["allavailable"], "sort": ["mediaAdded"], "take": ["15"]}:
                self.respond({}, 403)
                return
            if self.discover_shelves:
                with self.state_lock:
                    count = sum(entry["path"] == "/media" for entry in self.reads)
                if count == 1:
                    self.respond({}, 503)
                    return
            self.respond({"results": [
                {"id": 501, "tmdbId": 74, "mediaType": "movie", "status": 5},
                {"id": 502, "tmdbId": 81, "mediaType": "tv", "name": "Fallback Library Series", "status": 4},
            ]})
        elif path == ROOT + "/request":
            expected = {"skip": ["0"], "take": ["15"]}
            if username == "viewer":
                expected["requestedBy"] = ["31"]
            query = parse_qs(url.query)
            if self.shortcuts and query == {"filter": ["pending"], "sort": ["added"], "skip": ["0"], "take": ["25"]}:
                self.respond({"results": REQUESTS} if username == "reviewer" else {}, 200 if username == "reviewer" else 403)
                return
            if query != expected:
                self.respond({}, 403)
                return
            self.respond({"results": REQUESTS})
        elif self.shortcuts and path == ROOT + "/issue":
            if username != "reviewer" or parse_qs(url.query) != {"filter": ["open"], "skip": ["0"], "take": ["20"]}:
                self.respond({}, 403)
                return
            self.respond({"results": [{"id": 81, "issueType": 1, "status": 1, "media": {"title": "Fixture Issue"}}]})
        elif self.shortcuts and path == ROOT + "/issue/count":
            self.respond({"open": 1, "closed": 0} if username == "reviewer" else {}, 200 if username == "reviewer" else 403)
        elif path.startswith(ROOT + "/movie/") and path.rsplit("/", 1)[-1].isdigit():
            title = TITLES.get(int(path.rsplit("/", 1)[-1]))
            self.respond(title or {}, 200 if title else 404)
        elif path.endswith(("/recommendations", "/similar")):
            self.respond({"page": 1, "totalPages": 1, "results": []})
        else:
            self.respond({}, 404)

    def read_issue(self, username, path, query):
        if username != "viewer":
            self.respond({}, 403)
            return
        with self.state_lock:
            if path == "/issue":
                requested = query.get("filter", [None])[0]
                if requested not in ("open", "resolved", "all") or query != {
                    "filter": [requested], "skip": ["0"], "take": ["20"],
                }:
                    self.respond({}, 422)
                    return
                statuses = {"open": 1, "resolved": 2}
                matches = [item for item in self.issues.values() if requested == "all" or item["status"] == statuses[requested]]
                self.respond({"results": matches, "pageInfo": {"results": len(matches)}})
            elif path == "/issue/count":
                open_count = sum(item["status"] == 1 for item in self.issues.values())
                self.respond({"open": open_count, "closed": len(self.issues) - open_count})
            else:
                identifier = path.removeprefix("/issue/")
                item_id = int(identifier) if identifier.isdigit() else 0
                item = self.issues.get(item_id)
                if not item:
                    self.respond({}, 404)
                    return
                if item_id == 84:
                    item["status"] = 2
                self.issue_events.append({"method": "GET", "id": item_id, "viewer": True, "status": item["status"]})
                self.respond(item)

    def genre_page(self, path, query):
        if query == {"page": ["1"]}:
            self.respond({"page": 1, "totalPages": 1, "results": []})
            return
        options = tuple((query.get(key) or [""])[0] for key in ("page", "sortBy", "genre"))
        if set(query) != {"page", "sortBy", "genre"}:
            self.respond({}, 422)
            return
        movie = path == "/discover/movies"
        entries = {
            (True, "1", "popularity.desc", "18"): (1, [{"id": 9800, "title": "Anchored Drama Film"}]),
            (True, "1", "vote_average.desc", "18,28"): (2, [{"id": 9802, "title": "Ranked Drama Action Film"}]),
            (True, "2", "vote_average.desc", "18,28"): (2, [{"id": 9801, "title": "Late Former Movie Page"}]),
            (True, "1", "popularity.desc", "28"): (1, [{"id": 9820, "title": "Anchored Action Film"}]),
            (False, "1", "vote_average.desc", "18"): (2, [{"id": 9810, "name": "Anchored Drama Series"}]),
            (False, "2", "vote_average.desc", "18"): (2, [
                {"id": 9810, "name": "Duplicate Drama Series"},
                {"id": 9811, "name": "Second Drama Series"},
                {"id": 9813, "name": "Blocked Drama Series", "mediaInfo": {"status": 6}},
                {"id": 9814, "title": "Wrong Kind Drama", "mediaType": "movie"},
            ]),
            (False, "1", "vote_average.desc", "18,10759"): (1, [{"id": 9812, "name": "Ranked Drama Adventure Series"}]),
        }
        entry = entries.get((movie, *options))
        if not entry:
            self.respond({}, 422)
            return
        held = movie and options == ("2", "vote_average.desc", "18,28")
        if held:
            self.genre_held.set()
            self.genre_released.wait(timeout=90)
        pages, results = entry
        try:
            self.respond({"page": int(options[0]), "totalPages": pages, "results": results})
        except (BrokenPipeError, ConnectionResetError):
            if not held:
                raise
        finally:
            if held:
                self.genre_finished.set()

    def category_page(self, path, query):
        for (route, parameter, value), (identifier, label, name_key, kind) in CATEGORY_FILTERS.items():
            if path != route or query.get(parameter) != [value]:
                continue
            page = query.get("page")
            if query != {"page": page, "sortBy": ["popularity.desc"], parameter: [value]}:
                break
            if page == ["1"]:
                other_kind = "tv" if kind == "movie" else "movie"
                self.respond({"page": 1, "totalPages": 2 if parameter == "genre" and kind == "movie" else 1, "results": [
                    {"id": identifier, name_key: label},
                    {"id": 956, "title": "Wrong Category Kind", "mediaType": other_kind},
                    {"id": 957, name_key: "Adult Category Result", "adult": True},
                    {"id": 958, name_key: "Blocked Category Result", "mediaInfo": {"status": 6}},
                ]})
                return
            if page == ["2"] and parameter == "genre" and kind == "movie":
                self.respond({"page": 2, "totalPages": 2, "results": [
                    {"id": identifier, "title": label}, {"id": 955, "title": "Second Category Movie"},
                ]})
                return
            break
        self.respond({}, 422)

    def browse_result_filter_page(self, path, query):
        raw_page = query.get("page", [])
        if raw_page == ["1"] and len(query) == 1:
            # The built-in shelf previews are outside this typed Browse scenario.
            self.respond({"page": 1, "totalPages": 1, "results": []})
            return
        if len(raw_page) != 1 or not raw_page[0].isdigit():
            self.respond({}, 422)
            return
        page = int(raw_page[0])
        if path.endswith("/movies"):
            allowed = {"page": raw_page, "sortBy": ["popularity.desc"]}
            if query.get("genre") == ["18"]:
                allowed["genre"] = ["18"]
            if query != allowed or not 1 <= page <= 8:
                self.respond({}, 422)
                return
            titles = {
                1: [
                    {"id": 910, "title": "Beta Pending Film", "mediaInfo": {"status": 2}},
                    {"id": 911, "title": " Alpha Processing Film ", "mediaInfo": {"status": 3, "status4k": 5}},
                    {"id": 912, "title": "4K Only Film", "mediaInfo": {"status": 1, "status4k": 5}},
                ],
                2: [{"id": 913, "title": "Hidden Fixture Film", "adult": True, "mediaInfo": {"status": 5}}],
                3: [{"id": 918, "title": "Blocklisted Fixture Film", "mediaInfo": {"status": 6}}],
                4: [{"id": 914, "name": "Wrong Kind Film Page", "mediaType": "tv", "mediaInfo": {"status": 5}}],
                5: [{"id": 919, "title": "Waiting Film", "mediaInfo": {"status": 1}}],
                6: [{"id": 910, "title": "Duplicate Pending Film", "mediaInfo": {"status": 2}}],
                7: [
                    {"id": 914, "title": "Alpha Partially Available Film", "mediaInfo": {"status": 4}},
                    {"id": 915, "title": "7 Current Film", "mediaInfo": {"status": 5}},
                ],
                8: [
                    {"id": 914, "title": "Duplicate Late Film", "mediaInfo": {"status": 4}},
                    {"id": 916, "title": "Alpha Classic Film", "mediaInfo": {"status": 5}},
                ],
            }
            self.respond({"page": page, "totalPages": 8, "results": titles[page]})
            return
        if query != {"page": raw_page, "sortBy": ["popularity.desc"]} or page not in (1, 2):
            self.respond({}, 422)
            return
        series = [{"id": 920, "name": "Alpha Available Series", "mediaInfo": {"status": 5}}] if page == 1 else [
            {"id": 914, "name": "7 Current Series", "mediaInfo": {"status": 5}},
            {"id": 921, "name": "7 Requested Series", "mediaInfo": {"status": 2}},
        ]
        self.respond({"page": page, "totalPages": 2, "results": series})

    def shortcut_browse(self, path, query):
        page = query.get("page")
        if query == {"page": ["1"]}:
            self.respond({"page": 1, "totalPages": 1, "results": []})
        elif path.endswith("/movies") and query == {"page": ["1"], "sortBy": ["popularity.desc"], "genre": ["18"]}:
            self.respond({"page": 1, "totalPages": 1, "results": [{"id": 204, "title": "Filtered Shortcut Movie"}]})
        elif page in (["1"], ["2"]) and query == {"page": page, "sortBy": ["popularity.desc"]}:
            if path.endswith("/movies"):
                titles = [{"id": 201, "title": "Shortcut Movie"},
                          {"id": 202, "name": "Wrong Browse Kind", "mediaType": "tv"}] if page == ["1"] else [
                              {"id": 203, "title": "Second Shortcut Movie"}]
                self.respond({"page": int(page[0]), "totalPages": 2, "results": titles})
            else:
                self.respond({"page": 1, "totalPages": 1, "results": [{"id": 202, "name": "Shortcut Series"}]})
        else:
            self.respond({}, 422)

    def managed_page(self, username, path, query):
        if path == "/discover/movies" and username == "reviewer" and query == {"keywords": ["2311"], "page": ["1"]}:
            if self.hold_managed_page.is_set():
                self.managed_page_held.set()
                self.managed_page_released.wait(timeout=100)
            try:
                self.respond({"page": 1, "totalPages": 1, "results": [{"id": 969, "title": "Reviewer Scope Only"}]})
            except (BrokenPipeError, ConnectionResetError):
                pass
            finally:
                self.managed_page_finished.set()
        elif path == "/discover/movies" and username == "viewer" and query == {"keywords": ["2301"], "page": ["1"]}:
            more = [
                {"id": identifier, "title": f"Inline Managed Film {identifier}"}
                for identifier in range(970, 977 if self.managed_rail_retry else 981)
            ] if self.inline_managed_continuation else []
            self.respond({"page": 1, "totalPages": 3, "results": [
                {"id": 961, "title": "Inline Managed Film"},
                {"id": 961, "title": "Duplicate Managed Film"},
                {"id": 962, "title": "Available Managed Film", "mediaInfo": {"status": 5}},
                {"id": 963, "title": "Adult Managed Film", "adult": True},
                {"id": 964, "title": "Blocked Managed Film", "mediaInfo": {"status": 6}},
            ] + more})
        elif path == "/discover/movies" and username == "viewer" and query == {"keywords": ["2301"], "page": ["2"]}:
            if self.managed_rail_retry:
                with self.state_lock:
                    attempt = sum(entry["user"] == username and entry["path"] == path and
                                  entry["query"] == {"keywords": "2301", "page": "2"} for entry in self.reads)
                if attempt == 1:
                    self.respond({}, 503)
                    return
            self.respond({"page": 2, "totalPages": 3, "results": [
                {"id": 965, "title": "Partially Available Managed Film", "mediaInfo": {"status": 4}},
                {"id": 967, "title": "Fully Available Later Managed Film", "mediaInfo": {"status": 5}},
            ]})
        elif path == "/discover/movies" and username == "viewer" and query == {"keywords": ["2301"], "page": ["3"]}:
            self.respond({"page": 3, "totalPages": 3, "results": [{"id": 965, "title": "Later Inline Managed Film"}]})
        elif path == "/discover/tv" and username == "viewer" and query == {
                "watchRegion": ["GB"], "watchProviders": ["10"], "page": ["1"]}:
            with self.state_lock:
                attempt = sum(entry["user"] == username and entry["path"] == path and
                              entry["query"].get("watchProviders") == "10" for entry in self.reads)
            if attempt == 1:
                self.respond({}, 503)
            else:
                self.respond({"page": 1, "totalPages": 1, "results": [{"id": 961, "name": "Inline Managed Series"}]})
        else:
            self.respond({}, 422)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--discover-shelves", action="store_true")
    parser.add_argument("--discover-shortcuts", action="store_true")
    parser.add_argument("--browse-result-filters", action="store_true")
    parser.add_argument("--owned-issue-status", action="store_true")
    parser.add_argument("--popular-upcoming-shelves", action="store_true")
    parser.add_argument("--category-shelves", action="store_true")
    parser.add_argument("--genre-browse", action="store_true")
    parser.add_argument("--inline-managed-shelves", action="store_true")
    parser.add_argument("--inline-managed-continuation", action="store_true")
    parser.add_argument("--managed-rail-retry", action="store_true")
    args = parser.parse_args()
    args.inline_managed_continuation |= args.managed_rail_retry
    args.inline_managed_shelves |= args.inline_managed_continuation
    Fixture.inline_managed_continuation = args.inline_managed_continuation
    Fixture.managed_rail_retry = args.managed_rail_retry
    Fixture.discover_shelves = (args.discover_shelves or args.popular_upcoming_shelves or args.category_shelves
                                or args.inline_managed_shelves or args.discover_shortcuts or args.browse_result_filters
                                or args.genre_browse)
    Fixture.shortcuts = args.discover_shortcuts or args.browse_result_filters
    Fixture.browse_result_filters = args.browse_result_filters
    Fixture.owned_issue_status = args.owned_issue_status
    Fixture.expanded_shelves = args.popular_upcoming_shelves or args.category_shelves or args.inline_managed_shelves
    Fixture.category_shelves = args.category_shelves
    Fixture.genre_browse = args.genre_browse
    Fixture.inline_managed_shelves = args.inline_managed_shelves
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_SEERR_RECENT_DISCOVER_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
