#!/usr/bin/env python3
"""Exercise complete stock Jellyfin BoxSet membership with an explicit authorized Seerr contract."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import shutil
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
from time import sleep
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
PARENT = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-parent-collections.py"))
LIBRARY, DVR = PARENT["LIBRARY"], PARENT["DVR"]
IMAGE = "ghcr.io/jellyfin/jellyfin:12.4"
VIEWER = "boxset-movies-viewer"
OWNED = "Harbor Franchise BoxSet"
UNRELATED = "Mixed Harbor BoxSet"
DENIED = "Restricted Franchise BoxSet"
HIDDEN_LIBRARY = "Restricted Films"
COLLECTION_ID, MISSING_ID = 841100, 841103
FIRST_ID, LATE_ID, BLOCKED_ID, OTHER_ID = 841011, 841012, 841104, 841105
ROOT = "/Moonfin/Seerr/Api"
PAGE = 100
UNIT = "MoonfinNativeTests/SeerrCollectionTests/testJellyfinBoxSetNeedsTypedAuthorizedOverlapBeforeShowingMissingMovies"
UI = ("MoonfinNativeUITests/JellyfinParentCollectionsUITests/"
      "testStockJellyfinBoxSetShowsOnlyConfirmedSeerrMissingMoviesAndRequestsTheExactPart")


def seed_media(root):
    PARENT["seed_media"](root)
    owned = root / "media" / "films"
    first = owned / PARENT["MOVIE"] / (PARENT["MOVIE"] + ".nfo")
    first.write_text(first.read_text().replace("2021-05-04", "1980-05-04"))
    late = owned / PARENT["OTHER"] / (PARENT["OTHER"] + ".nfo")
    late.write_text(late.read_text().replace("</movie>", f"<tmdbid>{LATE_ID}</tmdbid></movie>"))
    denied = root / "media" / "denied" / PARENT["DENIED_MOVIE"] / (PARENT["DENIED_MOVIE"] + ".nfo")
    denied.write_text(denied.read_text().replace("</movie>", f"<tmdbid>{BLOCKED_ID}</tmdbid></movie>"))
    for index in range(100):
        name = f"Harbor Archive Film {index:03d}"
        folder = owned / name
        folder.mkdir(parents=True)
        shutil.copyfile(root / "sample.mp4", folder / (name + ".mp4"))
        (folder / (name + ".nfo")).write_text(
            f"<movie><title>{name}</title><tmdbid>{842000 + index}</tmdbid>"
            "<premiered>2004-05-04</premiered></movie>"
        )
    return [PARENT["MOVIE"], *(f"Harbor Archive Film {index:03d}" for index in range(100)), PARENT["OTHER"]]


def page(client, viewer, **query):
    return client.request(f"/Users/{viewer}/Items?" + urlencode(query))


def tmdb(item):
    return item.get("ProviderIds", {}).get("Tmdb")


def seed(origin, members):
    admin = DVR["Jellyfin"](origin)
    administrator = DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    assert version.startswith("12.4")
    for name, folder in [(PARENT["FILMS"], "/media/films"), (HIDDEN_LIBRARY, "/media/denied")]:
        query = urlencode({"name": name, "collectionType": "movies", "refreshLibrary": "false"})
        admin.request(f"/Library/VirtualFolders?{query}", "POST", {"LibraryOptions": {
            "PathInfos": [{"Path": folder}], "EnableInternetProviders": False, "EnableRealtimeMonitor": False,
            "ExtractChapterImagesDuringLibraryScan": False,
            "TypeOptions": [{"Type": "Movie", "MetadataFetchers": [], "ImageFetchers": []}],
        }})
    admin.request("/Library/Refresh", "POST")
    all_titles = set(members) | {PARENT["DENIED_MOVIE"]}
    for _ in range(100):
        options = dict(Recursive="true", IncludeItemTypes="Movie", Fields="ProviderIds",
                       SortBy="SortName", EnableTotalRecordCount="true", Limit=PAGE)
        head = page(admin, administrator, StartIndex=0, **options)
        tail = page(admin, administrator, StartIndex=PAGE, **options)
        titles = {item["Name"]: item for item in head["Items"] + tail["Items"]}
        if all_titles <= titles.keys() and all(tmdb(titles[name]) is not None for name in all_titles):
            break
        sleep(1)
    else:
        missing = sorted(name for name in all_titles if name not in titles)
        unresolved = sorted(name for name in all_titles & titles.keys() if tmdb(titles[name]) is None)
        raise RuntimeError(f"Stock indexed {len(titles)} of {head.get('TotalRecordCount')} titles. "
                           f"Missing names {missing[:8]}; missing provider IDs {unresolved[:8]}.")
    ids = {name: titles[name]["Id"] for name in all_titles}
    owned_members = [ids[name] for name in members]
    owned_members.append(ids[PARENT["DENIED_MOVIE"]])
    specs = [
        (OWNED, owned_members),
        (UNRELATED, [ids[members[0]], ids[members[1]]]),
        (DENIED, [ids[PARENT["DENIED_MOVIE"]]]),
    ]
    collections = LIBRARY["seed_exact_collections"](admin, admin, administrator, specs)
    views = admin.request(f"/Users/{administrator}/Views")["Items"]
    boxes, = [item["Id"] for item in views if item.get("CollectionType") == "boxsets"]
    films, = [item["Id"] for item in views if item["Name"] == PARENT["FILMS"]]
    password = secrets.token_urlsafe(18)
    account = admin.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    viewer_id = account["Id"]
    policy = account["Policy"]
    policy.update(EnableAllFolders=False, EnabledFolders=[films, boxes])
    admin.request(f"/Users/{viewer_id}/Policy", "POST", policy)
    viewer = DVR["Jellyfin"](origin)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    assert not login["User"]["Policy"]["IsAdministrator"]
    viewer.authorization += f', Token="{login["AccessToken"]}"'
    stock = dict(version=version, viewer=viewer_id, boxes=boxes, first=ids[members[0]], ordinary=ids[members[1]], late=ids[members[-1]],
                 deniedMovie=ids[PARENT["DENIED_MOVIE"]], collections={name: value[0] for name, value in collections.items()})
    return viewer, password, stock


def probe(viewer, stock):
    viewer_id, collections = stock["viewer"], stock["collections"]
    membership_options = dict(ParentId=collections[OWNED], Recursive="false", Fields="ProviderIds",
                              SortBy="PremiereDate,SortName", SortOrder="Ascending",
                              EnableTotalRecordCount="true", Limit=PAGE)
    initial = page(viewer, viewer_id, StartIndex=0, **membership_options)
    late = page(viewer, viewer_id, StartIndex=PAGE, **membership_options)
    assert initial["TotalRecordCount"] == late["TotalRecordCount"] == 102
    assert len(initial["Items"]) == 100 and len(late["Items"]) == 2
    assert stock["deniedMovie"] not in {item["Id"] for item in initial["Items"] + late["Items"]}
    assert [tmdb(initial["Items"][0]), tmdb(late["Items"][-1])] == [str(FIRST_ID), str(LATE_ID)]
    assert all(tmdb(item) is not None for item in initial["Items"] + late["Items"])
    local = viewer.request(f'/Users/{viewer_id}/Items/{collections[OWNED]}')
    assert local["Id"] == collections[OWNED] and local["Type"] == "BoxSet"
    assert tmdb(local) is None, "This stock seed expects the verified typed-Movie fallback."
    visible = page(viewer, viewer_id, IncludeItemTypes="BoxSet", Recursive="true")
    assert collections[OWNED] in {item["Id"] for item in visible["Items"]}
    assert collections[DENIED] not in {item["Id"] for item in visible["Items"]}
    return dict(version=stock["version"], collection=collections[OWNED],
                ordinaryMovieCount=initial["TotalRecordCount"], pagedCounts=[len(initial["Items"]), len(late["Items"])],
                exactTypedMovieTMDbIDs=[FIRST_ID, LATE_ID], noBoxSetTMDbID=True, deniedMembersExcluded=True)



class Relay(LIBRARY["LibraryRelay"]):
    def exchange(self):
        route = urlsplit(self.path)
        if route.path == "/Moonfin/Seerr/Status" or route.path.startswith(ROOT + "/"):
            token = re.search(r'Token="([^"]+)"', self.headers.get("Authorization", ""))
            with self.server.lock:
                authorized = token is not None and token.group(1) in self.server.tokens
                if not authorized:
                    self.server.receipt["wrongViewer"] += 1
            if not authorized:
                return self.reply(403)
            return self.companion(route.path.removeprefix(ROOT))
        return super().exchange()

    do_GET = exchange
    do_POST = exchange
    do_DELETE = exchange
    do_PUT = exchange

    def companion(self, path):
        fixture = self.server
        member_reference = {"id": COLLECTION_ID, "name": "Harbor Franchise"}
        missing = {"id": MISSING_ID, "title": "Harbor Missing Release", "mediaType": "movie",
                   "overview": "This movie is absent from the local collection.",
                   "mediaInfo": {"status": 2 if fixture.receipt["requests"] else 1}}
        if self.command == "POST":
            length = int(self.headers.get("Content-Length", "0"))
            body = json.loads(self.rfile.read(length))
            with fixture.lock:
                if path != "/request" or fixture.receipt["requests"] or body != {
                    "mediaId": MISSING_ID, "mediaType": "movie", "is4k": False,
                }:
                    fixture.receipt["writes"].append("Unexpected Seerr mutation: " + path)
                    return self.reply(422)
                fixture.receipt["requests"].append({
                    "mediaId": str(body["mediaId"]), "mediaType": body["mediaType"], "is4k": "false",
                })
            return self.reply(201, b'{"id":131,"status":1}')
        if self.command != "GET":
            with fixture.lock:
                fixture.receipt["writes"].append("Unexpected Seerr mutation: " + path)
            return self.reply(405)
        with fixture.lock:
            fixture.receipt["companionReads"].append(path)
        if path == "/Moonfin/Seerr/Status":
            result = {"enabled": True, "authenticated": True, "seerrUserId": 31}
        elif path == "/auth/me":
            result = {"id": 31, "displayName": "Harbor Collector", "permissions": 32}
        elif path == "/settings/public":
            result = {"movie4kEnabled": False}
        elif path == "/user/31/quota":
            result = {"movie": {"limit": 2, "remaining": 1, "restricted": False}}
        elif path == f"/movie/{FIRST_ID}":
            result = {"id": FIRST_ID, "mediaType": "movie", "title": PARENT["MOVIE"], "collection": member_reference}
        elif path == f"/movie/{MISSING_ID}":
            result = {**missing, "collection": member_reference}
        elif path == f"/collection/{COLLECTION_ID}":
            result = {**member_reference, "parts": [
                {"id": FIRST_ID, "title": "Existing Harbor Film", "mediaInfo": {"status": 5}},
                {"id": LATE_ID, "title": "Already in BoxSet on Page Two", "mediaInfo": {"status": 5}},
                missing,
                {"id": BLOCKED_ID, "title": "Blocklisted at Source", "mediaInfo": {"status": 6}},
                {"id": OTHER_ID, "title": "Hidden Adult Franchise Movie", "adult": True},
            ]}
        elif path.endswith(("/recommendations", "/similar")):
            result = {"page": 1, "totalPages": 1, "results": []}
        else:
            return self.reply(404)
        return self.reply(200, json.dumps(result).encode())

    def catalog_rejection(self, path, query):
        fixture = self.server
        collection = query.get("parentid")
        if (collection not in fixture.stock["collections"].values()
                or query.get("fields") != "ProviderIds"
                or query.get("limit") != str(PAGE)):
            return None
        if not self.is_viewer(path) or query.get("recursive") != "false":
            with fixture.lock:
                fixture.receipt["wrongViewer"] += 1
            return 403
        offset = int(query.get("startindex", 0))
        with fixture.lock:
            fixture.receipt["membership"].append(f"{collection}:{offset}")
            wait = collection == fixture.stock["collections"][OWNED] and offset == PAGE and not fixture.released.is_set()
            if wait:
                fixture.receipt["held"] = True
        if wait and not fixture.released.wait(timeout=35):
            return 504
        return None

    def observe_response(self, path, query, body, status):
        with self.server.lock:
            if path.endswith("/PlaybackInfo") or path.startswith("/Sessions/Playing"):
                self.server.receipt["transport"].append(path)
            if self.command not in ("GET", "HEAD") and path not in (
                "/Users/AuthenticateByName", "/Sessions/Capabilities", "/Sessions/Capabilities/Full",
            ):
                self.server.receipt["writes"].append(path)


def signed_run(args, origin, stock, contract, password):
    with ThreadingHTTPServer(("127.0.0.1", 0), Relay) as relay:
        relay.upstream = urlsplit(origin)
        relay.viewer_id = stock["viewer"]
        relay.stock = stock
        relay.lock = Lock()
        relay.released = Event()
        relay.tokens = set()
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.receipt = dict(membership=[], companionReads=[], requests=[], wrongViewer=0, held=False,
                             transport=[], writes=[])
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        data = dict(URL=f"http://127.0.0.1:{relay.server_port}", USER=VIEWER, PASSWORD=password,
                    KEY=relay.fixture_key, STOCK=json.dumps(stock))
        env = dict(os.environ, **{"TEST_RUNNER_MOONFIN_JELLYFIN_BOXSET_MISSING_" + key: value
                                for key, value in data.items()})
        selectors = [UI] if args.ui_only else [UNIT, UI]
        try:
            subprocess.run(["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                            "-scheme", "MoonfinNative", "-destination", "id=" + args.device,
                            "-derivedDataPath", str(args.derived_data), "-jobs", "3",
                            "-testLanguage", "en", "-testRegion", "US", "-parallel-testing-enabled", "NO",
                            "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                            *["-only-testing:" + selector for selector in selectors],
                            "-resultBundlePath", str(args.result_bundle)], check=True, env=env)
            result = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                         "--path", str(args.result_bundle)]))
            assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (len(selectors), 0, 0)
            assert relay.receipt["requests"] == [{"mediaId": str(MISSING_ID), "mediaType": "movie", "is4k": "false"}]
            assert not relay.receipt["wrongViewer"] and not relay.receipt["transport"] and not relay.receipt["writes"]
        finally:
            relay.released.set()
            relay.shutdown()
            thread.join()
            args.receipt.write_text(json.dumps({**contract, **relay.receipt}, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", nargs="?")
    parser.add_argument("--receipt", required=True, type=Path)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    parser.add_argument("--ui-only", action="store_true")
    args = parser.parse_args()
    if args.device and (args.derived_data is None or args.result_bundle is None or args.result_bundle.exists()):
        parser.error("Supply derived data and a fresh result bundle for the signed iPhone workflow.")
    with TemporaryDirectory(prefix="moonfin-stock-iphone-boxset-missing-") as directory:
        root = Path(directory)
        members = seed_media(root)
        (root / "config").mkdir()
        label = "org.moonfin.fixture=iphone-boxset-missing-" + secrets.token_hex(6)
        container = subprocess.check_output([
            "docker", "run", "--rm", "--detach", "--publish", "127.0.0.1::8096", "--label", label,
            "--mount", f'type=bind,source={root / "config"},target=/config',
            "--mount", f'type=bind,source={root / "media"},target=/media,readonly', IMAGE,
        ], text=True).strip()
        print(f"Owned Jellyfin fixture container {container}", flush=True)
        try:
            origin = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            viewer, password, stock = seed(origin, members)
            contract = probe(viewer, stock)
            if args.device:
                signed_run(args, origin, stock, contract, password)
            else:
                args.receipt.write_text(json.dumps(contract, indent=2) + "\n")
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)
            print(f"Retired owned Jellyfin fixture container {container}", flush=True)


if __name__ == "__main__":
    main()
