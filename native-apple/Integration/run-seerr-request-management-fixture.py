#!/usr/bin/env python3
"""Exercise Seerr request management through a signed Jellyfin account on loopback."""

import argparse
from copy import deepcopy
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from threading import Lock
from urllib.parse import parse_qs, urlsplit

ROOT = "/Moonfin/Seerr/Api"
ACCOUNTS = {
    "viewer": {"id": 42, "displayName": "Fixture Viewer", "permissions": 32},
    "manager": {"id": 81, "displayName": "Fixture Manager", "permissions": 16},
    "tracker": {"id": 77, "displayName": "Fixture Tracker", "permissions": 32},
    "queueadmin": {"id": 90, "displayName": "Fixture Queue Admin", "permissions": 32},
    "queueviewer": {"id": 91, "displayName": "Fixture Queue Viewer", "permissions": 32},
}
OTHER = {"id": 88, "displayName": "Fellow Viewer"}
ENTRIES = {
    29: {"id": 29, "type": "movie", "status": 1, "requestedBy": ACCOUNTS["viewer"],
         "createdAt": "2026-08-14T16:00:00Z",
         "media": {"tmdbId": 117, "title": "Own Pending Film", "status": 2}},
    28: {"id": 28, "type": "movie", "status": 1, "requestedBy": OTHER,
         "media": {"tmdbId": 118, "title": "Fellow Pending Film", "status": 2}},
    26: {"id": 26, "type": "tv", "status": 1, "requestedBy": OTHER, "is4k": True,
         "seasons": [{"seasonNumber": 5}], "media": {"tmdbId": 119, "status": 5, "status4k": 2}},
    24: {"id": 24, "type": "movie", "status": 4, "requestedBy": OTHER,
         "media": {"tmdbId": 120, "title": "Unsuccessful Film", "status": 3}},
}
TITLES = {
    (entry["type"], entry["media"]["tmdbId"]): {
        "id": entry["media"]["tmdbId"], "mediaType": entry["type"],
        ("name" if entry["type"] == "tv" else "title"): entry["media"].get("title", "Later Series"),
        "onUserWatchlist": False,
    } for entry in ENTRIES.values()
}
DOWNLOAD_MEDIA = {
    "tmdbId": 406, "title": "Download Study", "status": 3, "status4k": 4,
    "downloadStatus": [{"downloadId": "standard", "size": 1000, "sizeLeft": 500}],
    "downloadStatus4k": [{"downloadId": "ultra-hd", "size": 1000, "sizeLeft": 250}],
}
TITLES[("movie", 406)] = {
    "id": 406, "mediaType": "movie", "title": "Download Study", "mediaInfo": DOWNLOAD_MEDIA,
}
STATES = {account: deepcopy(ENTRIES) for account in ACCOUNTS}
STATES["tracker"] = {
    33: {"id": 33, "type": "movie", "status": 2, "is4k": True,
         "requestedBy": ACCOUNTS["tracker"], "media": deepcopy(DOWNLOAD_MEDIA)},
}
for account in ("queueadmin", "queueviewer"):
    STATES[account] = {
        56: {"id": 56, "type": "movie", "status": 2, "requestedBy": ACCOUNTS[account],
             "media": {"tmdbId": 601, "title": "Arr Movie", "status": 3}},
        54: {"id": 54, "type": "tv", "status": 2, "requestedBy": ACCOUNTS[account],
             "seasons": [{"seasonNumber": 2}],
             "media": {"tmdbId": 602, "tvdbId": 921, "name": "Arr Series", "status": 4}},
    }
TITLES[("movie", 601)] = {"id": 601, "mediaType": "movie", "title": "Arr Movie", "mediaInfo": {"status": 3}}
TITLES[("tv", 602)] = {"id": 602, "mediaType": "tv", "name": "Arr Series",
                       "externalIds": {"tvdbId": 921}, "mediaInfo": {"status": 4}}
RADARR_REMOVED = set()
LOCK = Lock()
CAPTION_REQUESTER = "Alexandria Rosamund Whitfield-Mortensen Delacroix Montgomery Lancaster"
CAPTION_SERIES = "Caption Fixture Series"


def caption_request(entry_id, title_id, viewer, status, date, hd_status, four_k_status=None):
    media = {"tmdbId": title_id, "name": CAPTION_SERIES, "status": hd_status, "status4k": four_k_status}
    return {"id": entry_id, "type": "tv", "status": status, "requestedBy": viewer,
            "is4k": four_k_status is not None, "createdAt": date, "media": media}
TITLE_CANCELLATION = {
    "id": 719, "mediaType": "tv", "name": "Returning Fixture Series", "status": "Returning Series",
    "seasons": [{"seasonNumber": number} for number in range(1, 7)],
}


def title_request(entry_id, owner, season, is4k=False):
    return {"id": entry_id, "type": "tv", "status": 1, "requestedBy": owner, "is4k": is4k,
            "seasons": [{"seasonNumber": season}],
            "media": {"tmdbId": 719, "name": TITLE_CANCELLATION["name"], "status": 4, "status4k": 4}}



