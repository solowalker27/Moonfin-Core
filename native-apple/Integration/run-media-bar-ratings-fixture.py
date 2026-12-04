#!/usr/bin/env python3
"""Serve valid and out-of-scale media-server scores on the native Media Bar."""

import argparse
import runpy
from http.server import ThreadingHTTPServer
from pathlib import Path


MODULE = Path(__file__).with_name("run-federated-search-fixture.py")
CatalogFixture = runpy.run_path(str(MODULE))["FixtureHandler"]
VALID_ID = "media-source-rated"
INVALID_ID = "media-source-invalid-rating"
TITLE = {"Id": VALID_ID, "Name": "Fixture Rated Movie", "Type": "Movie", "CommunityRating": 7.8,
         "CriticRating": "91", "BackdropImageTags": [f"{VALID_ID}-art"], "ProductionYear": 2025}
INVALID = {"Id": INVALID_ID, "Name": "Fixture Invalid Rating", "Type": "Movie", "CommunityRating": 10.5,
           "CriticRating": 112, "BackdropImageTags": [f"{INVALID_ID}-art"]}


class RatingsFixture(CatalogFixture):
    media_bar_sources = True

    def serve_media_bar_source(self, path, query):
        if path == "/Users/fixture/Items/Latest":
            self.page([TITLE, INVALID] if "ParentId" not in query else [])
        elif path == f"/Users/fixture/Items/{VALID_ID}":
            self.reply(TITLE)
        elif path == f"/Users/fixture/Items/{INVALID_ID}":
            self.reply(INVALID)
        else:
            return super().serve_media_bar_source(path, query)
        return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), RatingsFixture) as server:
        print(f"MOONFIN_MEDIA_BAR_RATINGS_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
