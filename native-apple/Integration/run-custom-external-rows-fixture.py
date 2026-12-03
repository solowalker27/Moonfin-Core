#!/usr/bin/env python3
"""Serve validated custom external rows for a signed Moonbase profile."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from urllib.parse import parse_qs, urlsplit

TOKEN = "custom-external-rows-fixture"


class Fixture(BaseHTTPRequestHandler):
    def respond(self, payload, status=200):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        if urlsplit(self.path).path != "/Users/AuthenticateByName":
            self.respond({}, 404)
            return
        content = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        if json.loads(content) != {"Username": "viewer", "Pw": ""}:
            self.respond({}, 401)
            return
        self.respond({"User": {"Id": "viewer", "Name": "External Row Profile"}, "AccessToken": TOKEN})

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path
        if path == "/System/Info/Public":
            self.respond({"ServerName": "Custom Row Fixture"})
            return
        if f'Token="{TOKEN}"' not in self.headers.get("Authorization", ""):
            self.respond({}, 401)
            return
        if path == "/Moonfin/Ping":
            self.respond({"installed": True, "settingsSyncEnabled": True, "tmdbAvailable": True,
                          "mdblistAvailable": False, "seerrEnabled": False})
        elif path == "/Moonfin/Settings/Resolved/global":
            self.respond({})
        elif path == "/Moonfin/Seerr/Status":
            self.respond({"enabled": False, "authenticated": False})
        elif path == "/Moonfin/CustomRows/Items":
            query = parse_qs(target.query)
            params = json.loads(query.get("params", ["{}"])[0])
            if query.get("source") != ["tmdb"] or query.get("type") != ["user_list"] or set(params) != {"id"}:
                self.respond({"success": False}, 422)
                return
            movie = {"55": "Original External Film", "56": "Updated External Film"}.get(params["id"])
            self.respond({"success": True, "items": [
                {"name": movie, "type": "Movie", "providerIds": {"Tmdb": params["id"]}}
            ] if movie else []})
        elif path == "/Users/viewer/Items/Latest":
            self.respond([])
        elif path.startswith(("/Items", "/Shows", "/UserItems/Resume", "/Users/viewer/Items", "/Users/viewer/Views")):
            self.respond({"Items": [], "TotalRecordCount": 0})
        else:
            self.respond({}, 404)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_CUSTOM_EXTERNAL_ROWS_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
