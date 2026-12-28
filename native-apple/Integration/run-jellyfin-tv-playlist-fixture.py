#!/usr/bin/env python3
"""Serve two authorized Jellyfin playlists and real MP4 playback on Apple TV."""

import argparse
import re
import runpy
import signal
import subprocess
import tempfile
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Event, Lock
from urllib.parse import parse_qs, urlsplit


NEXT_UP = runpy.run_path(str(Path(__file__).with_name("run-next-up-fixture.py")))
SHARED = NEXT_UP["SHARED"]
FIRST, SECOND, THIRD = (NEXT_UP[key] for key in ("FIRST", "SECOND", "THIRD"))
COLLECTION_SERIES = "44444444444444444444444444444444"
COLLECTION_AUDIO = "55555555555555555555555555555555"
OUTSIDE = "66666666666666666666666666666666"
UNRELEASED = "77777777777777777777777777777777"
USER = SHARED["USER"]
RUN_SECONDS = 45
PLAYLISTS = {
    "other-playlist": {"Id": "other-playlist", "Name": "Other Playlist", "Type": "Playlist", "ChildCount": 1},
    "road-trip": {"Id": "road-trip", "Name": "Road Trip Playlist", "Type": "Playlist", "ChildCount": 2},
}


COLLECTIONS = {
    "archive-collection": {"Id": "archive-collection", "Name": "Archive Collection", "Type": "BoxSet", "ChildCount": 1},
    "cinema-duology": {"Id": "cinema-duology", "Name": "Cinema Duology", "Type": "BoxSet", "ChildCount": 2,
                       "Overview": "The verified Cinema Duology synopsis."},
}


def film(item, name, *, played=False):
    return {
        "Id": item, "Name": name, "Type": "Movie", "MediaType": "Video",
        "RunTimeTicks": RUN_SECONDS * 10_000_000,
        "PlaylistItemId": "entry-" + item,
        "UserData": {"Played": played, "PlaybackPositionTicks": 0},
    }


def chronological_collection_rows():
    rows = {
        FIRST: {**film(FIRST, "Zulu First Voyage"), "PremiereDate": "1999-03-15T00:00:00Z",
                "ProductionYear": 2099, "Overview": "The verified First Voyage synopsis."},
        SECOND: {**film(SECOND, "Alpha Second Voyage"), "ProductionYear": 2000,
                 "Overview": "The verified Second Voyage synopsis."},
    }
    same_release = "2000-01-01T00:00:00.000Z"
    for number, title, premiere in [
        (102, "BRAVO Same Date", same_release),
        (101, "Bravo Same Date", same_release),
        (103, "Charlie Same Date", same_release),
        (104, "Zulu Undated", None),
        (105, "Alpha Undated", None),
    ]:
        item = f"{number:032x}"
        rows[item] = {**film(item, title), "PremiereDate": premiere}
    for number in range(60):
        item = f"{200 + number:032x}"
        rows[item] = {**film(item, f"Middle Release {number:02}"), "PremiereDate": "2050-01-01T00:00:00Z"}
    return rows


