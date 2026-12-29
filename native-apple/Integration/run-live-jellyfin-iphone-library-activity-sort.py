#!/usr/bin/env python3
"""Verify ordinary iPhone and Apple TV Jellyfin Library activity sorting against stock responses."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock, Thread
import time
from urllib.parse import parse_qs, urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
FIXTURE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-search-tv-titles.py"))
BROWSE, DVR = FIXTURE["BROWSE"], FIXTURE["DVR"]
HOSTED = "MoonfinNativeTests/LibraryCriticSortTests/testJellyfinLibraryActivitySortPreservesExactRequestAndPreferences"
IPHONE_UI = "MoonfinNativeUITests/FederatedSearchUITests/testStockJellyfinIPhoneLibraryActivitySortPreservesScopeAndBack"
TV_UI = "MoonfinNativeTVUITests/MoonfinUITests/testStockJellyfinAppleTVLibraryActivitySortKeepsExactFocus"
TV_SEED = "MoonfinNativeTVTests/JellyfinTVSearchFixtureTests/testSeedStockJellyfinSearchCategoriesViewer"
LIBRARIES = {"Movie": ("Activity Films", "movies"), "Series": ("Activity Series", "tvshows")}
NAMES = ["A Archive", "B Archive", "Z Archive", "Unfavorited Archive"]
DATES = ["2023-03-01", "2022-01-05", "2024-03-01", "2021-02-01"]
PLAY_COUNTS = [9, 4, 4, 1]


def prepare(root, origin):
    administrator = DVR["Jellyfin"](origin)
    DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
    name = "library-activity-viewer-" + secrets.token_hex(4)
    viewer, viewer_id, password = FIXTURE["sign_in"](origin, administrator, name, "library-activity-viewer")
    template = BROWSE["create_template"](root)
    for item_type, (title, collection_type) in LIBRARIES.items():
        for item_name, added in zip(NAMES, DATES):
            directory = root / "media" / collection_type / item_name
            if item_type == "Movie":
                directory.mkdir(parents=True)
                asset = directory / f"{item_name}.mp4"
                asset.with_suffix(".nfo").write_text(f"<movie><title>{item_name}</title></movie>")
            else:
                season = directory / "Season 01"
                season.mkdir(parents=True)
                (directory / "tvshow.nfo").write_text(f"<tvshow><title>{item_name}</title></tvshow>")
                asset = season / f"{item_name} S01E01.mp4"
                asset.with_suffix(".nfo").write_text(
                    f"<episodedetails><title>{item_name} Episode</title><season>1</season><episode>1</episode>"
                    f"<dateadded>{added} 03:08:00</dateadded></episodedetails>")
            os.link(template, asset)
        administrator.add_library(title, collection_type, "/media/" + collection_type)
    outside = root / "media" / "outside"
    outside.mkdir()
    os.link(template, outside / "Denied Archive.mp4")
    administrator.add_library("Denied Library", "movies", "/media/outside")
    administrator.request("/Library/Refresh", "POST")

    def page(account, account_id, parent, item_type, sort="SortName", direction="Ascending", start=0, limit=60, favorite=False):
        fields = dict(ParentId=parent, IncludeItemTypes=item_type, Recursive="true", SortBy=sort, SortOrder=direction,
                      StartIndex=start, Limit=limit, Fields="SortName,UserData,DateCreated")
        if favorite:
            fields["IsFavorite"] = "true"
        return account.request(f"/Users/{account_id}/Items?" + urlencode(fields))["Items"]

    for _ in range(55):
        roots = {row["Name"]: row["Id"] for row in viewer.request(f"/Users/{viewer_id}/Views")["Items"]}
        if {"Activity Films", "Activity Series", "Denied Library"} <= roots.keys():
            indexed = {kind: page(viewer, viewer_id, roots[title], kind) for kind, (title, _) in LIBRARIES.items()}
            denied = page(viewer, viewer_id, roots["Denied Library"], "Movie")
            episodes = page(viewer, viewer_id, roots["Activity Series"], "Episode")
            if all([row["Name"] for row in rows] == sorted(NAMES) for rows in indexed.values()) and denied and len(episodes) == len(NAMES):
                break
        time.sleep(1)
    else:
        raise RuntimeError("The disposable Jellyfin Library activity fixture did not index all exact titles.")
    owned = [roots[title] for title, _ in LIBRARIES.values()]
    policy = administrator.request(f"/Users/{viewer_id}")["Policy"]
    policy.update(EnableAllFolders=False, EnabledFolders=owned)
    administrator.request(f"/Users/{viewer_id}/Policy", "POST", policy)
    assert {row["Id"] for row in viewer.request(f"/Users/{viewer_id}/Views")["Items"]} == set(owned)
    blocked = denied[0]["Id"]
    try:
        viewer.request(f"/Users/{viewer_id}/Items/{blocked}")
    except RuntimeError as error:
        assert str(error).endswith("returned HTTP 404")
    else:
        raise RuntimeError("The ordinary fixture viewer still has denied title access.")

    libraries = {}
    for item_type, rows in indexed.items():
        display, _ = LIBRARIES[item_type]
        parent = roots[display]
        ids = {row["Name"]: row["Id"] for row in rows}
        for item_name, count in zip(NAMES, PLAY_COUNTS):
            viewer.request(f"/UserItems/{ids[item_name]}/UserData", "POST", dict(PlayCount=count, Played=True))
            if item_name != NAMES[-1]:
                viewer.request("/UserFavoriteItems/" + ids[item_name], "POST")
        orders = {}
        sorts = {"PlayCount,SortName": ["B Archive", "Z Archive", "A Archive"]}
        if item_type == "Series":
            sorts["DateLastContentAdded,SortName"] = ["B Archive", "A Archive", "Z Archive"]
        for sort, increasing in sorts.items():
            for direction, expected in (("Ascending", increasing), ("Descending", list(reversed(increasing)))):
                scoped = page(viewer, viewer_id, parent, item_type, sort, direction, favorite=True)
                assert [row["Name"] for row in scoped] == expected, (item_type, sort, direction, scoped)
                paged = [page(viewer, viewer_id, parent, item_type, sort, direction, offset, 1, True)[0]["Id"]
                         for offset in range(len(expected))]
                assert paged == [ids[key] for key in expected]
                orders[f"{sort}:{direction}"] = paged
        libraries[item_type] = dict(id=parent, title=display, ids=ids, orders=orders)
    return viewer_id, name, password, dict(libraries=libraries, denied=blocked)


class ActivitySortRelay(BROWSE["LibraryRelay"]):
    def catalog_rejection(self, path, query):
        server = self.server
        if (path.endswith("/Items") and query.get("parentid") in server.parents
                and "collapseboxsetitems" in query and not self.is_viewer(path)):
            with server.lock:
                server.receipt["wrongViewer"] += 1
            return 403
        return None

    def request_rejection(self, path, query, body):
        video_stream = path.startswith("/Videos/") and ("/stream" in path.lower() or path.endswith(".m3u8"))
        if path.startswith("/Sessions/Playing") or path.endswith("/PlaybackInfo") or video_stream:
            key = "playback"
        elif self.command not in {"GET", "HEAD"} and path not in {"/Users/AuthenticateByName", "/Sessions/Capabilities/Full"}:
            key = "writes"
        else:
            return None
        with self.server.lock:
            self.server.receipt[key].append(path)
        return 403

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        path = route.path
        server = self.server
        if self.command == "GET" and status == 200:
            items = f"/Users/{server.viewer_id}/Items"
            query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
            if path == items and query.get("parentid") in server.parents and "collapseboxsetitems" in query:
                data = json.loads(body)
                row = dict(parent=query["parentid"], itemType=query.get("includeitemtypes", ""),
                           sort=query.get("sortby", ""), direction=query.get("sortorder", ""),
                           favorite=query.get("isfavorite") == "true", recursive=query.get("recursive") == "true",
                           collapses=query["collapseboxsetitems"] == "true", offset=int(query.get("startindex", "0")),
                           ids=[item["Id"] for item in data["Items"]])
                with server.lock:
                    server.receipt["pages"].append(row)
            elif path.startswith(items + "/") and path.rsplit("/", 1)[-1] in server.titles:
                with server.lock:
                    server.receipt["details"].append(path.rsplit("/", 1)[-1])
        return super().reply(status, body, content_type, headers)


def assert_receipt(receipt, stock):
    assert receipt["wrongViewer"] == 0 and receipt["writes"] == receipt["playback"] == []
    for kind, library in stock["libraries"].items():
        pages = [row for row in receipt["pages"] if row["parent"] == library["id"] and
                 row["sort"] in {"PlayCount,SortName", "DateLastContentAdded,SortName"}]
        assert {f"{row['sort']}:{row['direction']}" for row in pages} == library["orders"].keys()
        for row in pages:
            assert row["itemType"] == kind and row["recursive"] and row["favorite"] and not row["collapses"] and row["offset"] == 0
            assert row["ids"] == library["orders"][f"{row['sort']}:{row['direction']}"]
        assert library["ids"]["B Archive"] in receipt["details"]
    assert stock["denied"] not in receipt["details"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--ui-only", action="store_true", help="Skip the hosted iPhone request contract for a focused UI retry.")
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a fresh result bundle.")
    with TemporaryDirectory(prefix=f"stock-{args.platform}-library-activity-sort-") as temp:
        root = Path(temp)
        command = ["docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096"]
        for name in ("media", "config", "cache"):
            (root / name).mkdir()
            command += ["--mount", f"type=bind,source={root / name},target=/{name}"]
        container = subprocess.check_output(command + ["ghcr.io/jellyfin/jellyfin:12.4"], text=True).strip()
        try:
            origin = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            viewer, name, password, stock = prepare(root, origin)
            print("Stock Jellyfin " + DVR["Jellyfin"](origin).request("/System/Info/Public")["Version"], flush=True)
            with ThreadingHTTPServer(("127.0.0.1", 0), ActivitySortRelay) as relay:
                relay.upstream = urlsplit(origin)
                relay.viewer_id, relay.fixture_key, relay.lock, relay.tokens = viewer, secrets.token_urlsafe(24), Lock(), set()
                relay.parents = {library["id"] for library in stock["libraries"].values()}
                relay.titles = {item for library in stock["libraries"].values() for item in library["ids"].values()}
                relay.receipt = dict(pages=[], details=[], writes=[], playback=[], wrongViewer=0, stock=stock)
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                fields = dict(URL=f"http://127.0.0.1:{relay.server_port}", KEY=relay.fixture_key,
                              USER=name, PASSWORD=password, STOCK=json.dumps(stock))
                env = dict(os.environ, **{"TEST_RUNNER_MOONFIN_LIBRARY_ACTIVITY_SORT_" + key: value for key, value in fields.items()})
                if args.platform == "tvos":
                    scheme, selectors = "MoonfinNativeTV", (TV_SEED, TV_UI)
                    env.update({
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_URL": fields["URL"],
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_USERNAME": name,
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_PASSWORD": password,
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_VIEWER": viewer,
                    })
                else:
                    scheme, selectors = "MoonfinNative", (IPHONE_UI,) if args.ui_only else (HOSTED, IPHONE_UI)
                try:
                    subprocess.run(["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                                    "-scheme", scheme, "-derivedDataPath", str(args.derived_data.resolve()),
                                    "-destination", "id=" + args.device, "-jobs", "3", "CODE_SIGN_IDENTITY=-",
                                    "COMPILER_INDEX_STORE_ENABLE=NO", "-parallel-testing-enabled", "NO",
                                    *["-only-testing:" + selector for selector in selectors],
                                    "-resultBundlePath", str(args.result_bundle.resolve())], env=env, check=True)
                    result = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                                  "--path", str(args.result_bundle.resolve())]))
                    assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (len(selectors), 0, 0)
                finally:
                    relay.shutdown()
                    thread.join()
                    args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
                assert_receipt(relay.receipt, stock)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
