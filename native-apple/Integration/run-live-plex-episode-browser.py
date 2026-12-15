"""Start a disposable stock Plex server with generated TV episodes and a scoped test credential."""

import argparse
import contextlib
import json
import re
import signal
import subprocess
import tempfile
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Lock
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import Request, urlopen

IMAGE = "sha256:a19e49b18432058b13fef630ae2d42357da3b82f03db692246c236323c35cd95"
TITLE = "Moonfin Plex Episode Fixture"
TEST_TOKEN = "stock-plex-synthetic-viewer"
EPISODE_CUES = {1: "Default caption from the original episode", 2: "Default caption from the picked episode"}


def command(*arguments):
    return subprocess.check_output(arguments, stderr=subprocess.PIPE, text=True).strip()


def timeline_seed(upstream, episode):
    parameters = {"ratingKey": episode, "key": f"/library/metadata/{episode}", "duration": "120000",
                  "identifier": "com.plexapp.plugins.library", "X-Plex-Session-Identifier": "episode-fixture-seed"}
    for state, position in [("playing", "64000"), ("playing", "65000"), ("stopped", "65000")]:
        upstream("/:/timeline?" + urlencode({**parameters, "state": state, "time": position}))
        time.sleep(0.4)


class AuthenticatedLoopback(BaseHTTPRequestHandler):
    def do_GET(self):
        if urlsplit(self.path).path == "/fixture/episode-audio" and self.server.episode_tracks:
            with self.server.lock:
                body = json.dumps({**self.server.episode_tracks, "events": self.server.events}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self.forward()

    def do_HEAD(self):
        self.forward()

    def do_PUT(self):
        route = urlsplit(self.path)
        if self.server.episode_tracks and re.fullmatch(r"/library/parts/\d+", route.path):
            query = parse_qs(route.query)
            if self.is_fixture_viewer(query):
                self.record("preference-write", route.path.rsplit("/", 1)[-1])
        self.send_error(405)

    def is_fixture_viewer(self, query):
        token = self.headers.get("X-Plex-Token") or query.get("X-Plex-Token", [None])[0]
        device = self.headers.get("X-Plex-Client-Identifier") or query.get("X-Plex-Client-Identifier", [None])[0]
        return token == TEST_TOKEN and device == "plex-episode-browser"

    def record(self, event, item, session=None, time=None):
        with self.server.lock:
            self.server.events.append({"event": event, "item": item, "session": session, "time": time})

    def forward(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        is_caption = any(episode.get("caption") == route.path
                         for episode in (self.server.episode_tracks or {}).get("episodes", []))
        if not (route.path == "/:/timeline" or route.path.startswith(("/library/sections", "/library/metadata/", "/library/parts/"))
                or (is_caption and self.server.episode_tracks)):
            self.send_error(404)
            return
        device = self.headers.get("X-Plex-Client-Identifier") or query.get("X-Plex-Client-Identifier", [None])[0]
        if not self.is_fixture_viewer(query):
            self.send_error(401)
            return
        if is_caption and self.command == "GET":
            self.record("caption", route.path)
        query.pop("X-Plex-Token", None)
        forwarded = self.server.upstream + route.path + "?" + urlencode(query, doseq=True)
        media_request = "/parts/" in route.path or is_caption
        headers = {"X-Plex-Client-Identifier": device, "X-Plex-Product": "Moonfin", "Accept": "*/*" if media_request else "application/json"}
        if range_header := self.headers.get("Range"):
            headers["Range"] = range_header
        transfer = Request(forwarded, method=self.command, headers=headers)
        try:
            response = urlopen(transfer, timeout=15)
        except HTTPError as error:
            response = error
        with contextlib.closing(response):
            body = response.read() if self.command != "HEAD" else b""
            if self.server.episode_tracks and response.code < 300 and self.command == "GET":
                if route.path == "/:/timeline":
                    self.record(query.get("state", ["unknown"])[0], query.get("ratingKey", [""])[0],
                                query.get("X-Plex-Session-Identifier", [None])[0], query.get("time", [None])[0])
                elif match := re.match(r"/library/parts/(\d+)(?:/|$)", route.path):
                    self.record("part", match[1])
            self.send_response(response.code)
            for field in ("Content-Type", "Content-Length", "Content-Range", "Accept-Ranges"):
                if response.headers.get(field):
                    self.send_header(field, response.headers[field])
            self.end_headers()
            if self.command != "HEAD":
                try:
                    self.wfile.write(body)
                except (ConnectionResetError, BrokenPipeError):
                    pass


def create_episode_audio(output, color, tracks):
    arguments = ["ffmpeg", "-nostdin", "-v", "error", "-filter_threads", "1",
                 "-f", "lavfi", "-i", f"color=c={color}:s=320x180:r=12"]
    for _, frequency in tracks:
        arguments.extend(("-f", "lavfi", "-i", f"sine=frequency={frequency}:sample_rate=44100"))
    arguments.extend(("-map", "0:v", "-t", "120", "-c:v", "libx264", "-threads", "1",
                      "-preset", "ultrafast", "-c:a", "aac", "-movflags", "+faststart"))
    for index, (language, _) in enumerate(tracks):
        arguments.extend(("-map", f"{index + 1}:a", f"-metadata:s:a:{index}", f"language={language}",
                          f"-disposition:a:{index}", "default" if index == 0 else "0"))
    command(*arguments, str(output))


def select_fixture_caption(upstream, episode, part):
    def streams(current):
        return [row for row in current.get("Stream", []) if row.get("streamType") == 3
                and re.fullmatch(r"/library/streams/\d+(?:\.srt)?", row.get("key") or "")
                and row.get("codec") == "srt"]

    def read_part():
        detail = json.loads(upstream(f"/library/metadata/{episode}"))["MediaContainer"]["Metadata"][0]
        return detail["Media"][0]["Part"][0]

    for _ in range(18):
        captions = streams(part)
        if len(captions) == 1:
            break
        time.sleep(0.4)
        part = read_part()
    else:
        raise RuntimeError("Plex did not index one external synthetic SRT on the exact fixture file.")
    caption = captions[0]
    query = urlencode({"subtitleStreamID": caption["id"], "allParts": "0"})
    upstream(f"/library/parts/{part['id']}?{query}", "PUT")
    fresh = read_part()
    accepted = [row for row in streams(fresh) if row.get("selected") is True or row.get("selected") == 1]
    if fresh["id"] != part["id"] or len(accepted) != 1 or accepted[0]["id"] != caption["id"]:
        raise RuntimeError("Plex did not confirm the synthetic file's default subtitle.")
    return caption["key"]


def main():
    def stop(signum, _):
        raise SystemExit(signum)

    signal.signal(signal.SIGTERM, stop)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--image", default=IMAGE, help="Locally available stock Plex Media Server image.")
    tracks = parser.add_mutually_exclusive_group()
    tracks.add_argument("--carry-audio", action="store_true", help="Generate reordered languages and distinct audio tones.")
    tracks.add_argument("--ambiguous-audio", action="store_true", help="Give the destination two indistinguishably named Japanese choices.")
    tracks.add_argument("--subtitle-off", action="store_true", help="Seed an approved SRT default on both stock episodes.")
    args = parser.parse_args()
    uses_episode_tracks = args.carry_audio or args.ambiguous_audio or args.subtitle_off
    with tempfile.TemporaryDirectory(prefix="moonfin-plex-episode-stock-") as temp:
        root = Path(temp)
        config = root / "config"
        support = config / "Library" / "Application Support" / "Plex Media Server"
        support.mkdir(parents=True)
        (support / "Preferences.xml").write_text(
            '<?xml version="1.0" encoding="utf-8"?><Preferences AcceptedEULA="1" FriendlyName="Moonfin Episode Fixtures" '
            'allowedNetworks="127.0.0.0/255.0.0.0,172.16.0.0/255.240.0.0,192.168.0.0/255.255.0.0" />'
        )
        shows = root / "shows"
        for season, color in [(1, "teal"), (2, "navy")]:
            folder = shows / TITLE / f"Season {season:02d}"
            folder.mkdir(parents=True)
            output = folder / f"{TITLE} - s{season:02d}e01.mp4"
            if uses_episode_tracks:
                tracks = [("eng", 440), ("jpn", 660)] if season == 1 else [("eng", 490), ("fra", 550), ("jpn", 990)]
                if args.ambiguous_audio and season == 2:
                    tracks.append(("jpn", 1100))
                create_episode_audio(output, color, tracks)
                if args.subtitle_off:
                    output.with_suffix(".en.srt").write_text(f"1\n00:00:00,100 --> 00:01:58,000\n{EPISODE_CUES[season]}\n")
            else:
                command("ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", f"color=c={color}:s=320x180:r=12",
                        "-f", "lavfi", "-i", f"sine=frequency={430 + season * 110}:sample_rate=44100",
                        "-t", "120", "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "aac",
                        "-movflags", "+faststart", str(output))
        container = None
        network = command("docker", "network", "create", f"moonfin-plex-episodes-{uuid.uuid4().hex[:8]}")
        try:
            container = command("docker", "run", "--detach", "--rm", "--pull", "never", "--network", network,
                                "--publish", "127.0.0.1::32400",
                                "--mount", f"type=bind,source={config},target=/config",
                                "--mount", f"type=bind,source={shows},target=/shows,readonly", args.image)

            def upstream(path, method="GET"):
                return command("docker", "exec", container, "curl", "-fsS", "--max-time", "15", "-X", method,
                               "-H", "Accept: application/json", "-H", "X-Plex-Client-Identifier: plex-episode-browser",
                               f"http://127.0.0.1:32400{path}")

            for _ in range(50):
                try:
                    upstream("/library/sections")
                    break
                except subprocess.CalledProcessError:
                    time.sleep(1)
            else:
                raise RuntimeError("The disposable Plex Media Server did not become ready.")
            query = urlencode({"name": TITLE, "type": "show", "agent": "tv.plex.agents.series",
                               "scanner": "Plex TV Series", "language": "en-US", "location": "/shows"})
            upstream("/library/sections?" + query, "POST")
            listing = json.loads(upstream("/library/sections"))["MediaContainer"]
            section = next(value["key"] for value in listing["Directory"] if value["title"] == TITLE)
            upstream(f"/library/sections/{section}/refresh")
            for _ in range(70):
                library = json.loads(upstream(f"/library/sections/{section}/all"))["MediaContainer"]
                entries = library.get("Metadata", [])
                if entries:
                    series = entries[0]["ratingKey"]
                    children = json.loads(upstream(f"/library/metadata/{series}/children"))["MediaContainer"].get("Metadata", [])
                    if len(children) == 2:
                        second = next(row["ratingKey"] for row in children if row["index"] == 2)
                        episodes = json.loads(upstream(f"/library/metadata/{second}/children"))["MediaContainer"].get("Metadata", [])
                        if episodes:
                            timeline_seed(upstream, episodes[0]["ratingKey"])
                            break
                time.sleep(1)
            else:
                raise RuntimeError("Plex did not index both generated seasons.")
            host = command("docker", "port", container, "32400/tcp")
            if not re.fullmatch(r"127\.0\.0\.1:\d+", host):
                raise RuntimeError("Plex did not publish its disposable port to loopback.")
            episode_tracks = None
            if uses_episode_tracks:
                records = []
                for season in sorted(children, key=lambda row: row["index"]):
                    season_id = season["ratingKey"]
                    index = json.loads(upstream(f"/library/metadata/{season_id}/children"))["MediaContainer"]
                    episode = index["Metadata"][0]["ratingKey"]
                    detail = json.loads(upstream(f"/library/metadata/{episode}"))["MediaContainer"]["Metadata"][0]
                    part = detail["Media"][0]["Part"][0]
                    record = {"id": str(episode), "season": str(season_id), "part": str(part["id"])}
                    if args.subtitle_off:
                        record["caption"] = select_fixture_caption(upstream, episode, part)
                        record["cue"] = EPISODE_CUES[season["index"]]
                    records.append(record)
                episode_tracks = {"library": str(section), "series": str(series), "episodes": records}
            with ThreadingHTTPServer(("127.0.0.1", args.port), AuthenticatedLoopback) as proxy:
                proxy.lock = Lock()
                proxy.events = []
                proxy.episode_tracks = episode_tracks
                proxy.upstream = f"http://{host}"
                print(f"MOONFIN_STOCK_PLEX_EPISODE_BROWSER_URL=http://127.0.0.1:{proxy.server_port}", flush=True)
                proxy.serve_forever()
        finally:
            if container:
                command("docker", "stop", container)
            command("docker", "network", "rm", network)


if __name__ == "__main__":
    main()
