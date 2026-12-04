#!/usr/bin/env python3
"""Serve authorized collection discovery and contents for the native Media Bar tests."""

import argparse
import runpy
from http.server import ThreadingHTTPServer
from pathlib import Path


MODULE = Path(__file__).with_name("run-federated-search-fixture.py")
CatalogFixture = runpy.run_path(str(MODULE))["FixtureHandler"]
COLLECTION_ID = "fixture-collection"
TITLE_ID = "media-source-collection-title"
TITLE = {"Id": TITLE_ID, "Name": "Authorized Collection Premiere", "Type": "Movie",
         "BackdropImageTags": [f"{TITLE_ID}-art"], "PremiereDate": "2024-04-01T00:00:00Z"}


class CollectionFixture(CatalogFixture):
    media_bar_sources = True

    def serve_media_bar_source(self, path, query):
        if path == "/Users/fixture/Items" and query.get("IncludeItemTypes") == ["BoxSet"]:
            if query.get("Recursive") != ["true"] or query.get("SortBy") != ["SortName"]:
                self.send_error(422)
            else:
                items = [{"Id": COLLECTION_ID, "Name": "Fixture Cinema Collection", "Type": "BoxSet"}]
                if query.get("Limit") == ["200"]:
                    items.append({"Id": "ordinary-folder", "Name": "Ordinary Folder", "Type": "Folder"})
                self.page(items)
            return True
        if path == "/Users/fixture/Items" and query.get("EnableImageTypes") == ["Primary,Backdrop,Logo,Banner"]:
            if (query.get("ParentId") != [COLLECTION_ID] or query.get("IncludeItemTypes") != ["Movie,Series"]
                    or query.get("SortBy") != ["PremiereDate"] or query.get("Recursive") != ["true"]
                    or "MaxPremiereDate" not in query):
                self.send_error(422, "The Media Bar must keep the chosen collection as its only title source")
            else:
                self.page([{"Id": "nested", "Name": "Nested Collection", "Type": "BoxSet",
                            "BackdropImageTags": ["nested-art"]},
                           {"Id": "poster-only", "Name": "Poster Only", "Type": "Movie",
                            "PremiereDate": "2024-04-01T00:00:00Z"},
                           TITLE, TITLE])
            return True
        if path == f"/Users/fixture/Items/{TITLE_ID}":
            self.reply(TITLE)
            return True
        return super().serve_media_bar_source(path, query)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), CollectionFixture) as server:
        print(f"MOONFIN_MEDIA_BAR_COLLECTIONS_FIXTURE_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
