#!/usr/bin/env python3
"""Supply one real Latest item and authorized synthetic art for the native Top Shelf."""

from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import parse_qs, urlsplit


TITLE = run_path(Path(__file__).with_name("run-tvos-title-links-fixture.py"))
SHELVES = run_path(Path(__file__).with_name("run-dvr-saved-shelves-fixture.py"))
IDENTIFIER = TITLE["COLD"]
TOKEN = TITLE["TOKEN"]
MOVIE = {**TITLE["item"](IDENTIFIER, "Fixture Top Shelf Movie"), "BackdropImageTags": ["fixture-top-shelf-art"]}
TITLE["TITLES"][IDENTIFIER] = MOVIE
IMAGE = SHELVES["primary_png"]((30, 160, 122))


class TopShelfFixture(TITLE["Fixture"]):
    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == f"/Items/{IDENTIFIER}/Images/Backdrop/0":
            query = parse_qs(url.query)
            image_url = {"tag": ["fixture-top-shelf-art"], "maxWidth": ["1280"], "maxHeight": ["720"]}
            auth = self.headers.get("Authorization", "")
            if query == image_url and auth.startswith("MediaBrowser ") and f'Token="{TOKEN}"' in auth:
                self.track("topShelfArtwork", IDENTIFIER)
            elif query != {"maxWidth": ["1200"], "quality": ["88"], "ApiKey": [TOKEN], "tag": ["fixture-top-shelf-art"]}:
                self.track("invalid", url.path)
                return self.data({}, 401)
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(IMAGE)))
            self.end_headers()
            self.wfile.write(IMAGE)
            return
        if url.path.endswith("/Items/Latest") and f'Token="{TOKEN}"' in self.headers.get("Authorization", ""):
            return self.data([MOVIE])
        if url.path == f"/Users/{TITLE['VIEWER']}/Items/Resume" or url.path == "/UserItems/Resume":
            return self.page([TITLE["TITLES"][TITLE["ANCHOR"]]])
        super().do_GET()


def main():
    with ThreadingHTTPServer(("127.0.0.1", 0), TopShelfFixture) as server:
        server.lock = Lock()
        server.receipt = {key: [] for key in ("links", "details", "invalid", "writes", "topShelfArtwork")}
        print(f"http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
