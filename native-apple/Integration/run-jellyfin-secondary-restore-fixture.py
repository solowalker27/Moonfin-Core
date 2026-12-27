#!/usr/bin/env python3
"""Serve authenticated Jellyfin caption editions and two independent viewers."""

import argparse
import json
import re
import runpy
import signal
import tempfile
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Lock
from urllib.parse import parse_qs, urlencode, urlsplit


NEXT_UP = runpy.run_path(str(Path(__file__).with_name("run-next-up-fixture.py")))
SHARED = NEXT_UP["SHARED"]
FIRST = NEXT_UP["FIRST"]
SECOND = NEXT_UP["SECOND"]
SOURCE = NEXT_UP["SOURCES"][FIRST]
ALTERNATE = "dddddddddddddddddddddddddddddddd"
VIEWERS = {"scope-fixture-token": "fixture", "scope-other-viewer-token": "other-viewer"}
ENGLISH, FRENCH = NEXT_UP["CAPTION_STREAMS"][:2]


class CaptionRestoreFixture(NEXT_UP["NextUpFixture"]):
    def viewer(self, query=None):
        if query is not None:
            return VIEWERS.get(query.get("api_key", [""])[0])
        authorization = self.headers.get("Authorization", "")
        token = re.search(r'Token="([^"]+)"', authorization)
        return VIEWERS.get(token[1]) if token else None

    def authorized(self, server):
        if server == "scope" and self.viewer():
            return True
        self.send_error(401)
        return False

    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path
        query = parse_qs(route.query)
        subtitle = re.fullmatch(r"/scope/Videos/([a-f0-9]+)/([a-f0-9]+)/Subtitles/(\d+)/Stream\.js", path)
        if subtitle:
            if not self.authorized("scope"):
                return
            item, source, index = subtitle.groups()
            playback = self.server.current.get((self.viewer(), item, source))
            cue = self.server.playbacks.get(playback, {}).get("cues", {}).get(int(index))
            self.record("subtitle", item, source=source, subtitle=int(index), viewer=self.viewer(), session=playback)
            if cue is None:
                return self.send_error(404)
            return self.reply({"TrackEvents": [
                {"StartPositionTicks": 115_000_000 if item == FIRST else 0, "EndPositionTicks": 300_000_000, "Text": cue}
            ]})
        if path.startswith("/scope/Plugins/Edl/ByItem/"):
            if not self.authorized("scope"):
                return
            item = path.rsplit("/", 1)[1]
            source = query.get("mediaSourceId", [None])[0]
            if (self.viewer(), item, source) not in self.server.current:
                return self.send_error(404)
            self.record("edl", item, source=source, viewer=self.viewer())
            data = b"2 9 0\n"
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        if self.viewer() == "other-viewer":
            # The shared catalogue fixture uses one synthetic viewer in its URL paths.
            path = path.replace("/Users/other-viewer/", "/Users/fixture/")
            if query.get("UserId") == ["other-viewer"]:
                query["UserId"] = ["fixture"]
            self.path = path + ("?" + urlencode(query, doseq=True) if query else "")
        return super().do_GET()

    def do_POST(self):
        route = urlsplit(self.path)
        path = route.path
        if path.startswith("/caption-fixture/edition/"):
            edition = path.rsplit("/", 1)[1]
            if self.headers.get("X-Moonfin-Fixture") != "caption-restore" or edition not in {"reindexed", "alternate"}:
                return self.send_error(403)
            self.server.edition = edition
            return self.reply({})
        negotiation = re.fullmatch(r"/scope/Items/([a-f0-9]+)/PlaybackInfo", path)
        if not negotiation and not path.startswith("/scope/Sessions/Playing"):
            return super().do_POST()
        if not self.authorized("scope"):
            return
        viewer = self.viewer()
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
        if negotiation:
            item = negotiation[1]
            if (item not in NEXT_UP["SOURCES"] or body.get("UserId") != viewer
                    or parse_qs(route.query).get("userId") != [viewer] or not body.get("EnableDirectPlay")):
                return self.send_error(422)
            source, tracks, cues = self.media(item)
            with self.server.event_lock:
                session = f"caption-session-{len(self.server.playbacks) + 1}"
                self.server.playbacks[session] = {"viewer": viewer, "item": item, "source": source, "cues": cues}
                self.server.current[viewer, item, source] = session
            self.record("negotiate", item, source=source, viewer=viewer, session=session)
            return self.reply({"PlaySessionId": session, "MediaSources": [
                {"Id": source, "Container": "mp4", "SupportsDirectPlay": True,
                 "RunTimeTicks": self.server.runtime, "MediaStreams": tracks}
            ]})
        item, source, session = body.get("ItemId"), body.get("MediaSourceId"), body.get("PlaySessionId")
        current = self.server.playbacks.get(session)
        if current is None or (current["viewer"], current["item"], current["source"]) != (viewer, item, source):
            return self.send_error(422)
        event = "stop" if path.endswith("/Stopped") else "progress" if path.endswith("/Progress") else "start"
        self.record(event, item, source=source, viewer=viewer, session=session,
                    ticks=body.get("PositionTicks"), paused=body.get("IsPaused"))
        return self.reply({})

    def media(self, item):
        if item != FIRST:
            return NEXT_UP["SOURCES"][item], [ENGLISH, FRENCH], {23: "Next episode English", 71: "Wrong episode French"}
        if self.server.edition == "alternate":
            return ALTERNATE, [ENGLISH, FRENCH], {71: "Wrong edition French"}
        if self.server.edition == "reindexed":
            previous_slot = {**FRENCH, "DisplayTitle": "Other French Dialogue"}
            return SOURCE, [ENGLISH, previous_slot, {**FRENCH, "Index": 97}], {
                23: "Source clock English", 71: "Wrong old index", 97: "Reindexed source French"
            }
        return SOURCE, [ENGLISH, FRENCH], {23: "Source clock English", 71: "Original source French"}

    def stream(self, item, query, headers_only):
        session = self.server.playbacks.get(query.get("PlaySessionId", [None])[0])
        viewer = self.viewer(query)
        if (session is None or session["viewer"] != viewer or session["item"] != item
                or query.get("MediaSourceId") != [session["source"]]):
            return self.send_error(403)
        alias = NEXT_UP["ALIASES"][item]
        inherited = {**query, "api_key": ["scope-fixture-token"], "MediaSourceId": ["source-" + alias],
                     "PlaySessionId": ["session-" + alias]}
        return SHARED["EpisodesFixture"].stream(self, alias, inherited, headers_only)


def main():
    def stop(signum, _):
        raise SystemExit(signum)

    signal.signal(signal.SIGTERM, stop)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="moonfin-caption-restore-") as scratch:
        movie = SHARED["generate_movie"](Path(scratch) / "episode.mp4")
        with ThreadingHTTPServer(("127.0.0.1", args.port), CaptionRestoreFixture) as server:
            server.video = movie
            server.runtime = SHARED["RUNTIME"]
            server.tv_secondary_captions = False
            server.track_carry = False
            server.different_audio_default = False
            server.preview_windows = False
            server.event_lock = Lock()
            server.events = []
            server.playbacks = {}
            server.current = {}
            server.edition = "original"
            first = SHARED["episode"](FIRST, "The First Light", 1, 1, 120_000_000, Chapters=[
                {"Name": "Opening Light", "StartPositionTicks": 0},
                {"Name": "Harbor Turn", "StartPositionTicks": 425_000_000},
            ])
            server.rows = {**NEXT_UP["ROWS"],
                           FIRST: first}
            print(f"MOONFIN_JELLYFIN_TV_CAPTION_RESTORE_URL=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
