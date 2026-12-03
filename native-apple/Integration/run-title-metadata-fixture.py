#!/usr/bin/env python3
"""Serve metadata editing against a loopback Jellyfin-compatible catalog."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from threading import Lock
from urllib.parse import parse_qs, urlsplit


class MetadataFixture(BaseHTTPRequestHandler):
    lock = Lock()
    artwork = [{"ImageType": "Backdrop", "ImageIndex": 0, "ImageTag": "fixture", "Width": 1280, "Height": 720}]
    item = {
        "Id": "metadata-movie", "Name": "Alien", "Type": "Movie",
        "Overview": "Original overview.", "ProductionYear": 1979,
        "SortName": "alien", "ProviderIds": {"Imdb": "tt0078748", "PluginX": "kept"},
        "ImageTags": {"Primary": "unused"}, "UserData": {"Played": False},
    }

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/concurrent-edit":
            with self.lock:
                self.item["Overview"] = "Another administrator updated this overview."
            self.reply({})
        elif target.path == "/System/Info/Public":
            self.reply({"ServerName": "Title Metadata Fixture"})
        elif not self.authorized():
            self.send_error(401)
        elif target.path == "/Users/Me":
            self.reply({"Id": "editor", "Name": "Fixture Editor", "Policy": {"IsAdministrator": True}})
        elif target.path == "/Items/metadata-movie/MetadataEditor":
            self.reply({"ExternalIdInfos": [{"Key": "Imdb", "Name": "IMDb"}]})
        elif target.path == "/Items/metadata-movie/Images":
            with self.lock:
                self.reply(self.artwork)
        elif target.path == "/Users/editor/Items/metadata-movie":
            with self.lock:
                self.reply(self.item)
        elif target.path == "/Users/editor/Items" and "SearchTerm" in parse_qs(target.query):
            term = parse_qs(target.query)["SearchTerm"][0].casefold()
            with self.lock:
                self.page([self.item] if term in self.item["Name"].casefold() else [])
        elif target.path == "/Moonfin/Ping":
            self.send_error(404)
        else:
            self.page([])

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        payload = json.loads(self.rfile.read(length) or b"{}")
        if self.path == "/Users/AuthenticateByName" and payload.get("Username") == "editor" and payload.get("Pw") in ("", "fixture-password"):
            self.reply({"AccessToken": "metadata-fixture-token", "User": {"Id": "editor", "Name": "Fixture Editor"}})
        elif not self.authorized():
            self.send_error(401)
        elif self.path == "/Items/metadata-movie":
            with self.lock:
                if (payload.get("Name") != "Alien Restored" or payload.get("Overview") != self.item["Overview"]
                        or payload.get("ProviderIds") != self.item["ProviderIds"]
                        or any(key in payload for key in ("UserData", "ImageTags", "SortName"))):
                    self.send_error(422, "Metadata body did not preserve the server-owned values")
                    return
                self.item.update(payload)
            self.send_response(204)
            self.end_headers()
        else:
            self.send_error(404)

    def do_DELETE(self):
        target = urlsplit(self.path)
        if not self.authorized():
            self.send_error(401)
        elif target.path == "/Items/metadata-movie/Images/Backdrop" and parse_qs(target.query) == {"ImageIndex": ["0"]}:
            with self.lock:
                self.artwork.clear()
            self.send_response(204)
            self.end_headers()
        else:
            self.send_error(404)

    def authorized(self):
        return 'Token="metadata-fixture-token"' in self.headers.get("Authorization", "")

    def page(self, items):
        self.reply({"Items": items, "TotalRecordCount": len(items)})

    def reply(self, value):
        data = json.dumps(value).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), MetadataFixture) as server:
        print(f"MOONFIN_METADATA_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
