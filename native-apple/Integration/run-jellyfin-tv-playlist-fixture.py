#!/usr/bin/env python3
"""Serve two authorized Jellyfin playlists and real MP4 playback on Apple TV."""

import argparse
import re
import runpy
import signal
import tempfile
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Event, Lock
from urllib.parse import parse_qs, urlsplit


NEXT_UP = runpy.run_path(str(Path(__file__).with_name("run-next-up-fixture.py")))
SHARED = NEXT_UP["SHARED"]
FIRST, SECOND, THIRD = (NEXT_UP[key] for key in ("FIRST", "SECOND", "THIRD"))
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


class PlaylistFixture(NEXT_UP["NextUpFixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path
        query = parse_qs(route.query)
        viewer_items = f"/scope/Users/{USER}/Items"
        if self.server.collection_details:
            if path == viewer_items and query.get("IncludeItemTypes") == ["BoxSet"]:
                if self.authorized("scope"):
                    self.page(list(COLLECTIONS.values()))
                return
            if path.startswith(viewer_items + "/") and path.rsplit("/", 1)[-1] in COLLECTIONS:
                if self.authorized("scope"):
                    selected = path.rsplit("/", 1)[-1]
                    self.record("collection-details", selected)
                    self.reply(COLLECTIONS[selected])
                return
            if path == viewer_items and query.get("ParentId", [None])[0] in COLLECTIONS:
                if not self.authorized("scope"):
                    return
                selected = query["ParentId"][0]
                event = "collection-members" if "StartIndex" in query else "collection-preview"
                self.record(event, selected)
                ids = (FIRST, SECOND) if selected == "cinema-duology" else (THIRD,)
                return self.page([self.server.rows[item] for item in ids])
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

    def stream(self, item, query, headers_only):
        allowed = (item in self.server.rows and query.get("api_key") == ["scope-fixture-token"]
                   and query.get("Static") == ["true"] and query.get("MediaSourceId") == [NEXT_UP["SOURCES"][item]]
                   and query.get("PlaySessionId") == ["session-" + item])
        if allowed and not headers_only:
            self.record("stream", item)
        return super().stream(item, query, headers_only)


def main():
    def stop(signum, _):
        raise SystemExit(signum)

    signal.signal(signal.SIGTERM, stop)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--watched-prefix", action="store_true")
    parser.add_argument("--collection-details", action="store_true")
    parser.add_argument("--queue-stop", choices=("hold", "reject"))
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="moonfin-tv-playlist-media-") as scratch:
        movie = SHARED["generate_movie"](Path(scratch) / "playlist.mp4", duration=RUN_SECONDS)
        with ThreadingHTTPServer(("127.0.0.1", args.port), PlaylistFixture) as server:
            server.video = movie
            server.runtime = RUN_SECONDS * 10_000_000
            server.road_trip_order = (SECOND, FIRST) if args.watched_prefix else (FIRST, SECOND)
            server.rows = {
                FIRST: film(FIRST, "Opening Film"),
                SECOND: film(SECOND, "Coast Film", played=True),
                THIRD: film(THIRD, "Unrelated Film"),
            }
            server.collection_details = args.collection_details
            if args.collection_details:
                server.rows[FIRST] = {**film(FIRST, "First Voyage"), "PremiereDate": "2019-03-15T00:00:00Z",
                                      "Overview": "The verified First Voyage synopsis."}
                server.rows[SECOND] = {**film(SECOND, "Second Voyage"), "PremiereDate": "2022-07-21T00:00:00Z",
                                       "Overview": "The verified Second Voyage synopsis."}
            server.events, server.event_lock = [], Lock()
            server.edl = None
            server.preview_windows = server.tv_secondary_captions = False
            server.track_carry = server.different_audio_default = False
            server.records_progress = True
            server.held_stop_item = FIRST if args.queue_stop == "hold" else None
            server.reject_stop = args.queue_stop == "reject"
            server.stop_release = Event()
            print(f"MOONFIN_TV_JELLYFIN_PLAYLIST_FIXTURE=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
