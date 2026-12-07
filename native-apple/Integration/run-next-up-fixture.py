#!/usr/bin/env python3
"""Yield an authorized Jellyfin queue at an EDL ending and hold its first Stop receipt."""

import argparse
import json
import re
import runpy
import signal
import tempfile
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Event, Lock
from urllib.parse import parse_qs, urlsplit

SHARED = runpy.run_path(str(Path(__file__).with_name("run-episode-browser-fixture.py")))
FIRST = "11111111111111111111111111111111"
SECOND = "22222222222222222222222222222222"
THIRD = "33333333333333333333333333333333"
SOURCES = {FIRST: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
           SECOND: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
           THIRD: "cccccccccccccccccccccccccccccccc"}
ALIASES = dict(zip(SOURCES, (SHARED["CURRENT"]["Id"], SHARED["MID"]["Id"], SHARED["PICKED"]["Id"])))
EDL = b"117 120 0\n"
ROWS = {
    FIRST: SHARED["episode"](FIRST, "The First Light", 1, 1, 1_150_000_000),
    SECOND: SHARED["episode"](SECOND, "A Later Tide", 1, 2),
    THIRD: SHARED["episode"](THIRD, "Outer Harbor", 1, 3),
}


class NextUpFixture(SHARED["EpisodesFixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path
        query = parse_qs(route.query)
        if path == "/episode-browser-state":
            with self.server.event_lock:
                return self.reply({"events": list(self.server.events)})
        if path == f"/scope/Shows/{SHARED['SERIES']}/Seasons":
            if not self.authorized("scope"):
                return
            return self.page([SHARED["season"](1)])
        if path == f"/scope/Shows/{SHARED['SERIES']}/Episodes":
            if not self.authorized("scope"):
                return
            if query.get("UserId") != [SHARED["USER"]] or query.get("SeasonId", [None]) not in (["season-1"], [None]):
                return self.send_error(422)
            return self.page(list(ROWS.values()))
        detail = re.fullmatch(r"/scope/Users/fixture/Items/([a-f0-9]{32})", path)
        if detail:
            if not self.authorized("scope"):
                return
            if detail[1] not in ROWS:
                return self.send_error(404)
            return self.reply(ROWS[detail[1]])
        edits = re.fullmatch(r"/scope/Plugins/Edl/ByItem/([a-f0-9]{32})", path)
        if edits:
            if not self.authorized("scope"):
                return
            item = edits[1]
            if item not in SOURCES or query.get("mediaSourceId") != [SOURCES[item]]:
                return self.send_error(403)
            self.record("edl", item, source=SOURCES[item])
            if item != FIRST:
                return self.send_error(404)
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(EDL)))
            self.end_headers()
            self.wfile.write(EDL)
            return
        if path.startswith("/scope/MediaSegments/"):
            if not self.authorized("scope"):
                return
            return self.reply({"Items": []})
        return super().do_GET()

    def do_POST(self):
        route = urlsplit(self.path)
        path = route.path
        if path == "/next-up-fixture/release":
            if self.headers.get("X-Moonfin-Fixture") != "release-next-up":
                return self.send_error(403)
            self.server.stop_release.set()
            return self.reply({})
        negotiation = re.fullmatch(r"/scope/Items/([a-f0-9]{32})/PlaybackInfo", path)
        if not negotiation and not path.startswith("/scope/Sessions/Playing"):
            return super().do_POST()
        if not self.authorized("scope"):
            return
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
        if negotiation:
            item = negotiation[1]
            if (item not in SOURCES or body.get("UserId") != SHARED["USER"] or not body.get("EnableDirectPlay")
                    or parse_qs(route.query).get("userId") != [SHARED["USER"]]):
                return self.send_error(422)
            self.record("negotiate", item)
            return self.reply({"PlaySessionId": "session-" + item, "MediaSources": [
                {"Id": SOURCES[item], "Container": "mp4", "SupportsDirectPlay": True, "RunTimeTicks": SHARED["RUNTIME"]}
            ]})
        item = body.get("ItemId")
        if item not in SOURCES or body.get("PlaySessionId") != "session-" + item or body.get("MediaSourceId") != SOURCES[item]:
            return self.send_error(422)
        ticks = body.get("PositionTicks")
        if path.endswith("/Stopped"):
            self.record("stopping", item, ticks=ticks)
            if item == FIRST and not self.server.stop_release.wait(timeout=25):
                self.record("stop-timeout", item)
                return self.send_error(409)
            self.record("stop", item, ticks=ticks)
        elif path == "/scope/Sessions/Playing":
            self.record("start", item, ticks=ticks)
        return self.reply({})

    def stream(self, item, query, headers_only):
        if (item not in SOURCES or query.get("MediaSourceId") != [SOURCES[item]]
                or query.get("PlaySessionId") != ["session-" + item]):
            return self.send_error(403)
        # The shared fixture's byte-serving method uses its own synthetic identifiers.
        alias = ALIASES[item]
        inherited = {**query, "MediaSourceId": ["source-" + alias], "PlaySessionId": ["session-" + alias]}
        return super().stream(alias, inherited, headers_only)


def main():
    def stop(signum, _):
        raise SystemExit(signum)

    signal.signal(signal.SIGTERM, stop)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--hold-stop", action="store_true")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="moonfin-next-up-") as scratch:
        movie = SHARED["generate_movie"](Path(scratch) / "episode.mp4")
        with ThreadingHTTPServer(("127.0.0.1", args.port), NextUpFixture) as server:
            server.video = movie
            server.track_carry = False
            server.different_audio_default = False
            server.event_lock = Lock()
            server.events = []
            server.stop_release = Event()
            if not args.hold_stop:
                server.stop_release.set()
            suffix = "HELD" if args.hold_stop else "DISMISS"
            print(f"MOONFIN_NEXT_UP_{suffix}_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
