#!/usr/bin/env python3
"""Serve strict authenticated subtitle downloads and selected-source playback on loopback."""

import argparse
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory
from threading import Lock
from urllib.parse import parse_qs, unquote, urlsplit


SHARED = run_path(Path(__file__).with_name("run-cinema-mode-fixture.py"))
ITEM = SHARED["FEATURE"]
SOURCE = "99999999999999999999999999999999"
TITLE = "Remote Subtitle Fixture"
OLD = {"Index": 4, "Type": "Subtitle", "Codec": "srt", "IsExternal": True, "Title": "Existing English"}
NEW = {"Index": 9, "Type": "Subtitle", "Codec": "srt", "IsExternal": True, "Title": "Downloaded French"}
PROVIDER_ID = "local_provider+fr=opaque"
CAPTION = "Bonjour from the selected version"
VERSIONS = SHARED["TITLES"][ITEM]["MediaSources"]
VERSIONS[1].update(Id=SOURCE, MediaStreams=[OLD])
SHARED["TITLES"][ITEM].update(Name=TITLE)


class Fixture(SHARED["Fixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        path = route.path
        if path == "/fixture/remote-subtitles":
            with self.server.lock:
                return self.data({
                    "searches": self.server.searches, "downloads": self.server.downloads,
                    "captionRequests": self.server.caption_requests, "sessions": len(self.server.sessions),
                    "edlSources": self.server.edl_sources, "polls": self.server.polls,
                })
        if path == "/System/Info/Public":
            return self.data({"ServerName": TITLE})
        if not self.authorized():
            return super().do_GET()
        policy_route = "/Users/viewer" if self.server.provider == "emby" else "/Users/Me"
        if path == policy_route:
            return self.data({"Id": "viewer", "Policy": {
                "IsAdministrator": False, "IsDisabled": False,
                "EnableSubtitleManagement": False, "EnableSubtitleDownloading": not self.server.deny,
            }})
        if path == f"/Users/viewer/Items/{ITEM}/Intros":
            return self.data({"Items": [], "TotalRecordCount": 0})
        if path == f"/Plugins/Edl/ByItem/{ITEM}":
            active_source = query.get("mediaSourceId", [""])[0]
            if self.server.provider != "jellyfin" or active_source != SOURCE:
                return self.reply(422)
            with self.server.lock:
                self.server.edl_sources.append(active_source)
            return self.reply(200, b"0 8 0\n", "text/plain")
        if path.startswith(f"/Items/{ITEM}/RemoteSearch/Subtitles/"):
            if self.server.deny or query:
                return self.reply(403 if self.server.deny else 422)
            language = path.rsplit("/", 1)[-1]
            with self.server.lock:
                self.server.searches.append(language)
            return self.data([{"Id": PROVIDER_ID, "Name": "Fixture French", "ProviderName": "Local Test Provider",
                               "Language": "fra", "Format": "srt", "IsHashMatch": True}])
        if path == f"/Users/viewer/Items/{ITEM}" and set(query.get("Fields", [""])[0].split(",")) == {"MediaSources", "MediaStreams"}:
            with self.server.lock:
                if self.server.downloads:
                    self.server.polls += 1
                ready = self.server.polls >= 2
            # The wrong version announces a same-index subtitle before the active version is ready.
            return self.data({**SHARED["TITLES"][ITEM], "MediaSources": [
                {**VERSIONS[0], "MediaStreams": [NEW]},
                {**VERSIONS[1], "MediaStreams": [OLD] + ([NEW] if ready else [])},
            ]})
        if path == f"/Videos/{ITEM}/{SOURCE}/Subtitles/4/Stream.js":
            return self.data({"TrackEvents": [{"StartPositionTicks": 80_000_000, "EndPositionTicks": 440_000_000,
                                               "Text": "Existing caption from the selected version"}]})
        if path.startswith(f"/Videos/{ITEM}/") and path.endswith("/Subtitles/9/Stream.js"):
            if path != f"/Videos/{ITEM}/{SOURCE}/Subtitles/9/Stream.js" or self.server.polls < 2:
                return self.reply(422)
            with self.server.lock:
                self.server.caption_requests.append(SOURCE)
            return self.data({"TrackEvents": [{"StartPositionTicks": 80_000_000, "EndPositionTicks": 440_000_000,
                                               "Text": CAPTION}]})
        super().do_GET()

    def do_POST(self):
        route = urlsplit(self.path)
        prefix = f"/Items/{ITEM}/RemoteSearch/Subtitles/"
        if not route.path.startswith(prefix):
            return super().do_POST()
        subtitle = unquote(route.path[len(prefix):])
        if not self.authorized() or self.server.deny:
            return self.reply(403)
        if route.query or subtitle != PROVIDER_ID:
            return self.reply(422)
        with self.server.lock:
            self.server.downloads.append(subtitle)
        self.reply(204)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("provider", nargs="?", choices=("jellyfin", "emby"), default="jellyfin")
    parser.add_argument("--deny", action="store_true")
    options = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-remote-subtitles-") as work:
        movie = SHARED["SHARED"]["fixture_media"](Path(work))
        with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
            server.movie = movie
            server.provider = options.provider
            server.deny = options.deny
            server.lock = Lock()
            server.sessions = {}
            server.intro_requests = []
            server.events = []
            server.searches = []
            server.downloads = []
            server.caption_requests = []
            server.edl_sources = []
            server.polls = 0
            print(f"MOONFIN_REMOTE_SUBTITLE_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
