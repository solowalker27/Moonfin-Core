#!/usr/bin/env python3
"""Exercise OS-delivered title links on a dedicated Moonfin Apple TV simulator."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import re
import subprocess
from threading import Event, Lock
from urllib.parse import parse_qs, urlencode, urlsplit
from uuid import UUID


VIEWER = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
OTHER = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
SERVER = "cccccccccccccccccccccccccccccccc"
TOKEN = "synthetic-tvos-title-viewer-token"
OTHER_TOKEN = "synthetic-tvos-other-viewer-token"
LIBRARY = "10101010101010101010101010101010"
COLD = "11111111111111111111111111111111"
WARM = "22222222222222222222222222222222"
DENIED = "33333333333333333333333333333333"
WRONG = "44444444444444444444444444444444"
ANCHOR = "55555555555555555555555555555555"
CATALOG_TERM = "arrival"
LATE_FOLDER_TERM = "arrival cast"
SEARCH_PERSON = {"Id": "77777777777777777777777777777777", "Type": "Person",
                 "Name": "Fixture Arrival Performer", "Overview": "Fixture Arrival Performer verified biography"}
CAST_PEOPLE = [
    {"Id": "66666666666666666666666666666666", "Name": "Fixture Cast Performer", "Type": "Actor",
     "Role": "Lead Navigator", "Overview": "Lead Navigator exact verified biography"},
    {"Id": "99999999999999999999999999999999", "Name": "Fixture Cast Performer", "Type": "Actor",
     "Role": "Guest Navigator", "Overview": "Guest Navigator exact verified biography"},
]
LONG_CAST_PEOPLE = [
    *CAST_PEOPLE,
    *({"Id": f"{100 + index:032x}", "Name": f"Fixture Supporting Actor {index + 1}", "Type": "Actor",
       "Role": f"Crewmate {index + 1}"} for index in range(28)),
    {"Id": f"{128:032x}", "Name": "Fixture Final Director", "Type": "Director",
     "Overview": "Final Director exact verified biography"},
]
SEARCH_FOLDER = {"Id": "88888888888888888888888888888888", "Type": "Folder", "IsFolder": True,
                 "Name": "Fixture Arrival Folder"}


def item(identifier, name):
    return {"Id": identifier, "Type": "Movie", "MediaType": "Video", "Name": name,
            "Overview": name + " verified synopsis", "RunTimeTicks": 900000000}


TITLES = {COLD: item(COLD, "Fixture Cold Arrival"), WARM: item(WARM, "Fixture Warm Arrival"),
          ANCHOR: item(ANCHOR, "Fixture Browse Anchor")}
TYPED_ORDINARY = item("9" * 31 + "0", "Fixture Ordinary Titles")
ORBITAL = item("9" * 31 + "1", "Orbital Adventure")
ORBITAL_SUGGESTIONS = [
    ORBITAL,
    item("9" * 31 + "2", "orbital adventure"),
    item("9" * 31 + "3", "orb"),
    {**item("9" * 31 + "4", "Orbital Song"), "Type": "Audio"},
    {**item("9" * 31 + "5", "Orbital Performer"), "Type": "Person"},
]
TYPED_TERMS = {
    "arr": [item("9" * 31 + "6", "Arrival Stale Completion")],
    "orb": ORBITAL_SUGGESTIONS,
    ORBITAL["Name"]: [ORBITAL],
}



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
        viewer_scope = VIEWER
        if (getattr(self.server, "recent_search", False) or getattr(self.server, "typed_suggestions", False)) and f'Token="{OTHER_TOKEN}"' in authorization:
            viewer_scope = OTHER
        expected_token = TOKEN if viewer_scope == VIEWER else OTHER_TOKEN
        if f'Token="{expected_token}"' not in authorization or not authorization.startswith("MediaBrowser "):
            self.track("invalid", path)
            return self.data({}, 401)
        exact = re.fullmatch(r"/Users/([^/]+)/Items/([a-f0-9]{32})", path)
        if exact:
            viewer, identifier = exact.groups()
            if viewer != viewer_scope:
                self.track("invalid", path)
                return self.data({}, 403)
            self.track("details", identifier)
            if identifier == WRONG:
                return self.data(TITLES[ANCHOR])
            if getattr(self.server, "cast_credits", False):
                if identifier == WARM:
                    return self.data({**TITLES[WARM], "People": self.server.cast_credits})
                for person in self.server.cast_credits:
                    if identifier == person["Id"]:
                        return self.data({**person, "Type": "Person"})
            if identifier in TITLES:
                return self.data(TITLES[identifier])
            if getattr(self.server, "people_releases", None) and identifier == SEARCH_PERSON["Id"]:
                return self.data(SEARCH_PERSON)
            return self.data({}, 403 if identifier == DENIED else 404)
        if path == f"/Users/{viewer_scope}/Views":
            return self.page([{"Id": LIBRARY, "Name": "Title Link Library", "Type": "CollectionFolder",
                               "CollectionType": "movies", "IsFolder": True}])
        query = parse_qs(url.query)
        if getattr(self.server, "cast_credits", False) and query.get("PersonIds"):
            person_id = query["PersonIds"]
            if path != f"/Users/{viewer_scope}/Items" or person_id not in ([person["Id"]] for person in self.server.cast_credits):
                self.track("invalid", path)
                return self.data({}, 422)
            self.track("appearances", person_id[0])
            return self.page([TITLES[WARM]])
        people_releases = getattr(self.server, "people_releases", {})
        term_values = query.get("SearchTerm", [])
        term = term_values[0] if len(term_values) == 1 else ""
        if getattr(self.server, "typed_suggestions", False) and re.fullmatch(r"/Users/[^/]+/Items", path) and term:
            suggestion_types = ["Movie,Series,Person"]
            if query.get("IncludeItemTypes") == suggestion_types or query.get("Limit") == ["5"]:
                if (path != f"/Users/{viewer_scope}/Items" or query.get("IncludeItemTypes") != suggestion_types
                        or query.get("Limit") != ["5"] or query.get("Recursive") != ["true"]
                        or query.get("Fields") != ["Type,OfficialRating"] or query.get("ParentId", [LIBRARY]) != [LIBRARY]):
                    self.track("invalid", "typed suggestion request")
                    return self.data({}, 400)
                event = {"term": term, "viewer": viewer_scope, "parent": query.get("ParentId", [None])[0]}
                self.track("suggestionRequests", event)
                gate = self.server.suggestion_releases.get((viewer_scope, term))
                if gate is not None and not gate.wait(timeout=60):
                    return self.data({}, 504)
                self.track("suggestionAnswers", event)
                values = TYPED_TERMS.get(term, [])
                if term == "mon":
                    values = [item("9" * 31 + ("7" if viewer_scope == VIEWER else "8"),
                                   "Primary Viewer Monitor" if viewer_scope == VIEWER else "Other Viewer Monitor")]
                try:
                    return self.page(values)
                except (BrokenPipeError, ConnectionResetError):
                    return
            if term in TYPED_TERMS or term == "mon":
                self.track("searches", {"term": term, "viewer": viewer_scope})
                return self.page([ORBITAL if term == ORBITAL["Name"] else TYPED_ORDINARY])
        if path == "/Persons" and term in people_releases:
            if query.get("UserId") != [VIEWER]:
                self.track("invalid", path)
                return self.data({}, 403)
            self.track("peopleRequests", term)
            if not people_releases[term].wait(timeout=45):
                return self.data({}, 504)
            self.track("peopleAnswers", term)
            return self.page([SEARCH_PERSON])
        if getattr(self.server, "catalog_search", False) and path == f"/Users/{viewer_scope}/Items" and "SearchTerm" in query:
            if term == CATALOG_TERM or term in people_releases:
                self.track("searches", {"term": term, "viewer": viewer_scope})
                movies = [TITLES[COLD], TITLES[WARM]]
                return self.page(movies + [SEARCH_FOLDER] if term == LATE_FOLDER_TERM else movies)
            return self.page([])
        if path.endswith("/Items/Latest"):
            return self.data([TITLES[ANCHOR]])
        if path == f"/Users/{viewer_scope}/Items" and parse_qs(url.query).get("ParentId") == [LIBRARY]:
            return self.page([TITLES[ANCHOR]])
        return self.page([])

    def do_POST(self):
        url = urlsplit(self.path)
        if url.path == "/fixture/catalog-suggestions/release" and getattr(self.server, "typed_suggestions", False):
            query = parse_qs(url.query)
            key = (query.get("viewer", [""])[0], query.get("term", [""])[0])
            gate = self.server.suggestion_releases.get(key)
            if gate is None:
                return self.data({}, 404)
            gate.set()
            return self.data({"released": key[1]})
        if url.path == "/fixture/catalog-people/release":
            people_releases = getattr(self.server, "people_releases", {})
            term_values = parse_qs(url.query).get("term", [])
            term = term_values[0] if len(term_values) == 1 else ""
            if term not in people_releases:
                return self.data({}, 404)
            people_releases[term].set()
            return self.data({"released": term})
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
    parser.add_argument("--delayed-people", action="store_true", help="Wait for explicit People release in catalog Search.")
    parser.add_argument("--recent-search", action="store_true", help="Authorize both disposable Search history viewers.")
    parser.add_argument("--typed-suggestions", action="store_true", help="Exercise stock catalog query shape and delayed suggestion delivery.")
    credits = parser.add_mutually_exclusive_group()
    credits.add_argument("--cast-credits", action="store_true", help="Authorize two distinct same-name credits on the movie.")
    credits.add_argument("--long-cast-credits", action="store_true", help="Put one director after the first thirty cast members.")
    args = parser.parse_args()
    if args.delayed_people and not args.catalog_search:
        parser.error("--delayed-people requires --catalog-search")
    with ThreadingHTTPServer(("127.0.0.1", args.port), Fixture) as server:
        server.device = str(args.device).upper()
        server.catalog_search = args.catalog_search
        server.cast_credits = LONG_CAST_PEOPLE if args.long_cast_credits else CAST_PEOPLE if args.cast_credits else []
        server.recent_search = args.recent_search
        server.typed_suggestions = args.typed_suggestions
        address = f"http://127.0.0.1:{server.server_port}"
        server.links = links(address)
        server.lock = Lock()
        server.receipt = {key: [] for key in ("links", "details", "invalid", "writes")}
        if server.cast_credits:
            server.receipt["appearances"] = []
        if args.catalog_search or args.typed_suggestions:
            server.receipt["searches"] = []
        if args.typed_suggestions:
            server.suggestion_releases = {(VIEWER, "arr"): Event(), (VIEWER, "mon"): Event()}
            server.receipt.update(suggestionRequests=[], suggestionAnswers=[])
        if args.delayed_people:
            server.people_releases = {term: Event() for term in (CATALOG_TERM, LATE_FOLDER_TERM)}
            server.receipt.update(peopleRequests=[], peopleAnswers=[])
        print(address, flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
