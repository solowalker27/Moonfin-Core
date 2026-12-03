#!/usr/bin/env python3
"""Serve an allowed Plex original-file download contract over loopback."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


class FixtureHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.headers.get("X-Plex-Token") != "fixture-plex-download":
            self.send_error(401)
            return

        address = urlsplit(self.path)
        if address.path == "/":
            self.json_response({"MediaContainer": {"allowSync": True}})
        elif address.path == "/library/metadata/77":
            self.json_response({"MediaContainer": {"Metadata": [{
                "ratingKey": "77",
                "title": "Plex Download Fixture",
                "type": "movie",
                "Media": [
                    {"id": 1, "Part": [{"key": "/library/parts/1/file.mp4"}]},
                    {"id": 2, "Part": [{"key": "/library/parts/2/file.mp4"}]},
                ],
            }]}})
        elif address.path == "/library/parts/2/file.mp4" and parse_qs(address.query) == {"download": ["1"]}:
            self.send_response(200)
            self.send_header("Content-Type", "video/mp4")
            self.send_header("Content-Length", str(len(self.server.media)))
            self.send_header("Content-Disposition", 'attachment; filename="selected-edition.mp4"')
            self.end_headers()
            self.wfile.write(self.server.media)
        else:
            self.send_error(404)

    def json_response(self, payload):
        data = json.dumps(payload).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--media", type=Path, default=Path(__file__).resolve().parents[1] / "Resources" / "Demo.mp4")
    arguments = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", arguments.port), FixtureHandler) as server:
        server.media = arguments.media.read_bytes()
        print(f"MOONFIN_PLEX_DOWNLOAD_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
