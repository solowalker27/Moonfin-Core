#!/usr/bin/env python3
"""Serve the authenticated Silo Requests search, history and explicit writes contract."""

import argparse
import json
import runpy
import socket
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Event, Lock
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-silo-fixture.py")))
MOVIE = {"media_type": "movie", "tmdb_id": 949, "title": "Heat", "year": 1995}
SERIES = {"media_type": "series", "tmdb_id": 949, "title": "Heat: The Series",
          "request": {"state": "pending"}, "overview": "Details of the exact series."}
OWNED = {"media_type": "movie", "tmdb_id": 312, "title": "Owned Heat", "library_content_id": "movie-owned"}
MOVIE_PAYLOAD = {
    **MOVIE, "imdb_id": "tt0113277", "tvdb_id": 819, "overview": "Verified movie synopsis.",
    "poster_path": "/heat.jpg", "backdrop_path": "/heat-backdrop.jpg",
}
MOVIE_REQUEST_ID = "7390012345678901234"
SERIES_PAYLOAD = {"media_type": "series", "tmdb_id": 949, "title": "Heat: The Series", "year": 2022,
                  "tvdb_id": 371980, "overview": "Details of the exact series."}
SERIES_REQUEST_ID = "7390012345678901235"
SERIES_SEASONS = [(0, "missing", False), (1, "available", False), (2, "missing", False),
                  (3, "missing", True), (4, "partial", False), (5, "missing", False), (7, "unknown", False)]
HISTORY_CURSOR = "next/+== ?cursor&"


