#!/usr/bin/env python3
"""Serve the authorized genres and ordered titles used by the native Media Bar tests."""

import argparse
import runpy
from http.server import ThreadingHTTPServer
from pathlib import Path


MODULE = Path(__file__).with_name("run-federated-search-fixture.py")
CatalogFixture = runpy.run_path(str(MODULE))["FixtureHandler"]
TITLES = {
    f"media-source-filter-{index}": {
        "Id": f"media-source-filter-{index}", "Name": f"Filter Fixture Film {index}", "Type": "Movie",
        "BackdropImageTags": [f"media-source-filter-{index}-art"], "PremiereDate": f"2024-04-{10 - index:02}T00:00:00Z",
        "Genres": ["Horror" if index in (1, 4) else "Drama"]
    }
    for index in range(1, 10)
}


class FilterFixture(CatalogFixture):
    media_bar_sources = True

    def serve_media_bar_source(self, path, query):
        if path == "/Genres":
            if (query.get("UserId") != ["fixture"] or query.get("IncludeItemTypes") != ["Movie,Series"]
                    or query.get("SortBy") != ["SortName"]):
                self.send_error(422)
            else:
                self.page([{"Id": "drama-id", "Name": "Drama"}, {"Id": "horror-id", "Name": "Horror"}])
            return True
        if path == "/Users/fixture/Items" and query.get("EnableImageTypes") == ["Primary,Backdrop,Logo,Banner"]:
            if (query.get("ParentId") != ["primary"] or query.get("IncludeItemTypes") != ["Movie"]
                    or query.get("SortBy") != ["PremiereDate"] or query.get("Limit") != ["40"]):
                self.send_error(422, "The filtered Media Bar must keep the selected source and its candidate pool")
            else:
                self.page(list(TITLES.values()))
            return True
        if path.startswith("/Users/fixture/Items/"):
            title = TITLES.get(path.removeprefix("/Users/fixture/Items/"))
            if title:
                self.reply(title)
                return True
        return super().serve_media_bar_source(path, query)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), FilterFixture) as server:
        print(f"MOONFIN_MEDIA_BAR_FILTERS_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
