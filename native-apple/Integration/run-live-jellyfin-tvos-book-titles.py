#!/usr/bin/env python3
"""Verify native Siri Books Titles with two real stock Jellyfin pages and three formats."""

import argparse
from contextlib import closing
from http.client import HTTPConnection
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
from time import sleep
from urllib.parse import parse_qs, urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
BOOKS = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-books.py"))
SERIES = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-book-series.py"))
LIBRARY = BOOKS["LIBRARY"]
COMIC = "Zulu Wind Atlas Comic"
FILLERS = tuple(f"Working Field Notes {number:02d}" for number in range(1, 60))
SEED = LIBRARY["TV_LIBRARY_CARD_PLAY_SEED"]
UI = ("MoonfinNativeTVUITests/CompressedComicReaderUITests/"
      "testAppleTVStockJellyfinBookTitlesKeepFormatAndExactSiriFocus")


def prepare_media(root):
    BOOKS["prepare_media"](root)
    write_book = BOOKS["write_book"]
    book_name = write_book.__globals__["BOOK"]
    try:
        for title in FILLERS:
            write_book.__globals__["BOOK"] = title
            write_book(root / "books" / f"{title}.epub")
    finally:
        write_book.__globals__["BOOK"] = book_name
    SERIES["write_comic"](root / "books", "Field Comics", COMIC, "Mapmakers", 1)


def seed(address):
    stock, password, viewer, initial_book = BOOKS["seed"](address, False)
    exact_query = {"ParentId": stock["library"], "Recursive": "true", "IncludeItemTypes": "Book,AudioBook",
                   "Fields": "Path,MediaSources", "EnableTotalRecordCount": "true", "Limit": 60,
                   "EnableImageTypes": "Primary", "ImageTypeLimit": 1, "SortBy": "SortName", "SortOrder": "Ascending"}

    def page(offset):
        return viewer.request(f"/Users/{stock['viewer']}/Items?" + urlencode({**exact_query, "StartIndex": offset}))

    expected = {BOOKS["BOOK"], BOOKS["AUDIOBOOK"], COMIC, *FILLERS}
    for _ in range(48):
        first, last = page(0), page(60)
        ordered = first["Items"] + last["Items"]
        items = {item["Name"]: item for item in ordered}
        if set(items) == expected and first["TotalRecordCount"] == last["TotalRecordCount"] == len(expected):
            break
        sleep(1)
    else:
        raise RuntimeError(f"Stock Jellyfin Books metadata did not index the exact 62-item catalog: {list(items)}.")

    assert len(first["Items"]) == 60 and len(last["Items"]) == 2
    stock["order"] = [item["Id"] for item in ordered]
    assert len(set(stock["order"])) == len(expected) and stock["privateBook"] not in stock["order"]
    assert last["Items"][-1]["Name"] == COMIC
    stock["comic"] = items[COMIC]["Id"]
    stock["formats"] = {}
    for fixture_key, name, expected_type, suffix in (
        ("book", BOOKS["BOOK"], "Book", ".epub"),
        ("audiobook", BOOKS["AUDIOBOOK"], "AudioBook", ".m4b"),
        ("comic", COMIC, "Book", ".cbz"),
    ):
        item = items[name]
        assert item["Type"] == expected_type and item["Path"].lower().endswith(suffix)
        assert item["Id"] == stock[fixture_key]
        stock["formats"][fixture_key] = {"id": item["Id"], "type": item["Type"], "extension": suffix}

    check_ids = (stock["book"], stock["audiobook"], stock["comic"])
    def user_data():
        return {item: viewer.request(f"/Users/{stock['viewer']}/Items/{item}")["UserData"] for item in check_ids}

    before = user_data()
    assert before[stock["book"]] == initial_book

    def verify():
        assert before == user_data()
        return {"selectedTitleActivityUnchanged": True, "otherLibraryNotVisible": True}

    return stock, password, verify


