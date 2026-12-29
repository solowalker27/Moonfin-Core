#!/usr/bin/env python3
"""Verify ordinary stock Jellyfin Rewatch library visibility."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock, Thread
import time
from urllib.parse import urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
RECOMMENDATIONS = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-movie-recommendations.py"))
BROWSE = RECOMMENDATIONS["BROWSE"]
DVR = RECOMMENDATIONS["DVR"]
SERIES = RECOMMENDATIONS["SERIES"]
UNIT = "MoonfinNativeTests/RewatchShelfTests/testRewatchScopedHistoryUsesCompatibleParentsAndPreservesTheOrdinarySweep"
UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneRewatchUsesVisibleMovieAndShowLibraries"
TV_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinTVRewatchUsesVisibleMovieAndShowLibraries"
CONFIG = "/Users/Configuration"
LIBRARIES = (
    ("movie", "Harbor Films", "movies", "Harbor Matinee"),
    ("hiddenMovie", "Pine Films", "movies", "Pine Matinee"),
    ("show", "Harbor Programs", "tvshows", "Harbor Beacon"),
    ("toggleShow", "Pine Programs", "tvshows", "Pine Signal"),
    ("deniedMovie", "Restricted Films", "movies", "Restricted Matinee"),
    ("deniedShow", "Restricted Programs", "tvshows", "Restricted Beacon"),
)


def prepare(root, origin):
    administrator = DVR["Jellyfin"](origin)
    DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
    username = "rewatch-viewer-" + secrets.token_hex(4)
    owner, viewer, password = SERIES["sign_in"](origin, administrator, username, "rewatch-visibility-stock")
    template = BROWSE["create_template"](root)
    for key, library, kind, title in LIBRARIES:
        RECOMMENDATIONS["create_title"](root / "media" / key / (title + " (2005)"), template,
                                       kind == "tvshows", multi_episode_anchor=title)
        administrator.add_library(library, kind, "/media/" + key)
    administrator.request("/Library/Refresh", "POST")
    items = f"/Users/{viewer}/Items"
    views = f"/Users/{viewer}/Views"

    def query_titles(types):
        return owner.request(items + "?" + urlencode(dict(Recursive="true", IncludeItemTypes=types,
                                                          Fields="SeriesId,UserData")))["Items"]

    for _ in range(65):
        indexed = {row["Name"]: row for row in query_titles("Movie,Series")}
        roots = {row["Name"]: row for row in owner.request(views)["Items"]}
        episodes = query_titles("Episode")
        if (indexed.keys() == {title for _, _, _, title in LIBRARIES}
                and roots.keys() == {library for _, library, _, _ in LIBRARIES}
                and len(episodes) == 6
                and all(sum(item.get("SeriesId") == indexed[title]["Id"] for item in episodes) == 2
                        for _, _, kind, title in LIBRARIES if kind == "tvshows")):
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the exact Rewatch set.")

    stock = {}
    for key, library, kind, title in LIBRARIES:
        entry = indexed[title]
        parent = roots[library]
        media = dict(library=parent["Id"], item=entry["Id"], title=entry["Name"])
        if kind == "tvshows":
            children = sorted((item for item in episodes if item["SeriesId"] == entry["Id"]),
                              key=lambda item: item["IndexNumber"])
            assert [item["IndexNumber"] for item in children] == [1, 2]
            media["firstEpisode"] = children[0]["Id"]
            media["firstTitle"] = children[0]["Name"]
            media["episodeIDs"] = [item["Id"] for item in children]
        stock[key] = media
        for item in media.get("episodeIDs", [media["item"]]):
            owner.request("/UserPlayedItems/" + item, "POST")

    policy = administrator.request(f"/Users/{viewer}")["Policy"]
    allowed = [stock[key]["library"] for key, _, _, _ in LIBRARIES if not key.startswith("denied")]
    policy.update(EnableAllFolders=False, EnabledFolders=allowed)
    administrator.request(f"/Users/{viewer}/Policy", "POST", policy)
    configuration = owner.request("/Users/Me")["Configuration"]
    configuration["MyMediaExcludes"] = [stock["hiddenMovie"]["library"]]
    owner.request(CONFIG, "POST", configuration)
    profile = owner.request("/Users/Me")
    assert profile["Id"] == viewer and profile["Configuration"]["MyMediaExcludes"] == configuration["MyMediaExcludes"]
    assert {row["Id"] for row in owner.request(views + "?IncludeHidden=true")["Items"]} == set(allowed)

    def exact_read(item):
        try:
            response = owner.request(items + "/" + item)
        except RuntimeError as refusal:
            assert str(refusal).endswith("returned HTTP 404")
            return 404
        assert response["Id"] == item
        return 200

    stock["hiddenStatus"] = exact_read(stock["hiddenMovie"]["item"])
    stock["deniedStatuses"] = {
        key: exact_read(stock[key].get("firstEpisode", stock[key]["item"])) for key in ("deniedMovie", "deniedShow")
    }
    assert stock["hiddenStatus"] == 200 and set(stock["deniedStatuses"].values()) == {404}
    assert stock["hiddenMovie"]["item"] in {row["Id"] for row in query_titles("Movie")}
    return owner, viewer, username, password, stock, profile["Configuration"]


class RewatchRelay(BROWSE["LibraryRelay"]):
    do_GET = do_POST = do_HEAD = do_PUT = do_DELETE = BROWSE["LibraryRelay"].exchange

    def catalog_rejection(self, path, query):
        return None

    def authorized(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return bool(token and token[1] in self.server.tokens)

    def request_rejection(self, path, query, body):
        if (path.startswith("/Sessions/Playing") or path.endswith("/PlaybackInfo")
                or path.startswith("/Videos/") and ("stream" in path.lower() or path.endswith(".m3u8"))):
            with self.server.lock:
                self.server.receipt["playback"].append(path)
            return 403
        if self.command in {"POST", "DELETE", "PUT"} and path.startswith(("/UserItems", "/UserPlayedItems", "/UserFavoriteItems", "/Playlists")):
            with self.server.lock:
                self.server.receipt["unexpectedWrites"].append(path)
            return 403
        return None

    def observe_response(self, path, query, body, status):
        server = self.server
        if self.command == "POST" and path == CONFIG:
            profile = server.owner.request("/Users/Me")
            persisted = profile["Configuration"]
            sent = json.loads(body)["MyMediaExcludes"]
            other_fields = {key: value for key, value in persisted.items() if key != "MyMediaExcludes"}
            with server.lock:
                server.receipt["settings"].append(dict(sent=sent, hidden=persisted["MyMediaExcludes"],
                    sameViewer=profile["Id"] == server.viewer_id and self.authorized(), status=status,
                    otherFieldsPreserved=other_fields == server.configuration))
            return
        if self.command != "GET":
            return
        items = f"/Users/{server.viewer_id}/Items"
        entry = None
        if (path.endswith("/Items") and query.get("sortby") == "DatePlayed" and query.get("filters") == "IsPlayed"
                and query.get("limit") == "30" and query.get("fields") == "Overview,Genres,Tags,People,Studios,SeriesId"):
            entry = ("watched", dict(parent=query.get("parentid"), type=query.get("includeitemtypes"),
                                    authorized=self.is_viewer(path), status=status))
        elif (series := re.fullmatch(r"/Shows/([a-f0-9]{32})/Episodes", path)) and "seasonid" not in query:
            entry = ("series", dict(item=series[1], authorized=self.authorized()
                                   and query.get("userid") == server.viewer_id, status=status))
        elif path.startswith(items + "/") and re.fullmatch(r"[a-f0-9]{32}", path.rsplit("/", 1)[-1]):
            entry = ("details", dict(item=path.rsplit("/", 1)[-1], authorized=self.authorized(), status=status))
        if entry is not None:
            key, row = entry
            with server.lock:
                server.receipt[key].append(dict(row, phase=len(server.receipt["settings"])))


def assert_receipt(receipt, stock):
    assert receipt["playback"] == receipt["unexpectedWrites"] == []
    for index, expected in enumerate((
        {stock["hiddenMovie"]["library"], stock["toggleShow"]["library"]},
        {stock["hiddenMovie"]["library"]},
    )):
        event = receipt["settings"][index]
        assert event["status"] == 204 and event["sameViewer"] and event["otherFieldsPreserved"]
        assert set(event["sent"]) == set(event["hidden"]) == expected
    assert len(receipt["settings"]) == 2
    for phase in range(3):
        watched = [event for event in receipt["watched"] if event["phase"] == phase]
        expected = {(stock["movie"]["library"], "Movie"), (stock["show"]["library"], "Episode")}
        if phase != 1:
            expected.add((stock["toggleShow"]["library"], "Episode"))
        assert {(event["parent"], event["type"]) for event in watched} == expected
        assert all(event["authorized"] and event["status"] == 200 for event in watched)
    assert all(event["authorized"] and event["status"] == 200 for event in receipt["series"] + receipt["details"])
    assert {event["item"] for event in receipt["series"] if event["phase"] == 1} == {stock["show"]["item"]}
    assert {stock["movie"]["item"], stock["toggleShow"]["firstEpisode"]} <= {event["item"] for event in receipt["details"]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--ui-only", action="store_true", help="For iPhone, retry only the signed UI selector.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a fresh result bundle.")
    with TemporaryDirectory(prefix=f"stock-{args.platform}-rewatch-visibility-") as temporary:
        root = Path(temporary)
        for name in ("media", "config", "cache"):
            (root / name).mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache", "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            origin = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            owner, viewer, username, password, stock, configuration = prepare(root, origin)
            print("Stock Jellyfin " + DVR["Jellyfin"](origin).request("/System/Info/Public")["Version"], flush=True)
            with ThreadingHTTPServer(("127.0.0.1", 0), RewatchRelay) as relay:
                relay.upstream = urlsplit(origin)
                relay.owner, relay.viewer_id = owner, viewer
                relay.configuration = {key: value for key, value in configuration.items() if key != "MyMediaExcludes"}
                relay.fixture_key, relay.lock, relay.tokens = secrets.token_urlsafe(24), Lock(), set()
                relay.receipt = dict(stock=stock, watched=[], series=[], details=[], playback=[], unexpectedWrites=[], settings=[])
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                relay_url = f"http://127.0.0.1:{relay.server_port}"
                prefix = "TV" if args.platform == "tvos" else "IPHONE"
                environment = dict(os.environ, **{f"TEST_RUNNER_MOONFIN_{prefix}_REWATCH_VISIBILITY_" + key: value
                    for key, value in {"URL": relay_url, "KEY": relay.fixture_key,
                                       "USER": username, "PASSWORD": password, "STOCK": json.dumps(stock)}.items()})
                if args.platform == "tvos":
                    scheme, selectors = "MoonfinNativeTV", [SERIES["TV_SEED"], TV_UI]
                    environment.update({"TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_URL": relay_url,
                                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_USERNAME": username,
                                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_PASSWORD": password,
                                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_VIEWER": viewer,
                                        "TEST_RUNNER_MOONFIN_TV_REWATCH_VISIBILITY_ROW": "1"})
                else:
                    scheme, selectors = "MoonfinNative", [UI] if args.ui_only else [UNIT, UI]
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                        "-derivedDataPath", str(args.derived_data.resolve()), "-jobs", "3", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", "-destination", "id=" + args.device, "-parallel-testing-enabled", "NO",
                        *("-only-testing:" + selector for selector in selectors), "-resultBundlePath", str(args.result_bundle.resolve()),
                    ], check=True, env=environment)
                    report = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                        "--path", str(args.result_bundle.resolve())]))
                    assert (report["passedTests"], report["failedTests"], report["skippedTests"]) == (len(selectors), 0, 0)
                finally:
                    relay.shutdown()
                    thread.join()
                    args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
                assert_receipt(relay.receipt, stock)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
