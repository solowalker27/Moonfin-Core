#!/usr/bin/env python3
"""Serve the authenticated Moonbase chart snapshot and an authorized library match."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import base64
import json
from urllib.parse import parse_qs, urlsplit

TOKEN = "external-charts-fixture-token"


class Fixture(BaseHTTPRequestHandler):
    def respond(self, payload, status=200):
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        if urlsplit(self.path).path != "/Users/AuthenticateByName":
            self.respond({}, 404)
            return
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        if body != {"Username": "viewer", "Pw": ""}:
            self.respond({}, 401)
            return
        self.respond({"User": {"Id": "viewer", "Name": "Chart Profile"}, "AccessToken": TOKEN})

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path
        if path == "/System/Info/Public":
            self.respond({"ServerName": "Native Chart Router"})
            return
        query = parse_qs(target.query)
        if path == "/Items/correct/Images/Primary":
            if query.get("ApiKey") != [TOKEN] or query.get("tag") != ["chart-library-image"]:
                self.respond({}, 401)
                return
            image = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jO9sAAAAASUVORK5CYII=")
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(image)))
            self.end_headers()
            self.wfile.write(image)
            return
        if f'Token="{TOKEN}"' not in self.headers.get("Authorization", ""):
            self.respond({}, 401)
            return

        if path == "/Moonfin/Ping":
            self.respond({"installed": True, "settingsSyncEnabled": True, "tmdbAvailable": True,
                          "mdblistAvailable": False, "discoverChartsSupported": False, "seerrEnabled": False})
        elif path == "/Moonfin/Settings/Resolved/global":
            self.respond({"mdblistApiKey": "server-held-fixture-key"})
        elif path == "/Moonfin/Seerr/Status":
            self.respond({"enabled": False, "authenticated": False})
        elif path == "/Moonfin/CustomRows/Items":
            if set(query) != {"source", "type", "params", "language"} or query["source"] != ["tmdb_chart"] \
                    or query["type"] != ["movie/popular"] or json.loads(query["params"][0]) != {}:
                self.respond({"success": False}, 422)
                return
            self.respond({"success": True, "items": [
                {"name": f"Chart Movie {position}", "type": "Movie", "overview": f"Description {position}",
                 "officialRating": "PG", "providerIds": {"Tmdb": str(500 + position)}}
                for position in range(1, 27)
            ]})
        elif path == "/Users/viewer/Items" and query.get("SearchTerm") == ["Chart Movie 1"]:
            self.respond({"Items": [self.library_item("other", "Chart Movie 1", "999")]})
        elif path == "/Users/viewer/Items" and "StartIndex" in query and query.get("Fields") == ["ProviderIds"]:
            index = query.pop("StartIndex")[0]
            if query != {"Recursive": ["true"], "IncludeItemTypes": ["Movie,Series"], "Fields": ["ProviderIds"],
                         "ImageTypeLimit": ["0"], "EnableTotalRecordCount": ["false"], "Limit": ["1000"]}:
                self.respond({}, 422)
                return
            pages = {
                "0": [self.library_item("other", "Chart Movie 1", "999"),
                      {**self.library_item("series", "Wrong Media Kind", "501"), "Type": "Series"}],
                "2": [self.library_item("stale", "The Removed Copy", "501"),
                      self.library_item("correct", "The Renamed Library Copy", "501")],
                "4": [],
            }
            if index not in pages:
                self.respond({}, 422)
                return
            self.respond({"Items": pages[index], "TotalRecordCount": 0})
        elif path == "/Users/viewer/Items" and "Ids" in query:
            ids = query["Ids"][0].split(",")
            if ids != ["stale", "correct"] or query.get("EnableImageTypes") != ["Primary"]:
                self.respond({}, 422)
                return
            self.respond({"Items": [self.library_item("stale", "A Different Film", "599"), self.correct_item()]})
        elif path == "/Users/viewer/Items/stale":
            self.respond(self.library_item("stale", "A Different Film", "599"))
        elif path == "/Users/viewer/Items/correct":
            self.respond(self.correct_item())
        elif path == "/Users/viewer/Items/Latest":
            self.respond([])
        elif path.startswith(("/Items", "/Shows", "/UserItems/Resume", "/Users/viewer/Items", "/Users/viewer/Views")):
            self.respond({"Items": [], "TotalRecordCount": 0})
        else:
            self.respond({}, 404)

    def correct_item(self):
        return {**self.library_item("correct", "The Renamed Library Copy", "501"),
                "ImageTags": {"Primary": "chart-library-image"}}

    @staticmethod
    def library_item(item_id, title, tmdb):
        return {"Id": item_id, "Name": title, "Type": "Movie", "ProviderIds": {"Tmdb": tmdb}}


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_EXTERNAL_CHARTS_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
