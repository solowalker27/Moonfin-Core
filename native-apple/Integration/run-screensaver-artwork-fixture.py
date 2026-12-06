#!/usr/bin/env python3
"""Serve an authenticated library selection and its screensaver backdrop."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from struct import pack
from urllib.parse import parse_qs, urlsplit
from zlib import compress, crc32


def png_chunk(kind, payload):
    return pack(">I", len(payload)) + kind + payload + pack(">I", crc32(kind + payload))


IMAGE = (b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0))
         + png_chunk(b"IDAT", compress(b"\x00\x30\x4a\xa0")) + png_chunk(b"IEND", b""))
LIBRARY = {"Id": "family-source", "Name": "Family Library", "Type": "CollectionFolder", "CollectionType": "movies"}
SLIDE = {"Id": "selected-backdrop", "Name": "Family Feature", "Type": "Movie", "OfficialRating": "PG",
         "BackdropImageTags": ["family-slide"]}
RESTRICTED = {"Id": "restricted-backdrop", "Name": "Mature Feature", "Type": "Movie", "OfficialRating": "TV-MA",
              "BackdropImageTags": ["mature-slide"]}
PRESENTATION = {
    "branded": {"Id": "branded-title", "Name": "The Branded Harbor", "Type": "Movie", "OfficialRating": "PG",
                "ParentBackdropItemId": "backdrop-owner", "ParentBackdropImageTags": ["inherited"],
                "ImageTags": {"Logo": "branded-logo"}},
    "name-only": {"Id": "name-only-title", "Name": "The Quiet Island", "Type": "Movie", "OfficialRating": "PG",
                  "BackdropImageTags": ["island"]},
    "missing-logo": {"Id": "missing-logo-title", "Name": "The Open Ocean", "Type": "Movie", "OfficialRating": "PG",
                     "BackdropImageTags": ["ocean"], "ImageTags": {"Logo": "deleted-logo"}},
}


class Fixture(BaseHTTPRequestHandler):
    def reply(self, status, value=None, data=None):
        payload = json.dumps(value).encode() if data is None else data
        self.send_response(status)
        self.send_header("Content-Type", "application/json" if data is None else "image/png")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_POST(self):
        content = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        if self.path == "/Users/AuthenticateByName" and content and json.loads(content) == {"Username": "viewer", "Pw": ""}:
            self.reply(200, {"User": {"Id": "viewer", "Name": "Viewer"}, "AccessToken": "screensaver-token"})
        elif self.path == "/fixture/presentation" and (mode := json.loads(content)) in {*PRESENTATION, "default"}:
            self.server.presentation = PRESENTATION.get(mode)
            self.reply(200, True)
        else:
            self.reply(404)

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path
        query = parse_qs(target.query)
        if path == "/System/Info/Public":
            self.reply(200, {"ServerName": "Artwork Fixture"})
        elif path == "/fixture/receipt":
            self.reply(200, {"parent": self.server.parent, "images": self.server.images,
                             "maximumAge": self.server.maximum_age, "requiresRating": self.server.require_rating,
                             "restrictedImages": self.server.restricted_images,
                             "inheritedBackdrops": self.server.inherited_backdrops, "logos": self.server.logos})
        elif path == "/Items/selected-backdrop/Images/Backdrop/0" and query.get("ApiKey") == ["screensaver-token"]:
            self.server.images += 1
            self.reply(200, data=IMAGE)
        elif path == "/Items/restricted-backdrop/Images/Backdrop/0" and query.get("ApiKey") == ["screensaver-token"]:
            self.server.restricted_images += 1
            self.reply(200, data=IMAGE)
        elif path == "/Items/backdrop-owner/Images/Backdrop/0" and query.get("ApiKey") == ["screensaver-token"]:
            self.server.inherited_backdrops += 1
            self.reply(200, data=IMAGE)
        elif path in ("/Items/name-only-title/Images/Backdrop/0", "/Items/missing-logo-title/Images/Backdrop/0") and query.get("ApiKey") == ["screensaver-token"]:
            self.reply(200, data=IMAGE)
        elif path in ("/Items/branded-title/Images/Logo", "/Items/missing-logo-title/Images/Logo") and query.get("ApiKey") == ["screensaver-token"]:
            item_id = path.split("/")[2]
            self.server.logos[item_id] = self.server.logos.get(item_id, 0) + 1
            if item_id == "branded-title":
                self.reply(200, data=IMAGE)
            else:
                self.reply(404)
        elif 'Token="screensaver-token"' not in self.headers.get("Authorization", ""):
            self.reply(401)
        elif path == "/Users/viewer/Views":
            self.reply(200, {"Items": [LIBRARY], "TotalRecordCount": 1})
        elif path == "/Users/viewer/Items" and query.get("SortBy") == ["Random"]:
            self.server.parent = query.get("ParentId", [None])[0]
            self.server.maximum_age = query.get("MaxOfficialRating", [None])[0]
            self.server.require_rating = query.get("HasParentalRating", [None])[0] == "true"
            if self.server.presentation is not None:
                slides = [self.server.presentation]
            elif self.server.parent == LIBRARY["Id"] or self.server.maximum_age == "12":
                slides = [SLIDE]
            else:
                slides = [RESTRICTED]
            self.reply(200, {"Items": slides})
        elif path.endswith("/Latest"):
            self.reply(200, [])
        elif path.startswith(("/Users/", "/Shows/", "/UserItems/")):
            self.reply(200, {"Items": [], "TotalRecordCount": 0})
        else:
            self.reply(404)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.parent = None
        server.images = 0
        server.maximum_age = None
        server.require_rating = False
        server.restricted_images = 0
        server.presentation = None
        server.inherited_backdrops = 0
        server.logos = {}
        print(f"MOONFIN_SCREENSAVER_ARTWORK_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
