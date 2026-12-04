#!/usr/bin/env python3
"""Serve authenticated, per-profile MDBList movie and series scores for native Home."""

import argparse
import json
import runpy
from http.server import ThreadingHTTPServer
from pathlib import Path

MODULE = Path(__file__).with_name("run-media-bar-ratings-fixture.py")
fixture = runpy.run_path(str(MODULE))
RatingsFixture = fixture["RatingsFixture"]
MOVIE = dict(fixture["TITLE"], ProviderIds={"Tmdb": "703"})
SERIES_ID = "media-source-ratings-series"
SERIES = {"Id": SERIES_ID, "Name": "Fixture Ratings Unavailable", "Type": "Series",
          "CommunityRating": 6.2, "CriticRating": 80, "BackdropImageTags": [f"{SERIES_ID}-art"],
          "ProviderIds": {"Tmdb": "703"}}
INVALID = dict(fixture["INVALID"], ProviderIds={"Imdb": "tt0000703"})


class MDBListFixture(RatingsFixture):
    published = False

    def do_POST(self):
        if self.path != "/scope/Moonfin/Settings/Profile/mobile":
            return super().do_POST()
        if 'Token="scope-fixture-token"' not in self.headers.get("Authorization", ""):
            return self.send_error(401)
        try:
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        except (ValueError, TypeError):
            return self.send_error(400)
        expected = {"profile": {"mediaBarMdblistRatingSources":
                                ["imdb", "stars", "tmdb", "tomatoes", "metacritic", "letterboxd"]},
                    "clientId": "moonfin-native-apple"}
        if body != expected:
            return self.send_error(422)
        type(self).published = True
        self.reply({"success": True})

    def serve_media_bar_source(self, path, query):
        if path == "/Users/fixture/Items/Latest":
            self.page([MOVIE, SERIES, INVALID] if "ParentId" not in query else [])
        elif path == f"/Users/fixture/Items/{MOVIE['Id']}":
            self.reply(MOVIE)
        elif path == "/Moonfin/MdbList/Ratings":
            if 'Token="scope-fixture-token"' not in self.headers.get("Authorization", ""):
                self.send_error(401)
            elif query == {"tmdbId": ["703"], "type": ["movie"], "profile": ["mobile"]}:
                ratings = [{"source": "imdb", "value": 8.6, "score": 86},
                           {"source": "tomatoes", "value": 74}, {"source": "trakt", "value": 85}]
                if self.published:
                    ratings.append({"source": "letterboxd", "value": 4.1})
                self.reply({"success": True, "ratings": ratings})
            elif query == {"tmdbId": ["703"], "type": ["show"], "profile": ["mobile"]}:
                self.reply({"success": False, "error": "No ratings for this title", "ratings": []})
            else:
                self.send_error(422)
        else:
            return super().serve_media_bar_source(path, query)
        return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), MDBListFixture) as server:
        print(f"MOONFIN_MEDIA_BAR_MDBLIST_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
