#!/usr/bin/env python3
"""Verify Apple TV Read availability and playback with a real Jellyfin Books library."""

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
from threading import Event, Lock, Thread
from time import sleep
from urllib.parse import urlencode, urlsplit
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile


NATIVE = Path(__file__).resolve().parents[1]
LIBRARY = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
DVR = LIBRARY["DVR"]
IMAGE = "ghcr.io/jellyfin/jellyfin:12.4"
OWNED_LIBRARY = "Fixture Field Books"
PRIVATE_LIBRARY = "Fixture Restricted Books"
BOOK = "Peregrine Field Guide"
AUDIOBOOK = "Peregrine Narration"
VIEWER = "ordinary-book-viewer"
TEST = "MoonfinNativeTVUITests/CompressedComicReaderUITests/testAppleTVStockJellyfinBookReadAndAudiobookPlayback"


def write_book(path):
    with ZipFile(path, "w", compression=ZIP_DEFLATED) as epub:
        epub.writestr("mimetype", "application/epub+zip", compress_type=ZIP_STORED)
        epub.writestr("META-INF/container.xml", """<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>""")
        epub.writestr("book.opf", f"""<?xml version="1.0"?>
<package version="3.0" unique-identifier="book-id" xmlns="http://www.idpf.org/2007/opf">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="book-id">urn:example:field-book</dc:identifier>
<dc:title>{BOOK}</dc:title><dc:language>en</dc:language><meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata>
<manifest><item id="page" href="page.xhtml" media-type="application/xhtml+xml"/>
<item id="nav" href="navigation.xhtml" media-type="application/xhtml+xml" properties="nav"/></manifest>
<spine><itemref idref="page"/></spine></package>""")
        epub.writestr("page.xhtml", """<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Observation</title></head>
<body><h1>Observation</h1><p>A peregrine perched beside the empty bell tower.</p></body></html>""")
        epub.writestr("navigation.xhtml", """<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>Contents</title></head><body><nav epub:type="toc"><ol><li><a href="page.xhtml">Observation</a></li></ol></nav></body></html>""")


def prepare_media(media):
    for library in ("books", "private"):
        folder = media / library
        folder.mkdir(parents=True)
        write_book(folder / f"{BOOK}.epub")
    subprocess.run([
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
        "anullsrc=channel_layout=mono:sample_rate=44100", "-t", "45", "-c:a", "aac",
        "-metadata", f"title={AUDIOBOOK}", "-metadata", "artist=Fixture Narrator",
        "-movflags", "+faststart", "-f", "mp4", str(media / "books" / f"{AUDIOBOOK}.m4b"),
    ], check=True)


def seed(address, resume_book):
    admin = DVR["Jellyfin"](address)
    administrator = DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    assert version.startswith("12.4"), version
    admin.add_library(OWNED_LIBRARY, "books", "/media/books")
    admin.add_library(PRIVATE_LIBRARY, "books", "/media/private")
    libraries = {row["Name"]: row["Id"] for row in admin.request(f"/Users/{administrator}/Views")["Items"]}
    owned, private = libraries[OWNED_LIBRARY], libraries[PRIVATE_LIBRARY]
    password = secrets.token_urlsafe(18)
    ordinary = admin.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    policy = ordinary["Policy"]
    policy.update(EnableAllFolders=False, EnabledFolders=[owned])
    admin.request(f"/Users/{ordinary['Id']}/Policy", "POST", policy)
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    user = login["User"]["Id"]
    assert not login["User"]["Policy"]["IsAdministrator"]
    viewer.authorization += f', Token="{login["AccessToken"]}"'
    admin.request("/Library/Refresh", "POST")

    def rows(client, profile, library):
        query = urlencode({"ParentId": library, "Recursive": "true", "IncludeItemTypes": "Book,AudioBook",
                           "Fields": "MediaSources,Path,ParentId"})
        return client.request(f"/Users/{profile}/Items?{query}")["Items"]

    for _ in range(45):
        visible = {item["Name"]: item for item in rows(viewer, user, owned)}
        decoys = rows(admin, administrator, private)
        if BOOK in visible and AUDIOBOOK in visible and len(decoys) == 1:
            break
        sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the EPUB and M4B Books library.")

    book = visible[BOOK]
    audiobook = visible[AUDIOBOOK]
    decoy = decoys[0]
    assert book["Type"] == "Book" and book["Path"].endswith(".epub")
    assert audiobook["Type"] == "AudioBook" and audiobook["MediaType"] == "Audio" and audiobook["Path"].endswith(".m4b")
    assert decoy["Name"] == BOOK and decoy["Id"] != book["Id"]
    try:
        restricted = rows(viewer, user, private)
    except RuntimeError as error:
        assert str(error).endswith(("HTTP 401", "HTTP 403", "HTTP 404")), error
    else:
        assert not restricted
    assert {item["Id"] for item in viewer.request(f"/Users/{user}/Views")["Items"]} == {owned}
    if resume_book:
        viewer.request(f"/UserItems/{book['Id']}/UserData", "POST", {"PlaybackPositionTicks": 250_000_000})
    book_details = viewer.request(f"/Users/{user}/Items/{book['Id']}")
    assert book_details["UserData"].get("PlaybackPositionTicks", 0) == (250_000_000 if resume_book else 0)
    audio_details = viewer.request(f"/Users/{user}/Items/{audiobook['Id']}?Fields=MediaSources")
    source, = audio_details["MediaSources"]
    stock = {"version": version, "viewer": user, "library": owned, "book": book["Id"],
             "audiobook": audiobook["Id"], "audioSource": source["Id"], "privateBook": decoy["Id"],
             "bookPositionTicks": book_details["UserData"].get("PlaybackPositionTicks", 0)}
    return stock, password, viewer, book_details["UserData"]


