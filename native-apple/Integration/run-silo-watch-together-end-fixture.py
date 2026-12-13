#!/usr/bin/env python3
"""Let real six-second HLS sources finish under a stock Silo room."""

import runpy
import subprocess
import tempfile
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

PAIR = runpy.run_path(str(Path(__file__).with_name("run-silo-watch-together-pair-fixture.py")))
BASE, LOCK, STATE, PREFIX, PROFILES = (PAIR[key] for key in ("BASE", "LOCK", "STATE", "PREFIX", "PROFILES"))
VALUE = {"mode": None, "selection": None, "stages": [], "ends": [], "catalogReads": []}
FIRST = "episode-shared-1-1"
NEXT = "episode-shared-1-2"
SPECIAL = "episode-shared-0-1"
MOVIE = "movie-fixture"
FILE = "301"
NEXT_FILE = "304"
DURATION = 6.0
PAIR["PairFixture"].socket_message.__globals__["POSITION"] = 0


def catalog_title(title):
    if title == MOVIE:
        return {"content_id": title, "type": "movie", "title": "Room Movie",
                "versions": [{"file_id": FILE, "file_name": "Room Movie.mp4"}]}
    episode = 2 if title == NEXT else 1
    season = 0 if title == SPECIAL else 1
    return {"content_id": title, "type": "episode", "title": f"Room Episode {episode}", "series_id": "series-shared",
            "season_number": season, "episode_number": episode,
            "versions": [{"file_id": NEXT_FILE if title == NEXT else FILE, "file_name": f"Episode {episode}.mp4"}]}


class FinishFixture(PAIR["PairFixture"]):
    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/fixture/watch-together-enable-end":
            mode = parse_qs(target.query).get("mode", [])
            with LOCK:
                if VALUE["mode"] is not None or len(mode) != 1 or mode[0] not in {"natural", "manual", "ambiguous", "movie"}:
                    return self.reject_pair("Invalid end fixture mode")
                VALUE["mode"] = mode[0]
                return self.response(204)
        if target.path == "/fixture/watch-together-end":
            with LOCK:
                return self.json({**VALUE, "starts": STATE["roomStarts"], "stops": STATE["roomStops"],
                                  "released": STATE["released"], "rejected": STATE["rejected"]})
        if target.path == "/fixture/watch-together-return-to-lobby":
            with LOCK:
                if VALUE["mode"] not in {"natural", "ambiguous", "movie"} or STATE["phase"] != "playing" or VALUE["ends"]:
                    return self.reject_pair("Unexpected server lobby transition")
                VALUE["ends"].append(STATE["revision"])
                STATE.update({"phase": "lobby", "playback": "idle", "generation": STATE["generation"] + 1,
                              "revision": STATE["revision"] + 1, "position": 0, "anchor": PAIR["server_time"](), "opened": {},
                              "attached": {}, "readiness": {}, "progress": {}, "media": {}, "command": None, "pending": None})
                events = self.snapshot_events()
            self.emit(events)
            return self.response(204)
        if target.path == "/api/v2/catalog/items/season-shared-1/episodes":
            with LOCK:
                if (self.profile() != "host" or not VALUE["ends"] or STATE["phase"] != "lobby"
                        or self.headers.get("Cache-Control") != "no-cache"):
                    return self.reject_pair("Unverified or early successor inventory read")
                VALUE["catalogReads"].append("season")
                return self.json({"items": [catalog_title(item) for item in [NEXT, SPECIAL, FIRST]]})
        if target.path.startswith("/api/v2/catalog/items/"):
            title = target.path.split("/")[-1]
            if title in {FIRST, NEXT, SPECIAL, MOVIE} and self.profile():
                with LOCK:
                    if title in {NEXT, SPECIAL} and self.profile() == "host" and self.headers.get("Cache-Control") == "no-cache":
                        VALUE["catalogReads"].append(title)
                return self.json(catalog_title(title))
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/api/v2/playback/start":
            body = self.body()
            role = self.profile()
            with LOCK:
                if (not role or STATE["phase"] != "playing" or STATE["roomStarts"] != ["host"] or role in STATE["opened"]
                        or VALUE["selection"].get("file_id") != FILE or body.get("file_id") != FILE
                        or body.get("profile_id") != PROFILES[role] or body.get("allow_alternate_versions") is not False
                        or body.get("installation_id") != "pair-install"):
                    return self.reject_pair("Incorrect fixed-file request or unexpected autoplay")
                session = self.session_id(role)
                STATE["opened"][role] = {"session": session, "fileID": FILE, "profileID": PROFILES[role]}
                STATE["openedEpochs"][session] = STATE["revision"]
                return self.json({"outcome": "playable", "session_id": session, "playback_plan": {
                    "delivery": "server_transcode_hls", "effective_media_file_id": FILE,
                    "stream": {"url": f"/api/v2/playback/transcode/{session}/main.m3u8?st={role}-hls",
                               "container": "mpegts", "protocol": "hls"},
                    "timeline": {"player_start_seconds": 0, "timeline_offset_seconds": 0},
                    "source": {"duration_seconds": DURATION}}}, 201)
        if path.endswith("/playback/start"):
            with LOCK:
                if STATE["roomStarts"]:
                    return self.reject_pair("A successor cannot autoplay")
        return super().do_POST()

    def do_PUT(self):
        path = urlsplit(self.path).path
        if not path.endswith("/staged-selection"):
            return super().do_PUT()
        body = self.body()
        with LOCK:
            count = len(VALUE["stages"])
            first_title = MOVIE if VALUE["mode"] == "movie" else FIRST
            expected = {"content_id": NEXT, "file_id": NEXT_FILE} if count else {"content_id": first_title, "file_id": FILE}
            if (self.profile() != "host" or self.headers.get("X-Room-Token")
                    or path != f'{PREFIX}/rooms/{STATE["room"]}/staged-selection' or body != expected or STATE["phase"] != "lobby"
                    or (count and (count != 1 or VALUE["mode"] != "natural" or not VALUE["ends"]
                                   or "host-playback" not in STATE["released"]
                                   or "season" not in VALUE["catalogReads"] or NEXT not in VALUE["catalogReads"]))):
                return self.reject_pair("Incorrect, early, or unauthorized episode staging")
            VALUE["stages"].append({"room": STATE["room"], "body": body, "revision": STATE["revision"]})
            VALUE["selection"] = body
            STATE["selected"] = True
            STATE["generation"] += 1
            events = self.snapshot_events()
            answer = self.access("host")
        self.emit(events)
        return self.json(answer)

    def room_snapshot(self, room_id, host, connected=False):
        value = super().room_snapshot(room_id, host, connected)
        if (selection := VALUE["selection"]) is not None:
            value.update({"selected_content_id": selection["content_id"], "selected_file_id": selection["file_id"]})
        return value


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="silo-room-end-hls-") as folder:
        media = Path(folder)
        shared = media / "shared"
        shared.mkdir()
        subprocess.run(["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
                        "testsrc2=size=160x90:rate=24", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
                        "-t", str(DURATION), "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
                        "-g", "24", "-sc_threshold", "0", "-c:a", "aac", "-hls_time", "1", "-hls_list_size", "0",
                        "-hls_flags", "independent_segments", "-hls_segment_filename", str(shared / "segment%03d.ts"),
                        str(shared / "main.m3u8")], check=True)
        for profile in PROFILES:
            (media / profile).symlink_to(shared, target_is_directory=True)
        PAIR["PairFixture"].media.__globals__["MEDIA"] = media
        main = BASE["main"]
        main.__globals__["Fixture"] = FinishFixture
        main()
