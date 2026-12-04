#!/usr/bin/env python3
"""Serve an owned Featured movie and a resumable series with generated playback."""

import argparse
import json
import runpy
import subprocess
import tempfile
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


preview = runpy.run_path(str(Path(__file__).with_name("run-media-bar-preview-fixture.py")))
PreviewFixture = preview["PreviewFixture"]
CatalogFixture = preview["CatalogFixture"]
MOVIE_ID = "gallery-first"
SERIES_ID = "gallery-next"
EPISODE_ID = "featured-resume-episode"
PLAYABLE_IDS = {MOVIE_ID, EPISODE_ID}
PLAYING = {"gallery-first": 30_000_000, "featured-resume-episode": 70_000_000}


def episode(item_id, name, index, **user_data):
    return {"Id": item_id, "Name": name, "Type": "Episode", "SeriesId": SERIES_ID,
            "SeriesName": "Featured Fixture Series", "SeasonId": "fixture-season",
            "ParentIndexNumber": 1, "IndexNumber": index, "RunTimeTicks": 420_000_000,
            "PremiereDate": "2025-03-10T00:00:00Z", "UserData": user_data}


EPISODES = [
    episode("featured-played", "Previously Watched", 1, Played=True),
    episode(EPISODE_ID, "Resume This Episode", 2, Played=False, PlaybackPositionTicks=PLAYING[EPISODE_ID]),
    episode("featured-next", "Next in the Season", 3, Played=False),
]


class ActivationFixture(PreviewFixture):
    starts = {}

    @staticmethod
    def gallery_film(key):
        item = CatalogFixture.gallery_film(key)
        if key == "first":
            return {**item, "RunTimeTicks": 420_000_000, "UserData": {"Played": False,
                                                                   "PlaybackPositionTicks": PLAYING[MOVIE_ID]}}
        return {**item, "Name": "Featured Fixture Series", "Type": "Series", "ChildCount": 1}

    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/activation-state":
            self.reply({"starts": dict(self.starts)})
            return
        if route.path in {f"/scope/Videos/{item_id}/stream" for item_id in PLAYABLE_IDS}:
            return self.serve_stream(route)
        if route.path == f"/scope/Shows/{SERIES_ID}/Episodes":
            if self.authorized("scope") and parse_qs(route.query).get("UserId") == ["fixture"]:
                self.page(EPISODES)
            return
        if route.path == f"/scope/Shows/{SERIES_ID}/Seasons":
            if self.authorized("scope"):
                self.page([{"Id": "fixture-season", "Name": "Season 1", "Type": "Season", "IndexNumber": 1,
                            "ParentId": SERIES_ID, "SeriesId": SERIES_ID, "ChildCount": len(EPISODES)}])
            return
        if route.path == f"/scope/Users/fixture/Items/{EPISODE_ID}":
            if self.authorized("scope"):
                self.reply(EPISODES[1])
            return
        return CatalogFixture.do_GET(self)

    def do_HEAD(self):
        route = urlsplit(self.path)
        if route.path in {f"/scope/Videos/{item_id}/stream" for item_id in PLAYABLE_IDS}:
            return self.serve_stream(route, headers_only=True)
        self.send_error(404)

    def do_POST(self):
        route = urlsplit(self.path)
        if route.path.startswith("/scope/Items/") and route.path.endswith("/PlaybackInfo"):
            data = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
            item_id = route.path.split("/")[3]
            if not self.authorized("scope"):
                return
            if (item_id not in PLAYABLE_IDS or parse_qs(route.query).get("userId") != ["fixture"]
                    or data.get("UserId") != "fixture" or not data.get("EnableDirectPlay")):
                return self.send_error(422)
            self.reply({"PlaySessionId": preview["TRAILER_SESSION"], "MediaSources": [
                {"Id": preview["TRAILER_SOURCE"], "Container": "mp4", "SupportsDirectPlay": True,
                 "RunTimeTicks": 420_000_000}
            ]})
            return
        if route.path.startswith("/scope/Sessions/Playing"):
            data = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
            if not self.authorized("scope"):
                return
            if data.get("ItemId") not in PLAYABLE_IDS:
                return self.send_error(422)
            if route.path == "/scope/Sessions/Playing":
                type(self).starts[data["ItemId"]] = data.get("PositionTicks")
                print("FEATURED_PLAY", data.get("ItemId"), data.get("PositionTicks"), flush=True)
            self.reply({})
            return
        return CatalogFixture.do_POST(self)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="moonfin-featured-activation-") as scratch:
        movie = Path(scratch) / "feature.mp4"
        subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi",
                        "-i", "color=c=navy:s=320x180:r=24", "-f", "lavfi", "-i", "anullsrc=r=44100:cl=stereo",
                        "-t", "42", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac",
                        "-movflags", "+faststart", str(movie)], check=True)
        ActivationFixture.video = movie.read_bytes()
        with ThreadingHTTPServer(("127.0.0.1", args.port), ActivationFixture) as server:
            print(f"MOONFIN_MEDIA_BAR_ACTIVATION_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
