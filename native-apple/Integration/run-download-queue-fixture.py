#!/usr/bin/env python3
"""Serve two synthetic titles with a held first download for native queue UI tests."""

import argparse
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from threading import Lock
from time import sleep
from urllib.parse import parse_qs, urlsplit


ROOT = Path(__file__).resolve().parents[1]
SHARED = run_path(ROOT / "Integration/run-native-track-fixture.py")
ITEMS = {"queue-first": "First Queue Fixture", "queue-second": "Second Queue Fixture"}


class QueueFixture(SHARED["Fixture"]):
    def item(self, identifier):
        return {"Id": identifier, "Name": ITEMS[identifier], "Type": "Movie", "RunTimeTicks": 180_000_000,
                "MediaSources": [{"Id": identifier, "Size": len(self.server.movie), "Container": "mp4"}]}

    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/System/Info/Public":
            return self.data({"ServerName": "Download Queue Fixture", "ProductName": "Jellyfin Server"})
        if route.path == "/fixture/requests":
            with self.server.lock:
                return self.data({"starts": list(self.server.starts)})
        if not self.authorized():
            return self.reply(401)
        details = "/Users/viewer/Items/"
        if route.path.startswith(details) and (identifier := route.path[len(details):]) in ITEMS:
            return self.data(self.item(identifier))
        if route.path == "/Users/viewer/Items" and parse_qs(route.query).get("SearchTerm"):
            return self.data({"Items": [self.item(identifier) for identifier in ITEMS], "TotalRecordCount": len(ITEMS)})
        components = route.path.strip("/").split("/")
        if len(components) == 3 and components[0] == "Items" and components[2] == "Download" and components[1] in ITEMS:
            identifier = components[1]
            with self.server.lock:
                self.server.starts.append(identifier)
            try:
                if self.server.paced:
                    return self.serve_progress(identifier)
                if identifier == "queue-first":
                    sleep(180)
                return self.serve_movie()
            except (BrokenPipeError, ConnectionResetError):
                return
        return super().do_GET()

    def serve_progress(self, identifier):
        self.send_response(200)
        self.send_header("Content-Type", "video/mp4")
        if identifier == "queue-first":
            self.send_header("Content-Length", str(len(self.server.movie)))
        self.end_headers()
        if self.command == "HEAD":
            return
        chunk_size = 96 * 1024
        for offset in range(30):
            start = offset * chunk_size
            self.wfile.write(self.server.movie[start:start + chunk_size])
            self.wfile.flush()
            sleep(1)
        sleep(90)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0, help="Reuse the disposable account address when repeating a fixture run")
    parser.add_argument("--progress", action="store_true", help="Send measured partial data and then stall each transfer")
    options = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", options.port), QueueFixture) as server:
        server.movie = (ROOT / "Resources/Demo.mp4").read_bytes()
        server.paced = options.progress
        if server.paced:
            server.movie *= 32
        server.premiere_media = False
        server.premiere_tracks = False
        server.lock = Lock()
        server.starts = []
        print(f"MOONFIN_DOWNLOAD_QUEUE_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
