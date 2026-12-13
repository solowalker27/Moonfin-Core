#!/usr/bin/env python3
"""Serve a local Silo v2 fixture for the native iPhone playback UI test."""

import argparse
import json
import re
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


TOKENS = {"access_token": "fixture-access", "refresh_token": "fixture-refresh", "expires_in": 3600,
          "user": {"id": "viewer", "username": "viewer"}}

TITLE = {
    "content_id": "movie-fixture",
    "type": "movie",
    "title": "Fixture Movie",
    "overview": "A short native playback fixture.",
    "year": 2026,
    "versions": [{"file_id": "fixture-file", "resolution": "720p"}],
}


REMOTE_MATCH = {"id": "os-123", "provider": "opensubtitles", "release_name": "Fixture English Online",
                "format": "srt", "language": "en", "hearing_impaired": True, "downloads": 5120, "score": 9.5}
REMOTE_STORED = {k: v for k, v in REMOTE_MATCH.items() if k not in ("downloads", "id")}
REMOTE_STORED.update({"id": "saved-59", "media_file_id": "fixture-remote-file", "created_at": "2026-01-02T03:04:05.000Z",
                      "timing": {"offset_ms": 0, "scale": 1}})
REMOTE_STORED_DECOY = {**REMOTE_STORED, "id": "saved-37"}
REMOTE_OTHER_FILE = {**REMOTE_STORED, "media_file_id": "foreign-file"}


def library_rule(field, value):
    return {"match": "any", "rules": [{"field": field, "op": "is", "value": value}]}


RESUMABLE_FAVORITES = [library_rule("in_progress", True), library_rule("favorited", True)]
CATALOG_FACETS = {"genres": ["Drama", "Comedy"], "content_ratings": ["PG", "TV-14"],
                  "technical": {"audio_languages": ["eng", "und"], "subtitle_languages": ["jpn", "zxx"]}}
CATALOG_FACET_GROUPS = [
    {"match": "any", "rules": [{"field": "genre", "op": "is", "value": genre} for genre in ("Comedy", "Drama")]},
    library_rule("content_rating", "PG"),
    *RESUMABLE_FAVORITES,
    library_rule("audio_language", "eng"),
    library_rule("subtitle_language", "jpn"),
]


