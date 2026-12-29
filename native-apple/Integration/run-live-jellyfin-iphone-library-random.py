#!/usr/bin/env python3
"""Verify exact ordinary iPhone and Apple TV Jellyfin Random browsing against stock paging."""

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
ACTIVITY = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-library-activity-sort.py"))
FIXTURE, BROWSE, DVR = ACTIVITY["FIXTURE"], ACTIVITY["BROWSE"], ACTIVITY["DVR"]
HOSTED = "MoonfinNativeTests/LibraryAlphabetTests/testJellyfinLibraryRandomKeepsRawCursorAndExactTypedScope"
IPHONE_UI = "MoonfinNativeUITests/FederatedSearchUITests/testStockJellyfinIPhoneLibraryRandomUsesRawPagesAndRestoresExactTitle"
TV_UI = "MoonfinNativeTVUITests/MoonfinUITests/testStockJellyfinAppleTVLibraryRandomKeepsRawPagingAndSiriFocus"
TV_SEED = "MoonfinNativeTVTests/LiveTVChannelPickerTests/testSeedAppleTVJellyfinLetterIndexViewer"


def prepare(root, origin):
    administrator = DVR["Jellyfin"](origin)
    DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
    name = "library-random-viewer-" + secrets.token_hex(4)
    viewer, viewer_id, password = FIXTURE["sign_in"](origin, administrator, name, "library-random-viewer")
    movie = BROWSE["arrange_catalog"](root, administrator, viewer, viewer_id, alphabet=True)
    FIXTURE["create_series_library"](root, administrator)
    items = f"/Users/{viewer_id}/Items"

    def page(parent, item_type, **extra):
        query = dict(ParentId=parent, IncludeItemTypes=item_type, Recursive="true", Limit=200, **extra)
        return viewer.request(items + "?" + urlencode(query))["Items"]

    for _ in range(45):
        roots = {row["Name"]: row["Id"] for row in viewer.request(f"/Users/{viewer_id}/Views")["Items"]}
        series = roots.get("Search TV Titles")
        if series and len(page(series, "Series")) == 3:
            break
        time.sleep(1)
    else:
        raise RuntimeError("The exact ordinary Jellyfin Series root did not index.")
    ordinary = administrator.request(f"/Users/{viewer_id}")["Policy"]
    ordinary.update(EnableAllFolders=False, EnabledFolders=[movie["OWNED"], series])
    administrator.request(f"/Users/{viewer_id}/Policy", "POST", ordinary)
    assert {row["Id"] for row in viewer.request(f"/Users/{viewer_id}/Views")["Items"]} == {movie["OWNED"], series}
    try:
        viewer.request(items + "/" + movie["DECOY"])
    except RuntimeError as refusal:
        assert str(refusal).endswith("returned HTTP 404")
    else:
        raise RuntimeError("The ordinary viewer can still read the denied movie.")

    records = {item["Id"]: item["Name"] for item in page(movie["OWNED"], "Movie", Years=2025)}
    shows = {item["Id"]: item["Name"] for item in page(series, "Series")}
    assert len(records) == 122 and len(shows) == 3
    assert movie["EXCLUDED"] not in records and movie["DECOY"] not in records
    return viewer_id, name, password, dict(movie=movie["OWNED"], series=series, movies=records, shows=shows,
                                           excluded=movie["EXCLUDED"], denied=movie["DECOY"])


class RandomBrowseRelay(ACTIVITY["ActivitySortRelay"]):
    def catalog_rejection(self, path, query):
        if "searchterm" in query:
            with self.server.lock:
                self.server.receipt["serverSearches"] += 1
            return 403
        return super().catalog_rejection(path, query)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        server = self.server
        items = f"/Users/{server.viewer_id}/Items"
        if self.command == "GET" and route.path == items and status == 200:
            query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
            if query.get("parentid") in server.parents and query.get("sortby") == "Random":
                original = json.loads(body)
                window = dict(parent=query["parentid"], type=query["includeitemtypes"], years=query.get("years", ""),
                              offset=int(query["startindex"]), limit=int(query["limit"]), total=original["TotalRecordCount"],
                              direction=query.get("sortorder"), recursive=query.get("recursive") == "true",
                              collapsed=query.get("collapseboxsetitems") != "false", ids=[row["Id"] for row in original["Items"]])
                with server.lock:
                    server.receipt["randomWindows"].append(window)
        return super().reply(status, body, content_type, headers)


def assert_receipt(receipt, stock):
    assert receipt["wrongViewer"] == receipt["serverSearches"] == 0
    assert receipt["writes"] == receipt["playback"] == []
    windows = receipt["randomWindows"]
    assert [row["parent"] for row in windows] == [stock["movie"]] * 3 + [stock["series"], stock["movie"]]
    assert [row["offset"] for row in windows] == [0, 60, 120, 0, 0]
    assert [len(row["ids"]) for row in windows] == [60, 60, 2, 3, 60]
    assert all(row["recursive"] and not row["collapsed"] and row["limit"] == 60 and row["direction"] == "Ascending" for row in windows)
    for row in (windows[0], windows[1], windows[2], windows[4]):
        assert row["type"] == "Movie" and row["years"] == "2025" and row["total"] == len(stock["movies"])
        assert set(row["ids"]) <= stock["movies"].keys()
    assert windows[3]["type"] == "Series" and windows[3]["years"] == "" and windows[3]["total"] == len(stock["shows"])
    assert set(windows[3]["ids"]) == stock["shows"].keys()
    initial, second = (set(windows[index]["ids"]) for index in (0, 1))
    assert initial & second and second - initial
    assert receipt["details"] and set(receipt["details"]) <= second - initial


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--ui-only", action="store_true", help="Skip the hosted iPhone cursor contract for a focused UI retry.")
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a fresh result bundle.")
    with TemporaryDirectory(prefix=f"stock-{args.platform}-library-random-") as temp:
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
            with ThreadingHTTPServer(("127.0.0.1", 0), RandomBrowseRelay) as relay:
                relay.upstream = urlsplit(origin)
                relay.viewer_id, relay.fixture_key, relay.lock, relay.tokens = viewer, secrets.token_urlsafe(24), Lock(), set()
                relay.parents = {stock["movie"], stock["series"]}
                relay.titles = stock["movies"].keys() | stock["shows"].keys()
                relay.receipt = dict(pages=[], randomWindows=[], details=[], writes=[], playback=[], wrongViewer=0,
                                     serverSearches=0, stock=stock)
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                fields = dict(URL=f"http://127.0.0.1:{relay.server_port}", KEY=relay.fixture_key,
                              USER=name, PASSWORD=password, STOCK=json.dumps(stock))
                env = dict(os.environ, **{"TEST_RUNNER_MOONFIN_LIBRARY_RANDOM_" + key: value for key, value in fields.items()})
                if args.platform == "tvos":
                    scheme, selectors = "MoonfinNativeTV", (TV_SEED, TV_UI)
                    env.update({
                        "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": fields["URL"],
                        "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": name,
                        "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
                        "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED": stock["movie"],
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