class BookTitlesRelay(LIBRARY["LibraryRelay"]):
    do_DELETE = LIBRARY["LibraryRelay"].exchange
    do_PUT = LIBRARY["LibraryRelay"].exchange

    def catalog_rejection(self, path, query):
        return None

    def do_GET(self):
        route = urlsplit(self.path)
        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
        if (not route.path.endswith("/Items") or query.get("includeitemtypes") != "Book,AudioBook"
                or query.get("fields") != "Path,MediaSources"):
            return super().exchange()
        server = self.server
        authorized = bool(self.is_viewer(route.path) and query.get("parentid") == server.stock["library"]
                          and query.get("recursive") == "true")
        with server.lock:
            permit = server.permit
        status, data = 403, b"{}"
        if authorized and permit:
            headers = {key: value for key, value in self.headers.items()
                       if key.lower() not in {"host", "connection", "accept-encoding"}}
            with closing(HTTPConnection(server.upstream.hostname, server.upstream.port, timeout=18)) as connection:
                connection.request("GET", self.path, headers=headers)
                response = connection.getresponse()
                status, data = response.status, response.read()
        body = json.loads(data) if status == 200 else {}
        with server.lock:
            server.receipt["pages"].append({
                "authorized": authorized, "status": status, "parent": query.get("parentid"),
                "offset": int(query.get("startindex", 0)), "limit": int(query.get("limit", 0)),
                "types": query.get("includeitemtypes"), "fields": query.get("fields"),
                "total": body.get("TotalRecordCount"), "ids": [item["Id"] for item in body.get("Items", [])],
            })
        return self.reply(status, data)

    def do_POST(self):
        if urlsplit(self.path).path != "/fixture/permit":
            return super().exchange()
        if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
            return self.reply(404)
        with self.server.lock:
            self.server.permit = True
            data = json.dumps(self.server.receipt).encode()
        return self.reply(200, data)

    def observe_response(self, path, query, body, status):
        server = self.server
        parts = path.strip("/").split("/")
        item = parts[-1]
        titles = {server.stock[title] for title in ("book", "audiobook", "comic", "privateBook")}
        with server.lock:
            if self.command == "GET" and item in titles and "Items" in parts:
                token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
                authorized = bool(token and token[1] in server.tokens and path == f"/Users/{server.viewer_id}/Items/{item}")
                server.receipt["details"].append({"item": item, "authorized": authorized, "status": status})
            if item.lower() in {"playbackinfo", "download", "file", "document"} or path.startswith(("/Sessions/Playing", "/Audio/", "/Videos/", "/Books/")):
                server.receipt["mediaReads"].append(path)
            if self.command not in {"GET", "HEAD"} and (titles.intersection(parts) or path.startswith("/UserItems/")):
                server.receipt["writes"].append(path)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-stock-tvos-books-titles-") as temporary:
        root = Path(temporary)
        prepare_media(root / "media")
        (root / "config").mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-tvos-book-titles",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly", BOOKS["IMAGE"],
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            print(f"Books Titles fixture container={container} stockPort={urlsplit(address).port}", flush=True)
            stock, password, verify = seed(address)
            with ThreadingHTTPServer(("127.0.0.1", 0), BookTitlesRelay) as relay:
                print(f"Books Titles fixture relayPort={relay.server_port}", flush=True)
                relay.upstream = urlsplit(address)
                relay.viewer_id, relay.stock = stock["viewer"], stock
                relay.lock, relay.tokens, relay.permit = Lock(), set(), False
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.receipt = {key: [] for key in ("pages", "details", "mediaReads", "writes")}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                url = f"http://127.0.0.1:{relay.server_port}"
                environment = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": url,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": BOOKS["VIEWER"],
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED": stock["library"],
                    "TEST_RUNNER_MOONFIN_TV_BOOK_TITLES_URL": url,
                    "TEST_RUNNER_MOONFIN_TV_BOOK_TITLES_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_BOOK_TITLES_STOCK": json.dumps(stock),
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
                        args.receipt.write_text(json.dumps({"stock": stock, "fixtureContainer": container,
                                                            "fixtureStockPort": relay.upstream.port,
                                                            "fixtureRelayPort": relay.server_port, "readback": readback,
                                                            **relay.receipt}, indent=2) + "\n")
                    relay.shutdown()
                    thread.join()
        finally:
            subprocess.check_output(["docker", "stop", container])
    return status


if __name__ == "__main__":
    raise SystemExit(main())