class Fixture(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def response(self, status, data=b"", content_type="application/json", headers=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        if self.command != "HEAD":
            try:
                self.wfile.write(data)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def json(self, value, status=200):
        self.response(status, json.dumps(value).encode())

    def body(self):
        length = int(self.headers.get("Content-Length", "0"))
        return json.loads(self.rfile.read(length)) if length else {}

    def has_account(self):
        return self.headers.get("Authorization") == "Bearer fixture-access"

    def has_profile(self):
        if not self.has_account():
            return False
        profile = self.headers.get("X-Profile-Id")
        proof = self.headers.get("X-Profile-Token")
        return (profile == "fixture-family" and proof == "fixture-proof") or (profile == "fixture-open" and proof is None)

    def profile_title(self):
        if self.server.enable_subtitles and self.headers.get("X-Profile-Id") == "fixture-open":
            return {**TITLE, "versions": [{"file_id": "fixture-open-file", "resolution": "480p"}]}
        return TITLE

    def active_file(self):
        if self.server.enable_remote_subtitles and self.headers.get("X-Profile-Id") == "fixture-family":
            return "fixture-remote-file"
        return self.profile_title()["versions"][0]["file_id"]

    def remote_subtitles(self, operation, body=None):
        if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
            self.json({"code": "subtitle_access_denied"}, 403)
            return
        with self.server.state_lock:
            if operation == "search":
                if body != {"media_file_id": "fixture-remote-file", "languages": ["en"]}:
                    self.json({"code": "validation_failed"}, 422)
                    return
                self.server.remote_searches += 1
                self.json({"results": [REMOTE_MATCH, {**REMOTE_MATCH, "provider": "subdl", "release_name": "Other provider"}],
                           "warnings": []})
            elif operation == "download":
                expected = {k: REMOTE_MATCH[k] for k in ("provider", "language", "release_name", "score", "hearing_impaired")}
                expected.update({"media_file_id": "fixture-remote-file", "subtitle_id": "os-123"})
                if body != expected or self.server.remote_saved:
                    self.json({"code": "validation_failed"}, 422)
                    return
                self.server.remote_saved = True
                self.server.remote_downloads += 1
                self.json({"subtitle": REMOTE_STORED})
            else:
                self.server.remote_listings += 1
                stored = [REMOTE_STORED_DECOY, REMOTE_OTHER_FILE]
                if self.server.remote_saved and self.server.remote_listings >= 2:
                    stored.append(REMOTE_STORED)
                self.json({"subtitles": stored})

    def remote_subtitle_replan(self, body):
        before_tracks = {"audio": {"id": "file:fixture-remote-file:audio:0", "index": 0}}
        with self.server.state_lock:
            position = body.get("position_seconds", 0)
            if (not self.server.remote_saved or self.server.remote_listings < 2 or self.server.remote_replans
                    or body.get("failed_plan_id") != "fixture-plan-1" or body.get("plan_attempt_key") != "v3:fixture-plan-1"
                    or body.get("selected_tracks") != before_tracks or not 21 < position < 100):
                self.json({"code": "validation_failed"}, 422)
                return
            self.server.remote_replans += 1
            self.server.remote_replan_position = position
        root = "/api/v2/stream/fixture-session/subtitles/"
        file_id = "fixture-remote-file"
        inventory = []
        for ordinal, stored in ((0, REMOTE_STORED_DECOY), (6, REMOTE_STORED)):
            inventory.append({
                "track_id": f"file:{file_id}:subtitle:{ordinal}", "combined_index": ordinal,
                "source": "downloaded", "delivery": "sidecar", "codec": "srt",
                "label": stored["release_name"], "language": "en",
                "forced": False, "default": False, "hearing_impaired": True,
                "url": f"{root}{ordinal}.vtt?file_id={file_id}&downloaded_subtitle_id={stored['id']}",
            })
        self.json({"outcome": "playable", "session_id": "fixture-session", "playback_plan": {
            "delivery": "original_http", "plan_id": "fixture-plan-remote",
            "plan_attempt_key": "v3:fixture-plan-remote", "selected_tracks": before_tracks,
            "effective_media_file_id": file_id,
            "subtitle": {"mode": "off", "inventory": inventory},
            "stream": {"url": "/api/v2/stream/fixture-session?st=fixture-signed", "container": "mp4"},
            "timeline": {"player_start_seconds": position - 20, "timeline_offset_seconds": 20},
        }})

    def subtitle_inventory(self, replaced=False):
        if not self.server.enable_subtitles:
            return None
        family = self.headers.get("X-Profile-Id") == "fixture-family"
        variant = "family-2" if replaced else ("family-1" if family else "open-1")
        root = "/api/v2/stream/fixture-session/subtitles/"
        file_id = self.active_file()
        index = 0 if family else 2
        label = "English (external)" if family else "French (external)"
        selected = f"file:{file_id}:subtitle:{index}"
        return {"mode": "off", "inventory": [
            {"track_id": selected, "combined_index": index, "source": "external", "delivery": "sidecar",
             "label": label, "language": "en" if family else "fr",
             "url": f"{root}{index}.vtt?file_id={file_id}&st={variant}"},
            {"track_id": f"file:{file_id}:subtitle:3", "combined_index": 3, "source": "external",
             "delivery": "sidecar", "label": "Bitmap sidecar", "url": f"{root}3.sup?file_id={file_id}"},
            {"track_id": "file:wrong-file:subtitle:4", "combined_index": 4, "source": "external",
             "delivery": "sidecar", "label": "Other file", "url": f"{root}4.vtt?file_id=wrong-file"},
            {"track_id": f"file:{file_id}:subtitle:5", "combined_index": 5, "source": "embedded",
             "delivery": "sidecar", "label": "Built-in caption", "url": f"{root}5.vtt?file_id={file_id}"},
        ]}

    def subtitle(self, path, query):
        variant = query.get("st", [None])[0]
        record = {
            "family-1": (0, "fixture-family", "00:00:00.000", "00:00:19.500", "Family sidecar cue"),
            "family-2": (0, "fixture-family", "00:00:20.000", "00:00:49.500", "Family replacement cue"),
            "open-1": (2, "fixture-open", "00:00:00.000", "00:00:19.500", "Open profile cue"),
        }.get(variant)
        file_id = self.active_file()
        stored = query.get("downloaded_subtitle_id")
        if self.server.enable_remote_subtitles and stored in (["saved-59"], ["saved-37"]):
            variant = stored[0]
            record = (6 if variant == "saved-59" else 0, "fixture-family", "00:00:21.000", "00:01:10.000",
                      "Downloaded Silo cue" if variant == "saved-59" else "Incorrect Silo cue")
        if self.server.enable_remote_subtitles and variant == "family-1":
            record = (0, "fixture-family", "00:00:20.000", "00:01:10.000", "Family sidecar cue")
        with self.server.state_lock:
            if (not record or not self.has_profile() or query.get("token") is not None
                    or path.rsplit("/", 1)[-1] != f"{record[0]}.vtt"
                    or self.headers.get("X-Profile-Id") != record[1] or query.get("file_id") != [file_id]):
                self.server.rejected_subtitle_requests += 1
                record = None
            elif self.command == "GET":
                self.server.subtitle_requests.append(variant)
        if record:
            self.response(200, f"WEBVTT\n\n{record[2]} --> {record[3]}\n{record[4]}\n".encode(), "text/vtt")
        else:
            self.json({"code": "invalid_token"}, 401)

    def do_HEAD(self):
        self.do_GET()

    def alphabet_reject(self, status=422):
        with self.server.state_lock:
            self.server.alphabet_rejected += 1
        self.json({"code": "invalid_cursor" if status == 422 else "profile_verification_required"}, status)

    def facet_catalog(self, query):
        if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
            self.alphabet_reject(403)
            return
        cursor = query.pop("cursor", None)
        seek = query.pop("seek", None)
        raw = query.pop("groups", [None])[0]
        try:
            groups = json.loads(raw) if raw else []
        except ValueError:
            self.alphabet_reject()
            return
        if query != {"image_size": ["medium"], "limit": ["100"], "library_id": ["1"], "type": ["movie"], "sort": ["title"]}:
            self.alphabet_reject()
            return
        if groups != CATALOG_FACET_GROUPS:
            if cursor is not None or seek is not None:
                self.alphabet_reject()
                return
            self.json({"items": [{"content_id": "movie-facet-initial", "type": "movie", "title": "Initial Film"}],
                       "page": {"has_more": False}})
            return
        if cursor == ["facet-window"] and seek in (["100"], ["200"]):
            offset = int(seek[0])
            with self.server.state_lock:
                self.server.facet_window_offsets.append(offset)
        elif cursor is None and seek is None:
            offset = 0
        else:
            self.alphabet_reject()
            return
        items = []
        for index in range(offset, min(offset + 100, 260)):
            if index == 0:
                items.append({"content_id": "movie-facet-first", "type": "movie", "title": "A First Film"})
            elif index == 205:
                items.append({"content_id": "movie-facet-zebra", "type": "movie", "title": "A Scoped Film", "sort_title": "Žebra"})
            else:
                prefix = "Before Film" if index < 205 else "Zeta Film"
                items.append({"content_id": f"movie-facet-{index}", "type": "movie", "title": f"{prefix} {index}"})
        more = offset + 100 < 260
        self.json({"items": items, "total": 260, "total_exact": True, "window_cursor": "facet-window",
                   "page": {"has_more": more, "next_cursor": f"next-facet-{offset + 100}" if more else None}})

    def browse_options_catalog(self, query):
        if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
            self.alphabet_reject(403)
            return
        cursor = query.pop("cursor", None)
        seek = query.pop("seek", None)
        sort = query.pop("sort", [None])[0]
        encoded = query.pop("groups", [None])[0]
        try:
            groups = json.loads(encoded) if encoded else []
        except ValueError:
            self.alphabet_reject()
            return
        if query != {"image_size": ["medium"], "limit": ["100"], "library_id": ["1"], "type": ["movie"]}:
            self.alphabet_reject()
            return
        if sort == "title" and groups == RESUMABLE_FAVORITES:
            if cursor == ["filtered-window"] and seek in (["100"], ["200"]):
                offset = int(seek[0])
                with self.server.state_lock:
                    self.server.filtered_seeks.append(offset)
            elif cursor is None and seek is None:
                offset = 0
            else:
                self.alphabet_reject()
                return
            items = []
            for index in range(offset, min(offset + 100, 260)):
                if index == 0:
                    items.append({"content_id": "movie-rules-first", "type": "movie", "title": "A First Film"})
                elif index == 205:
                    items.append({"content_id": "movie-rules-zebra", "type": "movie", "title": "A Scoped Film", "sort_title": "Žebra"})
                else:
                    prefix = "Before Film" if index < 205 else "Zeta Film"
                    items.append({"content_id": f"movie-rules-{index}", "type": "movie", "title": f"{prefix} {index}"})
            more = offset + 100 < 260
            self.json({"items": items, "total": 260, "total_exact": True, "window_cursor": "filtered-window",
                       "page": {"has_more": more, "next_cursor": f"next-filtered-{offset + 100}" if more else None}})
            return
        if cursor is not None or seek is not None:
            self.alphabet_reject()
            return

        label = None
        if not groups:
            sort_titles = {"title": ("title-order", "Initial Film"), "-added_at": ("newest", "Newest Film"),
                           "-release_date": ("released", "Released Film"), "-rating_tmdb": ("rated", "Best Rated Film")}
            label = sort_titles.get(sort)
            if label and sort != "title":
                with self.server.state_lock:
                    self.server.sorted_catalogs.append(sort)
        elif sort == "title":
            for rule, identifier, name in [
                    (library_rule("watched", True), "watched", "Watched Film"),
                    (library_rule("watched", False), "unwatched", "Unwatched Film"),
                    (library_rule("in_progress", True), "resumable", "Resumable Film")]:
                if groups == [rule]:
                    label = identifier, name
                    break
        if label is None:
            self.alphabet_reject()
            return
        identifier, name = label
        self.json({"items": [{"content_id": f"movie-{identifier}", "type": "movie", "title": name}],
                   "page": {"has_more": False}})

    def alphabet_catalog(self, query):
        if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
            self.alphabet_reject(403)
            return
        cursor = query.pop("cursor", None)
        seek = query.pop("seek", None)
        library = query.get("library_id")
        expected = {"image_size": ["medium"], "limit": ["100"], "library_id": library, "type": ["movie"], "sort": ["title"]}
        if query != expected or library not in (["1"], ["2"], ["3"]):
            self.alphabet_reject()
            return
        if library == ["2"] and cursor == ["old-next"] and seek is None:
            with self.server.state_lock:
                self.server.next_libraries.append("2")
            self.json({"items": [{"content_id": "movie-older-zebra", "type": "movie", "title": "Zebra Older Film"}],
                       "page": {"has_more": False}})
            return
        if library == ["2"] and cursor is None and seek is None:
            self.json({"items": [{"content_id": "movie-older-first", "type": "movie", "title": "A First Film"}],
                       "page": {"has_more": True, "next_cursor": "old-next"}})
            return
        if library == ["3"]:
            self.expiring_alphabet_catalog(cursor, seek)
            return
        if library != ["1"]:
            self.alphabet_reject()
            return
        if cursor == ["movie-window"] and seek in (["100"], ["200"]):
            offset = int(seek[0])
            with self.server.state_lock:
                self.server.seek_offsets.append(offset)
        elif cursor is None and seek is None:
            offset = 0
        else:
            self.alphabet_reject()
            return
        items = []
        for index in range(offset, min(offset + 100, 260)):
            if index == 0:
                items.append({"content_id": "movie-first", "type": "movie", "title": "Another First Film"})
            elif index == 205:
                items.append({"content_id": "movie-zebra", "type": "movie", "title": "A Later Film", "sort_title": "Žebra"})
            else:
                prefix = "Before Film" if index < 205 else "Zeta Film"
                items.append({"content_id": f"movie-{index}", "type": "movie", "title": f"{prefix} {index}"})
        more = offset + 100 < 260
        self.json({"items": items, "total": 260, "total_exact": True, "window_cursor": "movie-window",
                   "page": {"has_more": more, "next_cursor": f"next-{offset + 100}" if more else None}})

    def expiring_alphabet_catalog(self, cursor, seek):
        if cursor == ["expiring-window"] and seek in (["100"], ["200"]):
            with self.server.state_lock:
                self.server.expired_window_asked = True
            self.json({"code": "invalid_cursor"}, 422)
        elif cursor is None and seek is None:
            with self.server.state_lock:
                refreshed = self.server.expired_window_asked
                self.server.refreshed_window = refreshed
            if refreshed:
                self.json({"items": [{"content_id": "movie-fresh-first", "type": "movie", "title": "Fresh First Film"}],
                           "page": {"has_more": True, "next_cursor": "fresh-next"}})
            else:
                earlier = [{"content_id": f"movie-expiring-{index}", "type": "movie", "title": f"Before Film {index}"}
                           for index in range(100)]
                earlier[0]["content_id"] = "movie-expiring-first"
                self.json({"items": earlier, "window_cursor": "expiring-window",
                           "page": {"has_more": True, "next_cursor": "expiring-next"}})
        elif cursor == ["fresh-next"] and seek is None:
            with self.server.state_lock:
                self.server.next_libraries.append("3")
            self.json({"items": [{"content_id": "movie-recovered-zebra", "type": "movie", "title": "Zebra Recovered"}],
                       "page": {"has_more": False}})
        else:
            self.alphabet_reject()

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path
        if getattr(self.server, "library_facets", False) and path == "/fixture/library-facets":
            with self.server.state_lock:
                self.json({"facetRequests": self.server.facet_requests, "indexedFacetQueries": self.server.indexed_facet_queries,
                           "facetWindowOffsets": self.server.facet_window_offsets, "rejected": self.server.alphabet_rejected})
        elif getattr(self.server, "library_browse_options", False) and path == "/fixture/library-browse-options":
            with self.server.state_lock:
                self.json({"sortedCatalogs": self.server.sorted_catalogs, "filteredLetters": self.server.filtered_letters,
                           "filteredSeeks": self.server.filtered_seeks, "rejected": self.server.alphabet_rejected})
        elif getattr(self.server, "library_letters", False) and path == "/fixture/library-letters":
            with self.server.state_lock:
                self.json({"letterRequests": self.server.letter_requests, "seekOffsets": self.server.seek_offsets,
                           "nextLibraries": self.server.next_libraries, "refreshedWindow": self.server.refreshed_window,
                           "rejected": self.server.alphabet_rejected})
        elif path == "/fixture/playback":
            with self.server.state_lock:
                self.json({"mediaRequests": self.server.media_requests, "position": self.server.position,
                           "replannedMediaRequests": self.server.replanned_media_requests,
                           "qualityCap": self.server.quality_cap, "replanPosition": self.server.replan_position,
                           "subtitleFixture": self.server.enable_subtitles, "subtitleRequests": self.server.subtitle_requests,
                           "rejectedSubtitleRequests": self.server.rejected_subtitle_requests,
                           "startFiles": self.server.start_files,
                           "remoteFixture": self.server.enable_remote_subtitles, "remoteSearches": self.server.remote_searches,
                           "remoteDownloads": self.server.remote_downloads, "remoteListings": self.server.remote_listings,
                           "remoteReplans": self.server.remote_replans, "remoteReplanPosition": self.server.remote_replan_position})
        elif path == "/api/v2/system/info":
            self.json({"api_major": 2, "server_version": "fixture"})
        elif path == "/api/v2/auth/device/capability" and not self.has_account():
            self.json({"state": "available", "cancel": True})
        elif path == "/api/v2/profiles" and self.has_account():
            self.json({"items": [
                {"id": "fixture-family", "name": "Family", "has_pin": True, "is_primary": True},
                {"id": "fixture-open", "name": "Unprotected", "has_pin": False},
            ]})
        elif path == "/api/v2/settings/values/effective" and self.has_profile() and self.server.library_navigation:
            values = parse_qs(target.query)
            if set(values.get("keys", [])) != {"ui.library_order", "ui.disabled_library_ids"}:
                self.json({"code": "validation_failed"}, 422)
                return
            profile = self.headers["X-Profile-Id"]
            with self.server.state_lock:
                self.json({"items": [{"key": key, "value": value} for key, value in self.server.navigation[profile].items()]})
        elif path == "/api/v2/user/libraries" and self.has_profile():
            if getattr(self.server, "library_letters", False):
                self.json({"items": [{"id": "1", "name": "Movies", "type": "movies", "sort_order": 1},
                                     {"id": "2", "name": "Archive", "type": "movies", "sort_order": 2},
                                     {"id": "3", "name": "Expired Window", "type": "movies", "sort_order": 3}]})
            elif self.server.library_navigation:
                names = {1: ("Movies", "movies"), 2: ("Shows", "series"), 3: ("Archive", "movies")}
                include_hidden = parse_qs(target.query).get("include_hidden") == ["true"]
                profile = self.headers["X-Profile-Id"]
                with self.server.state_lock:
                    hidden = self.server.navigation[profile]["ui.disabled_library_ids"]
                    self.json({"items": [{"id": identifier, "name": names[identifier][0], "type": names[identifier][1],
                                           "sort_order": identifier}
                                         for identifier in (3, 2, 1) if include_hidden or identifier not in hidden]})
            else:
                self.json({"items": [{"id": "1", "name": "Movies", "type": "movies"}]})
        elif path == "/api/v2/home/layout" and self.has_profile():
            self.json({"sections": [
                {"id": "watch", "section_type": "continue_watching", "title": "Continue Watching"},
                {"id": "gems", "section_type": "hidden_gems", "title": "Hidden Gems"},
            ]})
        elif path == "/api/v2/home/sections/watch/items" and self.has_profile():
            self.json({"items": []})
        elif path == "/api/v2/home/sections/gems/items" and self.has_profile() and parse_qs(target.query) == {"image_size": ["medium"]}:
            self.json({"items": [self.profile_title()]})
        elif getattr(self.server, "library_facets", False) and path == "/api/v2/catalog/filters":
            if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
                self.alphabet_reject(403)
                return
            if parse_qs(target.query) != {"library_id": ["1"], "type": ["movie"]}:
                self.alphabet_reject()
                return
            with self.server.state_lock:
                self.server.facet_requests.append("fixture-family:1:movie")
            self.json(CATALOG_FACETS)
        elif getattr(self.server, "library_facets", False) and path == "/api/v2/catalog":
            self.facet_catalog(parse_qs(target.query))
        elif getattr(self.server, "library_browse_options", False) and path == "/api/v2/catalog":
            self.browse_options_catalog(parse_qs(target.query))
        elif getattr(self.server, "library_letters", False) and path == "/api/v2/catalog":
            self.alphabet_catalog(parse_qs(target.query))
        elif path == "/api/v2/catalog" and self.has_profile():
            self.json({"items": [self.profile_title()], "page": {"has_more": False}})
        elif path == "/api/v2/catalog/items/movie-fixture" and self.has_profile():
            self.json(self.profile_title())
        elif path == "/api/v2/playback/capabilities" and self.has_profile():
            self.json({"state": "available", "allowed": True, "protocol_versions": [3], "installation_id": "fixture-install"})
        elif path == "/api/v2/stream/fixture-session":
            query = parse_qs(target.query)
            if query.get("st") == ["fixture-signed"] and query.get("token") == ["fixture-access"]:
                self.media(replanned=query.get("v") == ["2"])
            else:
                self.json({"code": "invalid_token"}, 401)
        elif self.server.enable_remote_subtitles and path == "/api/v2/subtitles/fixture-remote-file":
            self.remote_subtitles("list")
        elif (self.server.enable_subtitles or self.server.enable_remote_subtitles) and path.startswith("/api/v2/stream/fixture-session/subtitles/"):
            self.subtitle(path, parse_qs(target.query))
        else:
            self.json({"code": "not_found"}, 404)

    def do_PUT(self):
        route = urlsplit(self.path)
        prefix = "/api/v2/settings/values/"
        if not self.server.library_navigation or not route.path.startswith(prefix):
            self.json({"code": "not_found"}, 404)
            return
        body = self.body()
        if not self.has_profile() or self.headers["X-Profile-Id"] != "fixture-family":
            self.json({"code": "profile_required"}, 403)
            return
        key = route.path.removeprefix(prefix)
        value = body.get("value")
        if (key not in {"ui.library_order", "ui.disabled_library_ids"} or
                parse_qs(route.query) != {"scope": ["profile"]} or not isinstance(value, list) or
                not all(type(identifier) is int and 1 <= identifier <= 3 for identifier in value)):
            self.json({"code": "validation_failed"}, 422)
            return
        with self.server.state_lock:
            self.server.navigation["fixture-family"][key] = value
        self.log_message("Saved Silo navigation %s %s", key, value)
        self.json({})

    def do_POST(self):
        path = urlsplit(self.path).path
        body = self.body()
        if path == "/api/v2/auth/login":
            if body == {"username": "viewer", "password": "fixture-password"}:
                self.json(TOKENS)
            else:
                self.json({"code": "invalid_token"}, 401)
        elif path == "/api/v2/auth/device/start" and not self.has_account():
            with self.server.state_lock:
                self.server.device_approved = False
            self.json({"device_code": "fixture-device", "user_code": "4821-7730", "expires_in": 120,
                       "interval": 1, "verification_uri_complete": "/activate?code=48217730"}, 201)
        elif path == "/api/v2/auth/device/poll" and body.get("device_code") == "fixture-device" and not self.has_account():
            with self.server.state_lock:
                approved = self.server.device_approved
            self.json({"status": "approved", "tokens": TOKENS} if approved else {"status": "pending", "poll_after": 1})
        elif path == "/fixture/approve-device":
            with self.server.state_lock:
                self.server.device_approved = True
            self.response(204)
        elif path == "/api/v2/profiles/fixture-family/verify-pin" and self.has_account():
            self.json({"valid": True, "profile_token": "fixture-proof"} if body.get("pin") == "1234" else {"valid": False})
        elif getattr(self.server, "library_facets", False) and path == "/api/v2/catalog/letters":
            if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
                self.alphabet_reject(403)
                return
            if body != {"library_id": "1", "type": "movie", "order": "asc", "groups": CATALOG_FACET_GROUPS}:
                self.alphabet_reject()
                return
            with self.server.state_lock:
                self.server.indexed_facet_queries += 1
            self.json({"total": 260, "letters": [{"letter": "Z", "position": 205, "count": 55}]})
        elif getattr(self.server, "library_browse_options", False) and path == "/api/v2/catalog/letters":
            if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
                self.alphabet_reject(403)
                return
            if body != {"library_id": "1", "type": "movie", "order": "asc", "groups": RESUMABLE_FAVORITES}:
                self.alphabet_reject()
                return
            with self.server.state_lock:
                self.server.filtered_letters += 1
            self.json({"total": 260, "letters": [{"letter": "Z", "position": 205, "count": 55}]})
        elif getattr(self.server, "library_letters", False) and path == "/api/v2/catalog/letters":
            if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
                self.alphabet_reject(403)
                return
            library = body.get("library_id")
            if library not in ("1", "2", "3") or body != {"library_id": library, "type": "movie", "order": "asc"}:
                self.alphabet_reject()
                return
            with self.server.state_lock:
                self.server.letter_requests.append(f"fixture-family:{library}")
            if library == "2":
                self.json({"code": "not_found"}, 404)
            else:
                self.json({"total": 260, "letters": [{"letter": "Z", "position": 205, "count": 55}]})
        elif self.server.enable_remote_subtitles and path in ("/api/v2/subtitles/search", "/api/v2/subtitles/download"):
            self.remote_subtitles(path.rsplit("/", 1)[-1], body)
        elif path == "/api/v2/playback/start" and self.has_profile():
            file_id = self.profile_title()["versions"][0]["file_id"]
            if body.get("file_id") != file_id or body.get("protocol_version") != 3:
                self.json({"code": "validation_failed"}, 422)
                return
            with self.server.state_lock:
                self.server.start_files.append(file_id)
                self.server.media_requests = 0
                self.server.replanned_media_requests = 0
                self.server.quality_cap = None
                self.server.replan_position = None
                self.server.position = None
                self.server.remote_saved = False
                self.server.remote_listings = 0
                self.server.remote_replans = 0
            self.json({
                "outcome": "playable",
                "session_id": "fixture-session",
                "playback_plan": {
                    "delivery": "original_http",
                    "plan_id": "fixture-plan-1",
                    "plan_attempt_key": "v3:fixture-plan-1",
                    "selected_tracks": {"audio": {"id": "file:fixture-remote-file:audio:0", "index": 0}}
                    if self.active_file() == "fixture-remote-file" else {},
                    "effective_media_file_id": self.active_file(),
                    "subtitle": self.subtitle_inventory(),
                    "stream": {"url": "/api/v2/stream/fixture-session?st=fixture-signed", "container": "mp4", "headers": {}},
                    "timeline": {"player_start_seconds": 0,
                                 "timeline_offset_seconds": 20 if self.active_file() == "fixture-remote-file"
                                 else self.server.timeline_offset},
                },
            }, 201)
        elif path == "/api/v2/playback/fixture-session/replan" and self.has_profile():
            if self.active_file() == "fixture-remote-file" and body.get("operation") == "track_change":
                self.remote_subtitle_replan(body)
                return
            if (body.get("operation") != "quality_change" or body.get("failed_plan_id") != "fixture-plan-1"
                    or body.get("plan_attempt_key") != "v3:fixture-plan-1" or "position_seconds" not in body):
                self.json({"code": "validation_failed"}, 422)
                return
            with self.server.state_lock:
                self.server.replan_position = body["position_seconds"]
                self.server.quality_cap = body.get("bandwidth_cap_kbps")
            self.json({
                "outcome": "playable",
                "session_id": "fixture-session",
                "playback_plan": {
                    "delivery": "original_http",
                    "plan_id": "fixture-plan-2",
                    "plan_attempt_key": "v3:fixture-plan-2",
                    "selected_tracks": {},
                    "effective_media_file_id": self.active_file(),
                    "subtitle": self.subtitle_inventory(replaced=True),
                    "stream": {"url": "/api/v2/stream/fixture-session?st=fixture-signed&v=2", "container": "mp4", "headers": {}},
                    "timeline": {"player_start_seconds": 0 if self.server.enable_subtitles else body["position_seconds"],
                                 "timeline_offset_seconds": 20 if self.server.enable_subtitles else 0},
                },
            })
        elif path in ("/api/v2/playback/fixture-session/progress", "/api/v2/auth/logout") and self.has_account():
            self.response(204)
        else:
            self.json({"code": "not_found"}, 404)

    def do_DELETE(self):
        body = self.body()
        if urlsplit(self.path).path == "/api/v2/playback/fixture-session" and self.has_profile() and body.get("stop_id"):
            with self.server.state_lock:
                self.server.position = body.get("position")
            self.response(204)
        else:
            self.json({"code": "not_found"}, 404)

    def media(self, replanned=False):
        media = self.server.media
        headers = {"Accept-Ranges": "bytes"}
        requested = self.headers.get("Range")
        if requested:
            match = re.fullmatch(r"bytes=(\d+)-(\d*)", requested)
            if not match:
                self.response(416, headers={"Content-Range": f"bytes */{len(media)}"})
                return
            start = int(match[1])
            end = min(int(match[2]) if match[2] else len(media) - 1, len(media) - 1)
            if start > end:
                self.response(416, headers={"Content-Range": f"bytes */{len(media)}"})
                return
            headers["Content-Range"] = f"bytes {start}-{end}/{len(media)}"
            payload = media[start:end + 1]
            status = 206
        else:
            payload = media
            status = 200
        if self.command == "GET":
            with self.server.state_lock:
                self.server.media_requests += 1
                if replanned:
                    self.server.replanned_media_requests += 1
        self.response(status, payload, "video/mp4", headers)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8098)
    parser.add_argument("--library-navigation", action="store_true")
    parser.add_argument("--library-letters", action="store_true")
    parser.add_argument("--library-browse-options", action="store_true")
    parser.add_argument("--library-facets", action="store_true")
    parser.add_argument("--media", type=Path, default=Path(__file__).resolve().parents[1] / "Resources" / "Demo.mp4")
    parser.add_argument("--timeline-offset", type=int, default=0)
    parser.add_argument("--subtitles", action="store_true")
    parser.add_argument("--remote-subtitles", action="store_true")
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), Fixture) as server:
        server.media = args.media.read_bytes()
        server.timeline_offset = args.timeline_offset
        server.enable_subtitles = args.subtitles
        server.enable_remote_subtitles = args.remote_subtitles
        server.remote_saved = False
        server.remote_searches = 0
        server.remote_downloads = 0
        server.remote_listings = 0
        server.remote_replans = 0
        server.remote_replan_position = None
        server.subtitle_requests = []
        server.start_files = []
        server.rejected_subtitle_requests = 0
        server.state_lock = threading.Lock()
        server.library_navigation = args.library_navigation
        server.library_letters = args.library_letters
        server.library_browse_options = args.library_browse_options
        server.library_facets = args.library_facets
        server.facet_requests = []
        server.indexed_facet_queries = 0
        server.facet_window_offsets = []
        server.sorted_catalogs = []
        server.filtered_letters = 0
        server.filtered_seeks = []
        server.letter_requests = []
        server.seek_offsets = []
        server.next_libraries = []
        server.alphabet_rejected = 0
        server.expired_window_asked = False
        server.refreshed_window = False
        server.navigation = {
            "fixture-family": {"ui.library_order": [1, 2, 3], "ui.disabled_library_ids": [3]},
            "fixture-open": {"ui.library_order": [], "ui.disabled_library_ids": []},
        }
        server.position = None
        server.media_requests = 0
        server.replanned_media_requests = 0
        server.quality_cap = None
        server.replan_position = None
        server.device_approved = False
        print(f"MOONFIN_SILO_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
