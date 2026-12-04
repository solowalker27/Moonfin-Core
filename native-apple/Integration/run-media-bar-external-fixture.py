#!/usr/bin/env python3
"""Serve approved Moonbase charts and both owned and outside Media Bar titles."""

import argparse
import runpy
from http.server import ThreadingHTTPServer
from pathlib import Path


MODULE = Path(__file__).with_name("run-federated-search-fixture.py")
CatalogFixture = runpy.run_path(str(MODULE))["FixtureHandler"]
OWNED_ID = "media-source-owned-external"
OWNED = {"Id": OWNED_ID, "Name": "Owned External Premiere", "Type": "Movie",
         "ProviderIds": {"Tmdb": "11"}, "BackdropImageTags": [f"{OWNED_ID}-art"], "Overview": "Exact owned library title"}


class ExternalFixture(CatalogFixture):
    media_bar_sources = True

    def do_GET(self):
        if self.path == "/external-backdrop.png":
            if self.headers.get("Authorization") is not None:
                self.send_error(422, "Public artwork must not receive media-server authorization")
                return
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(self.genre_png)))
            self.end_headers()
            self.wfile.write(self.genre_png)
            return
        return super().do_GET()

    def serve_media_bar_source(self, path, query):
        art = f"http://127.0.0.1:{self.server.server_port}/external-backdrop.png"
        if path == "/Moonfin/Ping":
            self.reply({"installed": True, "settingsSyncEnabled": True, "tmdbAvailable": True, "mdblistAvailable": False})
        elif path == "/Moonfin/CustomRows/Items":
            if query.get("source") != ["tmdb_chart"] or query.get("type") != ["movie/popular"] or query.get("params") != ["{}"]:
                self.send_error(422)
            else:
                self.reply({"success": True, "items": [
                    {"name": "Mapped Chart Entry", "type": "Movie", "providerIds": {"tmdb": 11},
                     "localItemId": OWNED_ID, "backdropUrl": art},
                    {"name": "Outside External Premiere", "type": "Movie", "providerIds": {"tmdb": 12},
                     "overview": "Exact outside chart details"},
                    {"name": "Poster Without Backdrop", "type": "Movie", "providerIds": {"tmdb": 13}, "posterUrl": art},
                ]})
        elif path == "/Moonfin/Tmdb/Details":
            if query == {"type": ["movie"], "tmdbId": ["12"]}:
                self.reply({"backdropPath": art})
            elif query in ({"type": ["movie"], "tmdbId": ["11"]}, {"type": ["movie"], "tmdbId": ["13"]}):
                self.reply({"backdropPath": None})
            else:
                self.send_error(422)
        elif path == f"/Users/fixture/Items/{OWNED_ID}":
            self.reply(OWNED)
        elif path == "/Users/fixture/Items" and "SearchTerm" in query:
            self.page([])
        else:
            return super().serve_media_bar_source(path, query)
        return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), ExternalFixture) as server:
        print(f"MOONFIN_MEDIA_BAR_EXTERNAL_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