class Fixture(BaseHTTPRequestHandler):
    request_captions = False
    caption_request_queries = []
    caption_title_reads = []
    caption_mutations = []
    title_cancellation = False
    title_cancellation_deletes = []
    title_cancellation_preflights = []
    title_cancellation_reads = 0

    def send(self, value, status=200):
        payload = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def account(self):
        header = self.headers.get("Authorization", "")
        return next((name for name in ACCOUNTS if f'Token="fixture-{name}"' in header), None)

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/Users/AuthenticateByName":
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
            name = body.get("Username")
            if name not in ACCOUNTS or body != {"Username": name, "Pw": ""}:
                self.send({}, 401)
                return
            self.send({
                "User": {"Id": name, "Name": ACCOUNTS[name]["displayName"]},
                "AccessToken": f"fixture-{name}",
            })
            return
        self.mutate(path)

    def do_DELETE(self):
        self.mutate(urlsplit(self.path).path)

    def mutate(self, path):
        account = self.account()
        if not account:
            self.send({}, 401)
            return
        if self.request_captions:
            with LOCK:
                self.caption_mutations.append({"viewer": account, "method": self.command, "path": path})
        if path == "/Moonfin/Seerr/Radarr/Queue/71" and self.command == "DELETE":
            with LOCK:
                if account != "queueadmin":
                    self.send({}, 403)
                elif account in RADARR_REMOVED:
                    self.send({"error": "That download is no longer in the Radarr queue"}, 404)
                else:
                    RADARR_REMOVED.add(account)
                    self.send({})
            return
        parts = path.removeprefix(ROOT).strip("/").split("/")
        if len(parts) < 2 or parts[0] != "request" or not parts[1].isdigit():
            self.send({}, 404)
            return
        request_id = int(parts[1])
        with LOCK:
            source = STATES[account]
            if self.title_cancellation and self.command == "DELETE":
                self.title_cancellation_deletes.append({"account": account, "id": request_id})
            entry = source.get(request_id)
            if not entry:
                self.send({}, 404)
                return
            if self.command == "DELETE" and len(parts) == 2:
                if entry["status"] != 1 or entry["requestedBy"]["id"] != ACCOUNTS[account]["id"]:
                    self.send({}, 403)
                    return
                del source[request_id]
                self.send({})
                return
            if self.command == "POST" and len(parts) == 3 and account == "manager":
                action = parts[2]
                if action in {"approve", "decline"} and entry["status"] == 1:
                    entry["status"] = 2 if action == "approve" else 3
                elif action == "retry" and entry["status"] == 4:
                    entry["status"] = 2
                else:
                    self.send({}, 409)
                    return
                quality_status = "status4k" if entry.get("is4k") else "status"
                entry["media"][quality_status] = 3 if entry["status"] == 2 else 1
                self.send(entry)
                return
        self.send({}, 403)

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        if path == "/System/Info/Public":
            self.send({"ServerName": "Seerr Management Fixture"})
            return
        account = self.account()
        if not account:
            self.send({}, 401)
            return
        if path == "/Moonfin/Ping":
            self.send({"arrQueueAvailable": account.startswith("queue")})
            return
        if path == "/Moonfin/Seerr/Radarr/Queue" and parse_qs(url.query) == {"tmdbId": ["601"]}:
            with LOCK:
                removed = account in RADARR_REMOVED
                self.send({"service": "radarr", "inArr": True, "monitored": True,
                           "canRemove": account == "queueadmin", "searching": removed,
                           "items": [] if removed else [{
                               "id": 71, "downloadId": "stalled", "status": "warning",
                               "size": 10000, "sizeleft": 7500, "errorMessage": "No seeders for release",
                           }]})
            return
        if path == "/Moonfin/Seerr/Sonarr/Queue" and parse_qs(url.query) == {"tvdbId": ["921"]}:
            self.send({"service": "sonarr", "inArr": True, "monitored": True,
                       "canRemove": account == "queueadmin",
                       "items": [{"id": 78, "seasonNumber": 1, "status": "warning"}],
                       "seasons": [{"seasonNumber": 2, "monitored": True, "episodeCount": 2,
                                    "episodeFileCount": 1}]})
            return
        if path == "/Moonfin/Seerr/Status":
            self.send({"enabled": True, "authenticated": True, "seerrUserId": ACCOUNTS[account]["id"]})
            return
        if path == f"/Users/{account}/Items/Latest":
            self.send([])
            return
        if path.startswith(("/Items", "/Shows", "/UserItems/Resume",
                            f"/Users/{account}/Items", f"/Users/{account}/Views")):
            self.send({"Items": [], "TotalRecordCount": 0})
            return
        if self.request_captions and path == "/fixture/request-caption-state" and account == "viewer":
            with LOCK:
                self.send({"queries": self.caption_request_queries, "titleReads": self.caption_title_reads,
                           "mutations": self.caption_mutations})
            return
        if self.title_cancellation and path == "/fixture/title-cancellation-state" and account == "viewer":
            with LOCK:
                self.send({"deleteAttempts": self.title_cancellation_deletes,
                           "preflights": self.title_cancellation_preflights,
                           "titleReads": type(self).title_cancellation_reads,
                           "remaining": sorted(entry["id"] for entry in STATES[account].values()
                                               if entry["media"]["tmdbId"] == 719)})
            return
        route = path.removeprefix(ROOT)
        if route == "/auth/me":
            self.send(ACCOUNTS[account])
        elif route == "/discover/trending":
            titles = [TITLE_CANCELLATION, TITLES[("movie", 117)]] if self.title_cancellation else [TITLES[("movie", 117)]]
            self.send({"page": 1, "totalPages": 1, "results": titles})
        elif self.title_cancellation and route == "/tv/719" and account == "viewer":
            with LOCK:
                type(self).title_cancellation_reads += 1
                requests = [{key: entry[key] for key in ("id", "requestedBy", "status", "is4k", "seasons")}
                            for entry in STATES[account].values() if entry["media"]["tmdbId"] == 719]
                self.send(dict(TITLE_CANCELLATION, mediaInfo={"status": 4, "status4k": 4, "requests": requests,
                               "seasons": [{"seasonNumber": 1, "status": 5, "status4k": 5}]}))
        elif route == "/request":
            query = parse_qs(url.query)
            if self.request_captions:
                with LOCK:
                    self.caption_request_queries.append({"viewer": account, "requestedBy": query.get("requestedBy", [None])[0],
                                                         "filter": query.get("filter", ["all"])[0]})
            self.requests(account, query)
        elif route.startswith("/request/") and route.rsplit("/", 1)[-1].isdigit():
            with LOCK:
                request_id = int(route.rsplit("/", 1)[-1])
                entry = STATES[account].get(request_id)
                if self.title_cancellation and account == "viewer" and request_id == 141 and entry:
                    # The request is approved after the title was shown and before confirmation can mutate it.
                    entry["status"] = 2
                if self.title_cancellation:
                    self.title_cancellation_preflights.append({"account": account, "id": request_id,
                                                              "status": entry["status"] if entry else None})
                if entry is not None and (account == "manager" or entry["requestedBy"]["id"] == ACCOUNTS[account]["id"]):
                    if account == "tracker":
                        entry["media"]["downloadStatus4k"][0]["sizeLeft"] = 100
                    self.send(entry)
                else:
                    self.send({}, 404)
        elif route.endswith(("/recommendations", "/similar")):
            self.send({"page": 1, "totalPages": 1, "results": []})
        elif len(parts := route.strip("/").split("/")) == 2 and parts[1].isdigit() and (
            title := TITLES.get((parts[0], int(parts[1])))
        ):
            if self.request_captions:
                with LOCK:
                    self.caption_title_reads.append({"viewer": account, "path": route})
            self.send(title)
        else:
            self.send({"unknown": route}, 404)

    def requests(self, account, query):
        owned = query.get("requestedBy")
        if (query.get("take") != ["25"] or query.get("sort") != ["added"]
                or owned != (None if account == "manager" else [str(ACCOUNTS[account]["id"])])):
            self.send({"message": "Incorrect scope or paging query"}, 403)
            return
        filters = {"pending": 1, "approved": 2, "failed": 4}
        want = filters.get(query.get("filter", ["all"])[0])
        skip = int(query.get("skip", ["0"])[0])
        with LOCK:
            entries = [entry for entry in STATES[account].values()
                       if (not owned or entry["requestedBy"]["id"] == ACCOUNTS[account]["id"])
                       and (want is None or entry["status"] == want)]
            # A short first page still advertises the complete results count.
            self.send({"pageInfo": {"results": len(entries)}, "results": entries[skip:skip + 2]})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--title-cancellation", action="store_true")
    modes.add_argument("--request-captions", action="store_true")
    args = parser.parse_args()
    Fixture.request_captions = args.request_captions
    Fixture.title_cancellation = args.title_cancellation
    if args.request_captions:
        viewer = dict(ACCOUNTS["viewer"], displayName=CAPTION_REQUESTER)
        ACCOUNTS["viewer"] = viewer
        STATES["viewer"] = {
            261: caption_request(261, 819, viewer, 2, "2026-08-26T16:00:00Z", 5, 4),
            262: caption_request(262, 820, viewer, 1, "2026-09-02T16:00:00Z", 2),
            263: caption_request(263, 821, OTHER, 1, "2026-08-27T16:00:00Z", 2),
        }
        for identifier, overview in ((819, "Exact details for the 4K request"), (820, "Exact details for the pending request"),
                                     (821, "Another viewer’s title")):
            TITLES[("tv", identifier)] = {"id": identifier, "mediaType": "tv", "name": CAPTION_SERIES, "overview": overview}
    if args.title_cancellation:
        STATES["viewer"].update({
            141: title_request(141, ACCOUNTS["viewer"], 2),
            142: title_request(142, ACCOUNTS["viewer"], 4),
            143: title_request(143, ACCOUNTS["viewer"], 5, is4k=True),
            144: title_request(144, OTHER, 3),
        })
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_SEERR_REQUEST_MANAGEMENT_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}",
              flush=True)
        server.serve_forever()
