#!/usr/bin/env python3
"""Exercise native Apple TV Series shelving and progress on ordinary stock Jellyfin Books."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
SERIES = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-book-series.py"))
LIBRARY = SERIES["LIBRARY"]
SEED = LIBRARY["TV_LIBRARY_CARD_PLAY_SEED"]
UI = "MoonfinNativeTVUITests/CompressedComicReaderUITests/testAppleTVStockJellyfinBookSeriesKeepsIssueProgressAndSiriFocus"
BOOKMARK = 170_000_000


def prepare(address):
    stock, password = SERIES["seed"](address)
    viewer = SERIES["DVR"]["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": SERIES["VIEWER"], "Pw": password})
    assert login["User"]["Id"] == stock["viewer"] and not login["User"]["Policy"]["IsAdministrator"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    choices = dict(ParentId=stock["library"], Recursive="true", SortBy="SortName",
                   SortOrder="Ascending", EnableTotalRecordCount="true", Limit=60)

    def page(kinds, offset=0):
        values = {**choices, "IncludeItemTypes": kinds, "Fields": "SeriesName,ParentId" if kinds == "Book,AudioBook" else "ParentId",
                  "StartIndex": offset}
        return viewer.request(f"/Users/{stock['viewer']}/Items?" + urlencode(values))

    state = {
        stock["paper"][0]: {"Played": True, "PlaybackPositionTicks": 0},
        stock["paper"][1]: {"Played": False, "PlaybackPositionTicks": BOOKMARK},
        stock["paper"][2]: {"Played": False, "PlaybackPositionTicks": 0},
        stock["harbor"][0]: {"Played": False, "PlaybackPositionTicks": 0},
        stock["harbor"][1]: {"Played": False, "PlaybackPositionTicks": 0},
        stock["footnotes"][0]: {"Played": True, "PlaybackPositionTicks": 0},
        stock["footnotes"][1]: {"Played": True, "PlaybackPositionTicks": 0},
    }
    # Only the disposable viewer receives authored reading history, before the app connects.
    for item, data in state.items():
        viewer.request(f"/UserItems/{item}/UserData", "POST", data)

    def get_state(raw):
        return {key: raw[key] for key in ("Played", "PlaybackPositionTicks")}

    first, last = page("Book,AudioBook"), page("Book,AudioBook", 60)
    all_items = first["Items"] + last["Items"]
    assert first["TotalRecordCount"] == last["TotalRecordCount"] == 64
    assert len(first["Items"]) == 60 and len(last["Items"]) == 4
    assert any(item["Id"] in stock["paper"] for item in last["Items"])
    assert stock["denied"] not in {item["Id"] for item in all_items}
    snapshot = {item["Id"]: item for item in all_items}
    for item, expected in state.items():
        assert get_state(snapshot[item]["UserData"]) == expected, (item, snapshot[item]["UserData"])
    assert [snapshot[issue].get("IndexNumber") for issue in stock["paper"]] == [2, 10, None]
    folders = {item["Name"]: item["Id"] for item in page("Folder")["Items"]}
    stock.update(harborFolder=folders["Harbor Cases"], footnotesFolder=folders["Footnotes"],
                 progress=state, pageSizes=[len(first["Items"]), len(last["Items"])])
    assert len(set(folders.values())) == len(folders)
    assert [snapshot[item]["ParentId"] for item in stock["harbor"]] == [stock["harborFolder"]] * 2

    def verify():
        for item, expected in state.items():
            value = viewer.request(f"/Users/{stock['viewer']}/Items/{item}")["UserData"]
            assert get_state(value) == expected, (item, value)
        return {"readingHistoryUnchanged": True, "privateBookUnavailable": True}

    return stock, password, verify


class TVSeriesRelay(SERIES["Relay"]):
    def exchange(self):
        if urlsplit(self.path).path == "/fixture/book-series/folders-available":
            if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            self.server.folders_unavailable.clear()
            return self.reply(204)
        return super().exchange()

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if self.command == "GET" and path.startswith(("/Books/", "/Audio/", "/Videos/")):
            with self.server.lock:
                self.server.receipt["transport"].append(path)

    do_GET = exchange
    do_POST = exchange
    do_DELETE = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-stock-tvos-book-series-") as temporary:
        root = Path(temporary)
        SERIES["prepare_media"](root / "media")
        (root / "config").mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-tvos-book-series",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly", SERIES["IMAGE"],
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            print(f"Books Series fixture container={container} stockPort={urlsplit(address).port}", flush=True)
            stock, password, verify = prepare(address)
            with ThreadingHTTPServer(("127.0.0.1", 0), TVSeriesRelay) as relay:
                print(f"Books Series fixture relayPort={relay.server_port}", flush=True)
                relay.upstream = urlsplit(address)
                relay.viewer_id, relay.stock = stock["viewer"], stock
                relay.lock, relay.tokens, relay.released = Lock(), set(), Event()
                relay.folders_unavailable = Event()
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.receipt = {key: [] for key in ("seriesReads", "details", "transport", "bookMutations")}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                url = f"http://127.0.0.1:{relay.server_port}"
                environment = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": url,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": SERIES["VIEWER"],
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED": stock["library"],
                    "TEST_RUNNER_MOONFIN_TV_BOOK_SERIES_URL": url,
                    "TEST_RUNNER_MOONFIN_TV_BOOK_SERIES_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_BOOK_SERIES_STOCK": json.dumps(stock),
                })
                readback = {}
                try:
                    status = subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNativeTV",
                        "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data.resolve()),
                        "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                        "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", "-only-testing:" + SEED, "-only-testing:" + UI,
                    ], env=environment).returncode
                    if status == 0:
                        summary = json.loads(subprocess.check_output([
                            "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
                        ]))
                        assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
                        readback = verify()
                finally:
                    with relay.lock:
                        args.receipt.write_text(json.dumps({"stock": stock, "fixtureContainer": container, "readback": readback,
                                                            "fixtureStockPort": relay.upstream.port, "fixtureRelayPort": relay.server_port,
                                                            **relay.receipt}, indent=2) + "\n")
                    relay.shutdown()
                    thread.join()
        finally:
            subprocess.check_output(["docker", "stop", container])
    return status


if __name__ == "__main__":
    raise SystemExit(main())
