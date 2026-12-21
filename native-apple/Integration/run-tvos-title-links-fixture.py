#!/usr/bin/env python3
"""Exercise OS-delivered title links on a dedicated Moonfin Apple TV simulator."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import re
import subprocess
from threading import Lock
from urllib.parse import parse_qs, urlencode, urlsplit
from uuid import UUID


VIEWER = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
OTHER = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
SERVER = "cccccccccccccccccccccccccccccccc"
TOKEN = "synthetic-tvos-title-viewer-token"
LIBRARY = "10101010101010101010101010101010"
COLD = "11111111111111111111111111111111"
WARM = "22222222222222222222222222222222"
DENIED = "33333333333333333333333333333333"
WRONG = "44444444444444444444444444444444"
ANCHOR = "55555555555555555555555555555555"
CATALOG_TERM = "arrival"


def item(identifier, name):
    return {"Id": identifier, "Type": "Movie", "MediaType": "Video", "Name": name,
            "Overview": name + " verified synopsis", "RunTimeTicks": 900000000}


TITLES = {COLD: item(COLD, "Fixture Cold Arrival"), WARM: item(WARM, "Fixture Warm Arrival"),
          ANCHOR: item(ANCHOR, "Fixture Browse Anchor")}


def link(identifier, **scope):
    return "moonfin://item?" + urlencode({"id": identifier, **scope})


def links(address):
    return {
        "cold": link(COLD, serverId=address),
        "warm": link(WARM, serverId=address, userId=VIEWER),
        "wrong-viewer": link(WARM, serverId=address, userId=OTHER),
        "wrong-server": link(WARM, serverId=address + "/elsewhere", userId=VIEWER),
        "denied": link(DENIED),
        "wrong-item": link(WRONG),
        "invalid": f"moonfin://item?id={WARM}&id={COLD}",
    }


class Fixture(BaseHTTPRequestHandler):
    def data(self, payload, status=200):
        content = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(content)))
        self.end_headers()
        self.wfile.write(content)

    def page(self, values):
        return self.data({"Items": values, "TotalRecordCount": len(values)})

    def track(self, key, entry):
        with self.server.lock:
            self.server.receipt[key].append(entry)

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        if path == "/fixture/title-link-state":
            with self.server.lock:
                return self.data(self.server.receipt)
        if path == "/System/Info/Public":
            return self.data({"Id": SERVER, "ServerName": "Jellyfin Title Fixture", "Version": "12.4.0"})
        if path == "/Moonfin/Pin":
            return self.data({"enabled": False})
        authorization = self.headers.get("Authorization", "")
        if f'Token="{TOKEN}"' not in authorization or not authorization.startswith("MediaBrowser "):
            self.track("invalid", path)
            return self.data({}, 401)
        exact = re.fullmatch(r"/Users/([^/]+)/Items/([a-f0-9]{32})", path)
        if exact:
            viewer, identifier = exact.groups()
            if viewer != VIEWER:
                self.track("invalid", path)
                return self.data({}, 403)
            self.track("details", identifier)
            if identifier == WRONG:
                return self.data(TITLES[ANCHOR])
            if identifier in TITLES:
                return self.data(TITLES[identifier])
            return self.data({}, 403 if identifier == DENIED else 404)
        if path == f"/Users/{VIEWER}/Views":
            return self.page([{"Id": LIBRARY, "Name": "Title Link Library", "Type": "CollectionFolder",
                               "CollectionType": "movies", "IsFolder": True}])
        query = parse_qs(url.query)
        if getattr(self.server, "catalog_search", False) and path == f"/Users/{VIEWER}/Items" and "SearchTerm" in query:
            term = query["SearchTerm"]
            if term == [CATALOG_TERM]:
                self.track("searches", {"term": term[0], "viewer": VIEWER})
                return self.page([TITLES[COLD], TITLES[WARM]])
            return self.page([])
        if path.endswith("/Items/Latest"):
            return self.data([TITLES[ANCHOR]])
        if path == f"/Users/{VIEWER}/Items" and parse_qs(url.query).get("ParentId") == [LIBRARY]:
            return self.page([TITLES[ANCHOR]])
        return self.page([])

    def do_POST(self):
        name = self.path.removeprefix("/fixture/open/")
        if self.path.startswith("/fixture/open/") and name in self.server.links:
            result = subprocess.run(["xcrun", "simctl", "openurl", self.server.device, self.server.links[name]],
                                    timeout=12, capture_output=True, text=True)
            if result.returncode:
                return self.data({"error": result.stderr.strip()}, 409)
            self.track("links", name)
            return self.data({"delivered": name})
        self.track("writes", urlsplit(self.path).path)
        return self.data({}, 403)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", type=UUID)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--catalog-search", action="store_true", help="Supply two scoped catalog Search results.")
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), Fixture) as server:
        server.device = str(args.device).upper()
        server.catalog_search = args.catalog_search
        address = f"http://127.0.0.1:{server.server_port}"
        server.links = links(address)
        server.lock = Lock()
        server.receipt = {key: [] for key in ("links", "details", "invalid", "writes")}
        if args.catalog_search:
            server.receipt["searches"] = []
        print(address, flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