class PlaylistFixture(NEXT_UP["NextUpFixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path
        query = parse_qs(route.query)
        if self.server.collection_order and path.startswith("/scope/Moonfin/Collections/"):
            if not self.authorized("scope"):
                return
            if path != "/scope/Moonfin/Collections/cinema-duology/Order" or query:
                return self.send_error(422)
            self.record("collection-order", "cinema-duology", route=path)
            if self.server.collection_order == "saved":
                return self.reply([OUTSIDE, THIRD, THIRD])
            if self.server.collection_order == "empty":
                return self.reply([])
            return self.send_error(403 if self.server.collection_order == "denied" else 404)
        if self.server.mixed_queue and path == f"/scope/Audio/{SECOND}/stream":
            return self.stream(SECOND, query, headers_only=False)
        viewer_items = f"/scope/Users/{USER}/Items"
        if self.server.collection_playback:
            series = re.fullmatch(r"/scope/Shows/([^/]+)/Episodes", path)
            if series:
                if not self.authorized("scope"):
                    return
                if series[1] != COLLECTION_SERIES or query.get("UserId") != [USER]:
                    return self.send_error(422)
                self.record("collection-series", COLLECTION_SERIES)
                return self.page([self.server.rows[item] for item in self.server.collection_episodes])
        if self.server.collection_details:
            if path == viewer_items and query.get("IncludeItemTypes") == ["BoxSet"]:
                if self.authorized("scope"):
                    self.page(list(COLLECTIONS.values()))
                return
            if path.startswith(viewer_items + "/") and path.rsplit("/", 1)[-1] in COLLECTIONS:
                if self.authorized("scope"):
                    selected = path.rsplit("/", 1)[-1]
                    self.record("collection-details", selected)
                    self.reply({**COLLECTIONS[selected], "ChildCount": self.server.collection_child_counts[selected]})
                return
            if path == viewer_items and query.get("ParentId", [None])[0] in COLLECTIONS:
                if not self.authorized("scope"):
                    return
                selected = query["ParentId"][0]
                event = "collection-members" if "StartIndex" in query else "collection-preview"
                rows = [self.server.rows[item] for item in self.server.collection_members[selected]]
                if self.server.collection_playback and event == "collection-members":
                    recursive = query.get("Recursive") == ["true"]
                    if recursive and (selected != "cinema-duology" or set(query.get("IncludeItemTypes", [""])[0].split(","))
                                      != {"Episode", "Movie", "Video", "Audio"}):
                        return self.send_error(422)
                    if query.get("Limit") != ["60"]:
                        return self.send_error(422)
                    if recursive:
                        rows = [self.server.rows[item] for item in self.server.collection_playable]
                        if self.server.collection_row_revoked.is_set():
                            rows = [row for row in rows if row["Id"] != SECOND]
                        event = "collection-playable"
                    elif not query.get("SortBy"):
                        event = "collection-server-order"
                    elif query.get("SortBy") == ["SortName"]:
                        rows = sorted(rows, key=lambda row: row["Name"].lower())
                    offset = int(query["StartIndex"][0])
                    page = rows[offset:offset + 60]
                    self.record(event, selected, offset=offset, members=[row["Id"] for row in page])
                    return self.reply({"Items": page, "TotalRecordCount": len(rows)})
                if self.server.collection_chronology and event == "collection-members":
                    if (query.get("Recursive", ["false"]) != ["false"] or query.get("SortBy") != ["SortName"]
                            or query.get("SortOrder") != ["Ascending"] or query.get("Limit") != ["60"]):
                        return self.send_error(422)
                    offset = int(query["StartIndex"][0])
                    ordered = sorted(rows, key=lambda row: row["Name"].lower())
                    page = ordered[offset:offset + 60]
                    self.record(event, selected, offset=offset, members=[row["Id"] for row in page])
                    return self.reply({"Items": page, "TotalRecordCount": len(rows)})
                self.record(event, selected)
                return self.page(rows)
        if path == viewer_items and query.get("IncludeItemTypes") == ["Playlist"]:
            if self.authorized("scope"):
                self.page(list(PLAYLISTS.values()))
            return
        if path.startswith(viewer_items + "/") and path.rsplit("/", 1)[-1] in PLAYLISTS:
            if self.authorized("scope"):
                self.reply(PLAYLISTS[path.rsplit("/", 1)[-1]])
            return
        membership = re.fullmatch(r"/scope/Playlists/([^/]+)/Items", path)
        if membership:
            if not self.authorized("scope"):
                return
            selected = membership[1]
            if query.get("UserId") != [USER] or selected not in PLAYLISTS:
                return self.send_error(422)
            self.record("playlist", selected)
            ids = self.server.road_trip_order if selected == "road-trip" else (THIRD,)
            return self.page([self.server.rows[item] for item in ids])
        if self.server.collection_details and path.startswith(viewer_items + "/"):
            identifier = path.rsplit("/", 1)[-1]
            if identifier in self.server.rows:
                if self.authorized("scope"):
                    self.record("member-details", identifier)
                    self.reply(self.server.rows[identifier])
                return
        return super().do_GET()

    def do_HEAD(self):
        route = urlsplit(self.path)
        if self.server.mixed_queue and route.path == f"/scope/Audio/{SECOND}/stream":
            return self.stream(SECOND, parse_qs(route.query), headers_only=True)
        return super().do_HEAD()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/collection-playlist-fixture/revoke-nested":
            if not self.server.collection_row_revocation or self.headers.get("X-Moonfin-Fixture") != "revoke-nested":
                return self.send_error(404)
            self.server.collection_row_revoked.set()
            self.record("collection-row-revoked", SECOND)
            return self.reply({})
        if self.server.collection_sort_index and path.startswith("/scope/Moonfin/Collections/"):
            if self.authorized("scope"):
                self.record("collection-order-write", path)
                return self.send_error(405)
            return
        return super().do_POST()

    def stream(self, item, query, headers_only):
        allowed = (item in NEXT_UP["SOURCES"] and query.get("api_key") == ["scope-fixture-token"]
                   and query.get("Static") == ["true"] and query.get("MediaSourceId") == [NEXT_UP["SOURCES"][item]]
                   and query.get("PlaySessionId") == ["session-" + item])
        if allowed and not headers_only:
            self.record("stream", item, source=NEXT_UP["SOURCES"][item], session="session-" + item,
                        route=urlsplit(self.path).path)
        return super().stream(item, query, headers_only)


def main():
    def stop(signum, _):
        raise SystemExit(signum)

    signal.signal(signal.SIGTERM, stop)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--watched-prefix", action="store_true")
    parser.add_argument("--collection-details", action="store_true")
    parser.add_argument("--collection-chronology", action="store_true")
    parser.add_argument("--collection-playback",
                        choices=("fresh", "resume", "selected-member", "selected-member-movie", "mixed-queue",
                                 "mixed-queue-audio-first", "mixed-queue-completion"))
    parser.add_argument("--collection-shuffle", choices=("top-level", "recursive-fallback"))
    parser.add_argument("--collection-order", choices=("saved", "empty", "denied", "absent"))
    parser.add_argument("--collection-sort-index", action="store_true")
    parser.add_argument("--collection-row-revocation", action="store_true")
    parser.add_argument("--queue-stop", choices=("hold", "reject"))
    args = parser.parse_args()
    if args.collection_order and args.collection_playback != "fresh":
        parser.error("--collection-order requires --collection-playback fresh")
    if args.collection_sort_index and args.collection_order != "saved":
        parser.error("--collection-sort-index requires --collection-order saved")
    natural_completion = args.collection_playback == "mixed-queue-completion"
    audio_first = args.collection_playback == "mixed-queue-audio-first" or natural_completion
    mixed_queue = args.collection_playback == "mixed-queue" or audio_first
    if mixed_queue and not args.queue_stop:
        parser.error("mixed-queue requires --queue-stop hold or reject")
    duration = 80 if mixed_queue else RUN_SECONDS
    with tempfile.TemporaryDirectory(prefix="moonfin-tv-playlist-media-") as scratch:
        movie = SHARED["generate_movie"](Path(scratch) / "playlist.mp4", duration=duration)
        with ThreadingHTTPServer(("127.0.0.1", args.port), PlaylistFixture) as server:
            server.video = movie
            server.runtime = duration * 10_000_000
            server.road_trip_order = (SECOND, FIRST) if args.watched_prefix else (FIRST, SECOND)
            server.rows = {
                FIRST: film(FIRST, "Opening Film"),
                SECOND: film(SECOND, "Coast Film", played=True),
                THIRD: film(THIRD, "Unrelated Film"),
            }
            server.collection_playback = args.collection_playback or args.collection_shuffle
            server.collection_order = args.collection_order
            server.collection_sort_index = args.collection_sort_index
            server.collection_row_revocation = args.collection_row_revocation
            server.collection_row_revoked = Event()
            server.mixed_queue = mixed_queue
            server.collection_details = args.collection_details or args.collection_chronology or server.collection_playback
            server.collection_chronology = args.collection_chronology
            server.collection_members = {"cinema-duology": (FIRST, SECOND), "archive-collection": (THIRD,)}
            if args.collection_details:
                server.rows[FIRST] = {**film(FIRST, "First Voyage"), "PremiereDate": "2019-03-15T00:00:00Z",
                                      "Overview": "The verified First Voyage synopsis."}
                server.rows[SECOND] = {**film(SECOND, "Second Voyage"), "PremiereDate": "2022-07-21T00:00:00Z",
                                       "Overview": "The verified Second Voyage synopsis."}
            if args.collection_chronology:
                rows = chronological_collection_rows()
                server.rows.update(rows)
                server.collection_members["cinema-duology"] = tuple(rows)
            if server.collection_playback:
                resumes = args.collection_playback == "resume"
                server.rows.update({
                    FIRST: {**film(FIRST, "Zulu Opening Movie", played=resumes), "ProductionYear": 2020},
                    SECOND: {**film(SECOND, "Nested Episode"), "Type": "Episode", "SeriesId": COLLECTION_SERIES,
                             "SeriesName": "Voyage Series", "IndexNumber": 1, "ParentIndexNumber": 1,
                             "UserData": {"Played": False, "PlaybackPositionTicks": 80_000_000 if resumes else 0}},
                    THIRD: {**film(THIRD, "Alpha Closing Video"), "Type": "Video", "ProductionYear": 2010},
                    COLLECTION_SERIES: {"Id": COLLECTION_SERIES, "Name": "Voyage Series", "Type": "Series",
                                        "ProductionYear": 2019, "ChildCount": 1},
                    COLLECTION_AUDIO: {**film(COLLECTION_AUDIO, "Hidden Soundtrack"), "Type": "Audio", "MediaType": "Audio"},
                    OUTSIDE: film(OUTSIDE, "Unrelated Archive Movie"),
                })
                server.collection_members = {"cinema-duology": (FIRST, COLLECTION_SERIES, THIRD),
                                             "archive-collection": (OUTSIDE,)}
                server.collection_playable = (THIRD, COLLECTION_AUDIO, SECOND, FIRST)
                server.collection_episodes = (SECOND,)
            if args.collection_order:
                server.rows[SECOND]["PremiereDate"] = "1998-04-01T00:00:00Z"
            if args.collection_sort_index:
                additional = []
                for number in range(200, 261):
                    item = f"{number:032x}"
                    title = "Zeta Latest Filing" if number == 260 else f"Middle Release {number - 200:02}"
                    server.rows[item] = {**film(item, title), "ProductionYear": 2025 if number == 260 else 2024}
                    additional.append(item)
                server.collection_members["cinema-duology"] += tuple(additional)
                server.collection_playable += tuple(additional)
            if args.collection_playback in ("selected-member", "selected-member-movie"):
                server.rows[SECOND]["UserData"]["PlaybackPositionTicks"] = 80_000_000
                server.rows[THIRD]["UserData"]["PlaybackPositionTicks"] = 110_000_000
                server.rows[THIRD]["Overview"] = "The verified selected video synopsis."
                if args.collection_playback == "selected-member-movie":
                    server.rows[THIRD]["Type"] = "Movie"
            if mixed_queue:
                audio = Path(scratch) / "soundtrack.m4a"
                audio_duration = 8 if natural_completion else duration
                subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi",
                                "-i", "sine=frequency=440:sample_rate=44100", "-t", str(audio_duration),
                                "-c:a", "aac", "-movflags", "+faststart", str(audio)], check=True)
                server.fixture_media = {NEXT_UP["ALIASES"][SECOND]: (audio.read_bytes(), "audio/mp4")}
                server.fixture_containers = {SECOND: "m4a"}
                server.rows.update({
                    FIRST: {**film(FIRST, "Opening Camera Roll"), "Type": "Video", "ProductionYear": 2010},
                    SECOND: {**film(SECOND, "Harbor Soundtrack"), "Type": "Audio", "MediaType": "Audio",
                             "ProductionYear": 2020, "Artists": ["Fixture Quartet"], "Album": "Screening Sessions"},
                    THIRD: {**film(THIRD, "Final Camera Roll"), "Type": "Video", "ProductionYear": 2021},
                })
                for item in (FIRST, SECOND, THIRD):
                    server.rows[item]["RunTimeTicks"] = server.runtime
                server.rows[SECOND]["RunTimeTicks"] = audio_duration * 10_000_000
                server.fixture_runtimes = {SECOND: server.rows[SECOND]["RunTimeTicks"]}
                server.collection_members["cinema-duology"] = (SECOND, FIRST, THIRD) if audio_first else (FIRST, SECOND, THIRD)
                server.collection_playable = (THIRD, FIRST, SECOND)
            if args.collection_shuffle == "top-level":
                server.rows[FIRST]["UserData"] = {"Played": False, "PlaybackPositionTicks": 60_000_000}
                server.rows[THIRD]["UserData"] = {"Played": True, "PlaybackPositionTicks": 0}
                server.rows[UNRELEASED] = {**film(UNRELEASED, "An Unreleased Movie"),
                                          "PremiereDate": "2099-01-01T00:00:00Z"}
                server.collection_members["cinema-duology"] += (UNRELEASED,)
            elif args.collection_shuffle == "recursive-fallback":
                server.rows[SECOND]["UserData"] = {"Played": False, "PlaybackPositionTicks": 60_000_000}
                server.rows[THIRD] = {**server.rows[SECOND], "Id": THIRD, "Name": "Second Nested Episode", "IndexNumber": 2}
                server.collection_members["cinema-duology"] = (COLLECTION_SERIES,)
                server.collection_playable = server.collection_episodes = (SECOND, THIRD)
            server.collection_child_counts = {key: len(items) for key, items in server.collection_members.items()}
            if args.collection_shuffle == "recursive-fallback":
                server.collection_child_counts["cinema-duology"] = 2
            server.events, server.event_lock = [], Lock()
            server.edl = None
            server.preview_windows = server.tv_secondary_captions = False
            server.tv_primary_next_up = False
            server.track_carry = server.different_audio_default = False
            server.records_progress = True
            stop_item = SECOND if audio_first else FIRST
            server.held_stop_item = stop_item if args.queue_stop == "hold" else None
            server.rejected_stop_item = stop_item
            server.reject_stop = args.queue_stop == "reject"
            server.reject_stop_once = mixed_queue
            server.stop_release = Event()
            print(f"MOONFIN_TV_JELLYFIN_PLAYLIST_FIXTURE=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
