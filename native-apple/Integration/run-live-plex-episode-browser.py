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
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import Request, urlopen

IMAGE = "sha256:a19e49b18432058b13fef630ae2d42357da3b82f03db692246c236323c35cd95"
TITLE = "Moonfin Plex Episode Fixture"
TEST_TOKEN = "stock-plex-synthetic-viewer"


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
        self.forward()

    def do_HEAD(self):
        self.forward()

    def forward(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if not (route.path == "/:/timeline" or route.path.startswith(("/library/sections", "/library/metadata/", "/library/parts/"))):
            self.send_error(404)
            return
        token = self.headers.get("X-Plex-Token") or query.get("X-Plex-Token", [None])[0]
        device = self.headers.get("X-Plex-Client-Identifier") or query.get("X-Plex-Client-Identifier", [None])[0]
        if token != TEST_TOKEN or device != "plex-episode-browser":
            self.send_error(401)
            return
        query.pop("X-Plex-Token", None)
        forwarded = self.server.upstream + route.path + "?" + urlencode(query, doseq=True)
        headers = {"X-Plex-Client-Identifier": device, "X-Plex-Product": "Moonfin", "Accept": "*/*" if "/parts/" in route.path else "application/json"}
        if range_header := self.headers.get("Range"):
            headers["Range"] = range_header
        transfer = Request(forwarded, method=self.command, headers=headers)
        try:
            response = urlopen(transfer, timeout=15)
        except HTTPError as error:
            response = error
        with contextlib.closing(response):
            body = response.read() if self.command != "HEAD" else b""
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


def main():
    def stop(signum, _):
        raise SystemExit(signum)

    signal.signal(signal.SIGTERM, stop)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--image", default=IMAGE, help="Locally available stock Plex Media Server image.")
    args = parser.parse_args()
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
            command("ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", f"color=c={color}:s=320x180:r=12",
                    "-f", "lavfi", "-i", f"sine=frequency={430 + season * 110}:sample_rate=44100",
                    "-t", "120", "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "aac",
                    "-movflags", "+faststart", str(folder / f"{TITLE} - s{season:02d}e01.mp4"))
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
            with ThreadingHTTPServer(("127.0.0.1", args.port), AuthenticatedLoopback) as proxy:
                proxy.upstream = f"http://{host}"
                print(f"MOONFIN_STOCK_PLEX_EPISODE_BROWSER_URL=http://127.0.0.1:{proxy.server_port}", flush=True)
                proxy.serve_forever()
        finally:
            if container:
                command("docker", "stop", container)
            command("docker", "network", "rm", network)


if __name__ == "__main__":
    main()