class RequestsFixture(BASE["Fixture"]):
    def profile_title(self):
        title = super().profile_title()
        if not self.server.library_handoff:
            return title
        return {**title, "title": "Linked Library Movie", "overview": "Exact playable title from the Silo library.",
                "versions": [{"file_id": "fixture-file", "file_name": "Library Fixture Original.mp4", "resolution": "720p"},
                             {"file_id": "fixture-alternate", "file_name": "Library Fixture Alternate.mp4", "resolution": "480p"}]}

    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/fixture/requests":
            with self.server.requests_lock:
                return self.json(self.server.requests_state)
        if self.server.watchlist and route.path == "/api/v2/watchlist/titles":
            return self.watchlist_page(parse_qs(route.query))
        if self.server.library_handoff and route.path.startswith("/api/v2/catalog/items/"):
            with self.server.requests_lock:
                state = self.server.requests_state
                exact = route.path == "/api/v2/catalog/items/movie-fixture" and parse_qs(route.query) == {"image_size": ["large"]}
                if not exact or not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
                    state["rejections"] += 1
                    return self.json({"code": "wrong_linked_library_item"}, 403)
                state["libraryReads"].append("movie-fixture")
                waits = self.server.hold_library_verification and len(state["libraryReads"]) == 2
                if waits:
                    state["libraryVerificationWaiting"] = True
            if waits and not self.server.release_library_verification.wait(timeout=20):
                return self.json({"code": "fixture_verification_not_released"}, 503)
            return self.json(self.profile_title())
        if self.server.cancel_request and route.path == "/api/v2/account/me" and not route.query:
            with self.server.requests_lock:
                if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
                    self.server.requests_state["rejections"] += 1
                    return self.json({"code": "permission_denied"}, 403)
                self.server.requests_state["cancellationViewerChecks"] += 1
                return self.json({"id": "7"})
        if not route.path.startswith("/api/v2/requests/"):
            return super().do_GET()
        with self.server.requests_lock:
            return self.handle_requests_read(route)

    def handle_requests_read(self, route):
        state = self.server.requests_state
        if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
            state["rejections"] += 1
            return self.json({"code": "permission_denied"}, 403)
        query = parse_qs(route.query)
        if route.path == "/api/v2/requests/status" and not query:
            state["statusChecks"] += 1
            return self.json({"state": "enabled", "requests_enabled": True, "allowed": self.server.requests_allowed})
        if not self.server.requests_allowed:
            state["rejections"] += 1
            return self.json({"code": "permission_denied"}, 403)
        if self.server.cancel_request and route.path == f"/api/v2/requests/{MOVIE_REQUEST_ID}" and not query:
            record = self.cancellation_record()
            state["cancellationRecords"].append(record["state"])
            return self.json(record)
        if route.path == "/api/v2/requests/mine" and self.server.history:
            return self.history_page(query)
        if self.server.discover and route.path.startswith("/api/v2/requests/discover/"):
            return self.discover_page(route.path.rsplit("/", 1)[-1], query)
        if route.path == "/api/v2/requests/search":
            if query == {"q": ["Heat & Smoke"], "media_type": ["all"], "page": ["1"]}:
                state["searchPages"].append(1)
                return self.json({"page": 1, "total_pages": 2, "results": [MOVIE, SERIES, OWNED]})
            if query == {"q": ["Heat & Smoke"], "media_type": ["all"], "page": ["2"]}:
                state["searchPages"].append(2)
                return self.json({"page": 2, "total_pages": 2, "results": [
                    MOVIE, {"media_type": "movie", "tmdb_id": 71, "title": "Other Heat"},
                ]})
        if route.path == "/api/v2/requests/detail/series/949" and not query:
            state["details"].append("series:949")
            if self.server.watchlist_edit:
                state["watchlistMembershipReads"].append(self.server.watchlist_included)
                return self.json({**SERIES, "in_watchlist": self.server.watchlist_included})
            if self.server.series_submission or self.server.history:
                return self.series_detail()
            return self.json(SERIES)
        if route.path == "/api/v2/requests/detail/movie/949" and not query and self.server.library_handoff:
            state["details"].append("movie:949")
            return self.json({**MOVIE, "title": "Linked Request Movie", "availability": "available",
                              "library_content_id": "movie-fixture"})
        if route.path == "/api/v2/requests/detail/movie/949" and not query and self.server.movie_submission:
            state["details"].append("movie:949")
            request = {"requestable": not self.server.movie_requested}
            if self.server.movie_requested:
                request.update(request_id=MOVIE_REQUEST_ID, state="pending", requested_by_viewer=True)
            return self.json({**MOVIE_PAYLOAD, "request": request})
        state["rejections"] += 1
        return self.json({"code": "unexpected_requests_call"}, 422)

    def watchlist_page(self, query):
        with self.server.requests_lock:
            state = self.server.requests_state
            if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family" or not self.server.requests_allowed:
                state["rejections"] += 1
                return self.json({"code": "watchlist_access_denied"}, 403)
            if query != {"limit": ["100"]}:
                state["rejections"] += 1
                return self.json({"code": "unexpected_watchlist_query"}, 422)
            state["watchlistReads"].append(self.server.watchlist_revision)
            series = {"media_type": "series", "tmdb_id": 949, "title": "Expedition",
                      "release_date": "2022-02-18", "content_rating": "TV-MA"}
            if self.server.watchlist_edit:
                movie = {"media_type": "movie", "tmdb_id": 949, "title": "Expedition"}
                titles = [movie, series] if self.server.watchlist_included else [movie]
                return self.json({"items": titles})
            if self.server.watchlist_revision == 1:
                owned = {"media_type": "movie", "tmdb_id": 71, "title": "Saved Later Movie", "library_content_id": "silo-owned"}
                return self.json({"items": [series, owned]})
            movie = {"media_type": "movie", "tmdb_id": 949, "title": "Expedition"}
            return self.json({"items": [movie, series, movie, {"media_type": "movie", "title": "Malformed"}]})

    def discover_page(self, feed, query):
        state = self.server.requests_state
        movies = {"media_type": "movie", "tmdb_id": 949, "title": "Expedition"}
        series = {"media_type": "series", "tmdb_id": 949, "title": "Expedition"}
        pages = {
            ("trending_movies", "1"): (4, 3, [movies]),
            ("trending_movies", "3"): (4, 1, [movies, {"media_type": "movie", "tmdb_id": 71, "title": "Skipped to Movie 71"}]),
            ("trending_series", "1"): (2, 2, [series]),
            ("trending_series", "2"): (2, None, [{"media_type": "series", "tmdb_id": 77, "title": "Series 77"}]),
            ("popular_movies", "1"): (1, None, [{"media_type": "movie", "tmdb_id": 81, "title": "Popular Movie 81"}]),
            ("popular_series", "1"): (1, None, [{"media_type": "series", "tmdb_id": 82, "title": "Popular Series 82"}]),
        }
        page = query.get("page", [None])
        if len(page) != 1 or set(query) != {"page"} or (feed, page[0]) not in pages:
            state["rejections"] += 1
            return self.json({"code": "unexpected_discover_page"}, 422)
        total, following, items = pages[(feed, page[0])]
        requested = int(page[0])
        state["discoverPages"].setdefault(feed, []).append(requested)
        return self.json(dict(page=requested, total_pages=total, next_page=following, results=items))

    def history_page(self, query):
        state = self.server.requests_state
        movie = {"id": "request-movie", "media_type": "movie", "tmdb_id": 949,
                 "title": "History Movie", "state": "available" if self.server.history_completed else "pending",
                 "updated_at": "2026-01-03T03:04:05Z"}
        series = {"id": "request-series", "media_type": "series", "tmdb_id": 949,
                  "title": "History Series", "state": "approved", "seasons": [2, 5]}
        if self.server.cancel_request and query == {"limit": ["50"]}:
            state["historyCursors"].append(None)
            return self.json({"items": [self.cancellation_record(), series], "page": {}})
        if query == {"limit": ["50"]}:
            state["historyCursors"].append(None)
            return self.json({"items": [movie, series], "page": {"next_cursor": HISTORY_CURSOR}})
        if query == {"limit": ["50"], "cursor": [HISTORY_CURSOR]}:
            state["historyCursors"].append(HISTORY_CURSOR)
            movie.update(state="processing", updated_at="2026-01-04T03:04:05.000Z")
            earlier = dict(series, id="earlier-series", title="Earlier Series", tmdb_id=71, state="cancelled")
            return self.json({"items": [movie, earlier], "page": {"next_cursor": HISTORY_CURSOR}})
        state["rejections"] += 1
        return self.json({"code": "unexpected_history_cursor"}, 422)

    def cancellation_record(self):
        return {"id": MOVIE_REQUEST_ID, "media_type": "movie", "tmdb_id": 949,
                "title": "Owned Pending Movie", "requested_by_user_id": "7",
                "state": "cancelled" if self.server.request_cancelled else "pending"}

    def series_detail(self):
        selected = self.server.requested_seasons
        seasons = [dict(season_number=number, availability=availability, requested=requested or number in selected)
                   for number, availability, requested in SERIES_SEASONS]
        request = {"requestable": not selected}
        if selected:
            request.update(request_id=SERIES_REQUEST_ID, state="pending", requested_by_viewer=True, seasons=selected)
        return self.json({**SERIES_PAYLOAD, "request": request, "seasons": seasons, "library_content_id": "owned-partially"})

    def do_POST(self):
        path = urlsplit(self.path).path
        if self.server.library_handoff and path == "/fixture/release-library-verification":
            self.server.release_library_verification.set()
            return self.response(204)
        if path == "/fixture/deny-requests":
            with self.server.requests_lock:
                self.server.requests_allowed = False
                return self.response(204, b"", "text/plain")
        if self.server.watchlist and path == "/fixture/update-watchlist":
            with self.server.requests_lock:
                self.server.watchlist_revision = 1
                return self.response(204)
        if path == "/fixture/complete-history" and self.server.history:
            with self.server.requests_lock:
                self.server.history_completed = True
                return self.response(204, b"", "text/plain")
        if self.server.cancel_request and path == f"/api/v2/requests/{MOVIE_REQUEST_ID}/cancel" and not urlsplit(self.path).query:
            return self.cancel_owned_request()
        if path == "/api/v2/requests" and self.server.movie_submission:
            return self.submit_movie()
        if path == "/api/v2/requests" and self.server.series_submission:
            return self.submit_series()
        if path == "/api/v2/requests" or path.startswith("/api/v2/requests/"):
            with self.server.requests_lock:
                self.server.requests_state["writes"] += 1
                self.server.requests_state["rejections"] += 1
            return self.json({"code": "unexpected_requests_write"}, 422)
        return self.watchlist_write_or(super().do_POST)

    def watchlist_write_or(self, fallback):
        route = urlsplit(self.path)
        if (self.server.watchlist_edit and route.path == "/api/v2/watchlist/titles/series/949"
                and not route.query and self.command in ("PUT", "DELETE")):
            with self.server.requests_lock:
                state = self.server.requests_state
                state["writes"] += 1
                included = self.command == "PUT"
                if (not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family"
                        or not self.server.requests_allowed or self.headers.get("Content-Length") not in (None, "0")
                        or self.server.watchlist_included == included
                        or state["watchlistMembershipReads"][-1:] != [not included]):
                    state["rejections"] += 1
                    return self.json({"code": "unverified_watchlist_write"}, 422)
                self.server.watchlist_included = included
                state["watchlistOperations"].append(self.command + ":series:949")
            if self.server.lose_response:
                return self.interrupt_response(200)
            return self.response(204)
        if self.server.watchlist and route.path.startswith("/api/v2/watchlist/"):
            with self.server.requests_lock:
                self.server.requests_state["writes"] += 1
                return self.json({"code": "unexpected_watchlist_mutation"}, 422)
        return fallback()

    def do_PUT(self):
        return self.watchlist_write_or(super().do_PUT)

    def do_DELETE(self):
        return self.watchlist_write_or(super().do_DELETE)

    def submit_movie(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        state = self.server.requests_state
        with self.server.requests_lock:
            state["writes"] += 1
            if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family" or not self.server.requests_allowed:
                state["rejections"] += 1
                return self.json({"code": "permission_denied"}, 403)
            if body != MOVIE_PAYLOAD or state["details"].count("movie:949") < 2:
                state["rejections"] += 1
                return self.json({"code": "unverified_movie_detail"}, 422)
            if self.server.movie_requested:
                state["rejections"] += 1
                return self.json({"code": "conflict"}, 409)
            self.server.movie_requested = True
        if self.server.lose_response:
            return self.interrupt_response()
        return self.json({**MOVIE, "id": MOVIE_REQUEST_ID, "state": "pending"}, 201)

    def submit_series(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        state = self.server.requests_state
        with self.server.requests_lock:
            state["writes"] += 1
            if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family" or not self.server.requests_allowed:
                state["rejections"] += 1
                return self.json({"code": "permission_denied"}, 403)
            if body != {**SERIES_PAYLOAD, "seasons": [2, 5]} or state["details"].count("series:949") < 2:
                state["rejections"] += 1
                return self.json({"code": "unverified_seasons"}, 422)
            if self.server.requested_seasons:
                state["rejections"] += 1
                return self.json({"code": "conflict"}, 409)
            self.server.requested_seasons = body["seasons"]
            state["requestedSeasons"] = self.server.requested_seasons
        if self.server.lose_response:
            return self.interrupt_response()
        return self.json({**SERIES, "id": SERIES_REQUEST_ID, "state": "pending", "seasons": body["seasons"]}, 201)

    def cancel_owned_request(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        state = self.server.requests_state
        with self.server.requests_lock:
            state["writes"] += 1
            if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family" or not self.server.requests_allowed:
                state["rejections"] += 1
                return self.json({"code": "permission_denied"}, 403)
            if body != {} or state["cancellationRecords"] != ["pending"] or state["cancellationViewerChecks"] != 1:
                state["rejections"] += 1
                return self.json({"code": "unverified_cancellation"}, 422)
            if self.server.request_cancelled:
                state["rejections"] += 1
                return self.json({"code": "conflict"}, 409)
            self.server.request_cancelled = True
            state["cancelledRequestID"] = MOVIE_REQUEST_ID
        if self.server.lose_response:
            return self.interrupt_response(200)
        return self.json(self.cancellation_record())

    def interrupt_response(self, status=201):
        # Store the request, then interrupt a response whose headers already arrived.
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", "160")
        self.end_headers()
        self.wfile.write(b"{")
        self.wfile.flush()
        self.close_connection = True
        self.connection.shutdown(socket.SHUT_RDWR)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--movie-submission", action="store_true")
    parser.add_argument("--series-submission", action="store_true")
    parser.add_argument("--history", action="store_true")
    parser.add_argument("--discover", action="store_true")
    parser.add_argument("--library-handoff", action="store_true")
    parser.add_argument("--hold-library-verification", action="store_true")
    parser.add_argument("--watchlist", action="store_true")
    parser.add_argument("--watchlist-edit", action="store_true")
    parser.add_argument("--cancel-request", action="store_true")
    parser.add_argument("--lose-response", action="store_true")
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), RequestsFixture) as server:
        server.requests_lock = Lock()
        server.requests_allowed = True
        server.movie_submission = args.movie_submission
        server.movie_requested = False
        server.series_submission = args.series_submission
        server.requested_seasons = []
        server.history = args.history or args.cancel_request
        server.discover = args.discover or args.library_handoff
        server.library_handoff = args.library_handoff
        server.hold_library_verification = args.hold_library_verification
        server.watchlist = args.watchlist or args.watchlist_edit
        server.watchlist_edit = args.watchlist_edit
        server.watchlist_revision = 0
        server.watchlist_included = False
        server.cancel_request = args.cancel_request
        server.request_cancelled = False
        server.history_completed = False
        server.lose_response = args.lose_response
        server.requests_state = dict(statusChecks=0, searchPages=[], details=[], rejections=0, writes=0)
        if server.history:
            server.requests_state["historyCursors"] = []
        if server.discover:
            server.requests_state["discoverPages"] = {}
        if server.library_handoff:
            server.requests_state["libraryReads"] = []
            server.requests_state["libraryVerificationWaiting"] = False
            server.release_library_verification = Event()
            server.media = (Path(__file__).resolve().parents[1] / "Resources" / "Demo.mp4").read_bytes()
            server.state_lock = Lock()
            server.start_files = []
            server.timeline_offset = 0
            server.media_requests = 0
            server.replanned_media_requests = 0
            server.position = None
            server.quality_cap = None
            server.replan_position = None
            server.subtitle_requests = []
            server.rejected_subtitle_requests = 0
            server.remote_searches = 0
            server.remote_downloads = 0
            server.remote_listings = 0
            server.remote_replans = 0
            server.remote_replan_position = None
        if server.watchlist:
            server.requests_state["watchlistReads"] = []
        if server.watchlist_edit:
            server.requests_state.update(watchlistOperations=[], watchlistMembershipReads=[])
        if args.cancel_request:
            server.requests_state.update(cancellationRecords=[], cancellationViewerChecks=0)
        server.enable_subtitles = False
        server.enable_remote_subtitles = False
        server.library_navigation = False
        print(f"MOONFIN_SILO_REQUESTS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
