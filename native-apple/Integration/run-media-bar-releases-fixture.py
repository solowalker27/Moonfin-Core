#!/usr/bin/env python3
"""Serve a full season drop and a weekly episode for native Media Bar tests."""

import argparse
from datetime import datetime, timedelta, timezone
import runpy
from http.server import ThreadingHTTPServer
from pathlib import Path


MODULE = Path(__file__).with_name("run-federated-search-fixture.py")
CatalogFixture = runpy.run_path(str(MODULE))["FixtureHandler"]
DROP = "media-source-release-drop"
WEEKLY = "media-source-release-weekly"
DROP_SEASON = "release-drop-season"
NOW = datetime.now(timezone.utc)


def episode(series, season, episode_number, days_ago, *, season_id=None, virtual=False):
    return {"Id": f"{series}-{season}-{episode_number}", "Name": f"Episode {episode_number}", "Type": "Episode",
            "SeriesId": series, "SeasonId": season_id or f"season-{series}-{season}",
            "ParentIndexNumber": season, "IndexNumber": episode_number,
            "LocationType": "Virtual" if virtual else "FileSystem",
            "PremiereDate": (NOW - timedelta(days=days_ago)).isoformat().replace("+00:00", "Z")}


DROP_EPISODES = [episode(DROP, 2, i, 2, season_id=DROP_SEASON) for i in range(1, 5)]
WEEKLY_EPISODES = [episode(WEEKLY, 3, 7, 3), episode(WEEKLY, 3, 6, 10)]
SERIES = {identifier: {"Id": identifier, "Name": name, "Type": "Series", "BackdropImageTags": [f"{identifier}-art"]}
          for identifier, name in ((DROP, "Fixture Season Drop"), (WEEKLY, "Fixture Weekly Series"))}


class ReleaseFixture(CatalogFixture):
    media_bar_sources = True

    def serve_media_bar_source(self, path, query):
        if path == "/Users/fixture/Views":
            self.page([{"Id": "shows", "Name": "Recent Television", "Type": "CollectionFolder", "CollectionType": "tvshows"}])
        elif path == "/Users/fixture/Items" and "Ids" in query:
            ids = query["Ids"][0].split(",")
            if set(ids) != set(SERIES):
                self.send_error(422, "Only real released episodes should contribute series IDs")
            else:
                self.page(list(SERIES.values()))
        elif path == "/Users/fixture/Items" and query.get("IncludeItemTypes") == ["Episode"] and "ParentId" in query:
            parent = query["ParentId"][0]
            if parent == "shows" and query.get("Limit") == ["300"] and "MinPremiereDate" in query:
                self.page(DROP_EPISODES + WEEKLY_EPISODES + [
                    episode("virtual-series", 1, 1, 1, virtual=True),
                    episode("future-series", 1, 1, -3)
                ])
            elif parent == DROP and query.get("Limit") == ["100"] and "MinPremiereDate" in query:
                self.page(DROP_EPISODES + [episode("foreign", 5, 20, 1)])
            elif parent == WEEKLY and query.get("Limit") == ["100"] and "MinPremiereDate" in query:
                self.page(WEEKLY_EPISODES + [episode("foreign", 8, 10, 1)])
            elif parent == DROP_SEASON and query.get("Limit") == ["200"] and "MinPremiereDate" not in query:
                self.page(DROP_EPISODES + [episode(DROP, 2, 5, -3, season_id=DROP_SEASON, virtual=True)])
            else:
                self.send_error(422, "Unexpected recent episode or full season query")
        elif path.startswith("/Users/fixture/Items/") and path.removeprefix("/Users/fixture/Items/") in SERIES:
            self.reply(SERIES[path.removeprefix("/Users/fixture/Items/")])
        else:
            return super().serve_media_bar_source(path, query)
        return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), ReleaseFixture) as server:
        print(f"MOONFIN_MEDIA_BAR_RELEASES_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