class BookRelay(LIBRARY["TVLibraryCardPlaybackRelay"]):
    do_DELETE = LIBRARY["LibraryRelay"].exchange
    do_PUT = LIBRARY["LibraryRelay"].exchange

    def catalog_rejection(self, path, query):
        # The real stock server owns authorization on every route.
        return None

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        stock = self.server.stock
        parts = path.strip("/").split("/")
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        authorized = (token[1] if token else query.get("api_key")) in self.server.tokens
        event = None
        if parts[-1] == "Items" and query.get("parentid") == stock["library"]:
            event = "browse"
        elif parts[-1] in (stock["book"], stock["audiobook"], stock["privateBook"]) and "Items" in parts and self.command == "GET":
            event = "details"
        elif parts[0].lower() == "audio" and len(parts) > 2 and parts[1] == stock["audiobook"] and self.command == "GET":
            event = "audio"
        elif any(item in parts for item in (stock["book"], stock["privateBook"])):
            if self.command not in ("GET", "HEAD"):
                event = "bookWrite"
            elif parts[-1].lower() in {"download", "file", "document"} or parts[0].lower() in {"books", "audio", "videos"}:
                event = "document"
        if event:
            item = next((part for part in parts if part in (stock["book"], stock["audiobook"], stock["privateBook"])), None)
            with self.server.lock:
                self.server.receipt["catalog"].append({"event": event, "item": item, "authorized": authorized, "status": status})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--probe-only", action="store_true")
    parser.add_argument("--resume-book", action="store_true", help="Seed a reading bookmark before opening Book Details.")
    args = parser.parse_args()

    with TemporaryDirectory(prefix="moonfin-stock-book-details-") as directory:
        root = Path(directory)
        prepare_media(root / "media")
        (root / "config").mkdir()
        container = subprocess.check_output([
            "docker", "run", "--rm", "--detach", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-tvos-book-details",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly", IMAGE,
        ], text=True).strip()
        try:
            upstream = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password, viewer, initial_reading_state = seed(upstream, args.resume_book)
            print(json.dumps({"stock": stock}), flush=True)
            if args.probe_only:
                return
            with ThreadingHTTPServer(("127.0.0.1", 0), BookRelay) as relay:
                relay.upstream = urlsplit(upstream)
                relay.viewer_id = stock["viewer"]
                relay.stock = stock
                relay.lock = Lock()
                relay.released = Event()
                relay.tokens = set()
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.receipt = {"catalog": [], "transport": []}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                env = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": VIEWER,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED": stock["library"],
                    "TEST_RUNNER_MOONFIN_TV_STOCK_BOOK_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_STOCK_BOOK": json.dumps(stock),
                })
                try:
                    tests = [LIBRARY["TV_LIBRARY_CARD_PLAY_SEED"], TEST]
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNativeTV",
                        "-destination", f"id={args.device}", "-jobs", "3", "-parallel-testing-enabled", "NO",
                        "-derivedDataPath", str(args.derived_data), "-resultBundlePath", str(args.result_bundle),
                        "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", *["-only-testing:" + test for test in tests],
                    ], check=True, env=env)
                    summary = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle),
                    ]))
                    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
                    final_reading_state = viewer.request(f"/Users/{stock['viewer']}/Items/{stock['book']}")["UserData"]
                    assert final_reading_state == initial_reading_state
                    print(json.dumps({"bookReadingStateUnchanged": True}), flush=True)
                finally:
                    relay.shutdown()
                    thread.join()
                    print(json.dumps(relay.receipt, sort_keys=True), flush=True)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
