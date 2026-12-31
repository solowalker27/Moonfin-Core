#!/usr/bin/env python3
"""Probe genuine ordinary-viewer Jellyfin Books credit metadata for Apple TV."""

import argparse
from base64 import b64decode
from contextlib import ExitStack
import json
import os
import re
from http.server import ThreadingHTTPServer
from pathlib import Path
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
from time import sleep
from urllib.parse import urlencode, urlsplit
from xml.sax.saxutils import escape
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile


NATIVE = Path(__file__).resolve().parents[1]
BOOKS = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-books.py"))
DVR = BOOKS["DVR"]
LIBRARY_RELAY = BOOKS["LIBRARY"]["LibraryRelay"]
SEED = BOOKS["LIBRARY"]["TV_LIBRARY_CARD_PLAY_SEED"]
UNIT = ("MoonfinNativeTVTests/LibraryBrowsingPreferencesTests/"
        "testBookAuthorsKeepDistinctCreditIdentitiesAndIgnoreNonAuthors")
UI = ("MoonfinNativeTVUITests/CompressedComicReaderUITests/"
      "testAppleTVStockJellyfinBookAuthorsKeepsScopedCreditsAndSiriFocus")
IMAGE = "ghcr.io/jellyfin/jellyfin:12.4"
LIBRARY = "Fixture Credit Books"
FOREIGN = "Private Credit Books"
VIEWER = "fixture-book-author-viewer"
AUTHOR = "Riley Copper"
COAUTHOR = "Morgan Harbor"
AUDIO_CREDIT = "Jordan Rest"
ILLUSTRATOR = "Taylor Ink"
DENIED = "Withheld Lantern Issue"
READ_FIELDS = "People,Artists,AlbumArtist,ParentId"
EPUB = "Amber Lantern Book"
COMIC = "Copper Lantern Issue"
OTHER = "Zulu Harbor Side Issue"
AUDIOBOOK = "Rest Spoken Edition"
UNCREDITED = "Unnamed Field Notes"
FILLER = [f"Middle Book {index:02d}" for index in range(1, 58)]
PIXEL = b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+9sB8AAAAASUVORK5CYII=")


def epub(path, title, creator=None):
    with ZipFile(path, "w", compression=ZIP_DEFLATED) as book:
        book.writestr("mimetype", "application/epub+zip", compress_type=ZIP_STORED)
        book.writestr("META-INF/container.xml", """<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>""")
        author = f'<dc:creator id="credit">{escape(creator)}</dc:creator><meta refines="#credit" property="role" scheme="marc:relators">aut</meta>' if creator else ""
        book.writestr("book.opf", f"""<?xml version="1.0"?>
<package version="3.0" unique-identifier="book-id" xmlns="http://www.idpf.org/2007/opf">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="book-id">urn:example:{title.replace(' ', '-')}</dc:identifier>
<dc:title>{escape(title)}</dc:title><dc:language>en</dc:language>{author}<meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata>
<manifest><item id="page" href="page.xhtml" media-type="application/xhtml+xml"/>
<item id="nav" href="navigation.xhtml" media-type="application/xhtml+xml" properties="nav"/></manifest>
<spine><itemref idref="page"/></spine></package>""")
        book.writestr("page.xhtml", """<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Lantern</title></head>
<body><h1>Lantern</h1><p>The lamp waited beside the empty windowsill.</p></body></html>""")
        book.writestr("navigation.xhtml", """<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>Contents</title></head><body><nav epub:type="toc"><ol><li><a href="page.xhtml">Lantern</a></li></ol></nav></body></html>""")


def comic(path, title, writer):
    with ZipFile(path, "w") as book:
        book.writestr("0001.png", PIXEL)
        book.writestr("ComicInfo.xml",
                      f"<ComicInfo><Title>{escape(title)}</Title><Writer>{escape(writer)}</Writer>"
                      f"<Penciller>{escape(ILLUSTRATOR)}</Penciller></ComicInfo>")


def prepare_media(root, page_boundary=False):
    owned, foreign = root / "books", root / "foreign"
    owned.mkdir()
    foreign.mkdir()
    epub(owned / f"{EPUB}.epub", EPUB, AUTHOR)
    epub(owned / f"{UNCREDITED}.epub", UNCREDITED)
    if page_boundary:
        for title in FILLER:
            epub(owned / f"{title}.epub", title)
    comic(owned / f"{COMIC}.cbz", COMIC, AUTHOR)
    comic(owned / f"{OTHER}.cbz", OTHER, COAUTHOR)
    comic(foreign / f"{DENIED}.cbz", DENIED, AUTHOR)
    subprocess.run([
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
        "anullsrc=channel_layout=mono:sample_rate=44100", "-t", "3", "-c:a", "aac",
        "-metadata", f"title={AUDIOBOOK}", "-metadata", f"artist={AUDIO_CREDIT}",
        "-metadata", f"album_artist={AUDIO_CREDIT}", "-movflags", "+faststart", "-f", "mp4", str(owned / f"{AUDIOBOOK}.m4b"),
    ], check=True)


def catalog(client, user, library, offset=0):
    query = urlencode(dict(ParentId=library, Recursive="true", SortBy="SortName", SortOrder="Ascending",
                           IncludeItemTypes="Book,AudioBook", Fields=READ_FIELDS, StartIndex=offset, Limit=60,
                           EnableTotalRecordCount="true"))
    return client.request(f"/Users/{user}/Items?" + query)


def summarize(row):
    return {key: row.get(key) for key in ("Id", "Name", "Type", "People", "Artists", "ArtistItems", "AlbumArtist", "AlbumArtists")}


def seed(address, page_boundary=False):
    admin = DVR["Jellyfin"](address)
    administrator = DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    assert version.startswith("12.4"), version
    admin.add_library(LIBRARY, "books", "/media/books")
    admin.add_library(FOREIGN, "books", "/media/foreign")
    libraries = {row["Name"]: row["Id"] for row in admin.request(f"/Users/{administrator}/Views")["Items"]}
    owned, foreign = libraries[LIBRARY], libraries[FOREIGN]
    password = secrets.token_urlsafe(18)
    account = admin.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    policy = account["Policy"]
    policy.update(EnableAllFolders=False, EnabledFolders=[owned])
    admin.request(f"/Users/{account['Id']}/Policy", "POST", policy)
    viewer = DVR["Jellyfin"](address)
    auth = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    user = auth["User"]["Id"]
    assert not auth["User"]["Policy"]["IsAdministrator"]
    viewer.authorization += ', Token="' + auth["AccessToken"] + '"'
    admin.request("/Library/Refresh", "POST")
    expected = {EPUB, COMIC, OTHER, AUDIOBOOK, UNCREDITED}
    if page_boundary:
        expected.update(FILLER)
    for _ in range(50):
        first = catalog(viewer, user, owned)
        second = catalog(viewer, user, owned, 60) if page_boundary else {"Items": []}
        visible = first["Items"] + second["Items"]
        private = catalog(admin, administrator, foreign)
        if {row["Name"] for row in visible} == expected and len(private["Items"]) == 1:
            break
        sleep(1)
    else:
        raise RuntimeError("Stock did not expose the exact synthetic Books fixture.")
    assert first["TotalRecordCount"] == len(expected)
    assert {row["Id"] for row in viewer.request(f"/Users/{user}/Views")["Items"]} == {owned}
    assert private["Items"][0]["Name"] == DENIED
    own = {row["Name"]: summarize(row) for row in visible if row["Name"] not in FILLER}
    foreign_book = summarize(private["Items"][0])
    exact_detail = {name: summarize(viewer.request(f"/Users/{user}/Items/{row['Id']}?Fields={READ_FIELDS}"))
                    for name, row in own.items()}

    def authors(row):
        return {credit["Name"]: credit["Id"] for credit in row["People"] if credit["Type"] == "Author"}

    assert authors(own[EPUB]) == authors(own[COMIC]) == authors(foreign_book)
    assert set(authors(own[EPUB])) == {AUTHOR} and set(authors(own[OTHER])) == {COAUTHOR}
    assert set(authors(own[AUDIOBOOK])) == {AUDIO_CREDIT} and not authors(own[UNCREDITED])
    assert own[COMIC]["Type"] == own[EPUB]["Type"] == "Book" and own[AUDIOBOOK]["Type"] == "AudioBook"
    assert any(credit["Name"] == ILLUSTRATOR and credit["Type"] == "Penciller" for credit in own[COMIC]["People"])
    assert own[AUDIOBOOK]["ArtistItems"][0]["Id"] != authors(own[AUDIOBOOK])[AUDIO_CREDIT]
    assert all(authors(own[title]) == authors(exact_detail[title]) for title in own)
    assert foreign_book["Id"] not in {row["Id"] for row in visible}
    if page_boundary:
        assert len(first["Items"]) == 60 and len(second["Items"]) == 2
        assert own[OTHER]["Id"] in [row["Id"] for row in second["Items"]], [
            row["Name"] for row in second["Items"]
        ]
    artist_query = urlencode(dict(ParentId=owned, UserId=user, Recursive="true", SortBy="SortName", Limit=60))
    artists = viewer.request("/Artists?" + artist_query)

    return dict(version=version, viewer=user, library=owned, inaccessibleLibrary=foreign, libraryTitle=LIBRARY,
                credits=own, exactDetails=exact_detail, foreign=foreign_book,
                scopePageSizes=[len(first["Items"]), len(second["Items"])], scopeCount=len(visible),
                authorIDs=dict(riley=authors(own[EPUB])[AUTHOR], morgan=authors(own[OTHER])[COAUTHOR],
                               jordan=authors(own[AUDIOBOOK])[AUDIO_CREDIT]),
                bookIDs=dict(epub=own[EPUB]["Id"], comic=own[COMIC]["Id"], other=own[OTHER]["Id"],
                             audiobook=own[AUDIOBOOK]["Id"], uncredited=own[UNCREDITED]["Id"], foreign=foreign_book["Id"]),
                audioMirrorID=own[AUDIOBOOK]["ArtistItems"][0]["Id"],
                scopedArtistRows=[summarize(row) for row in artists["Items"]]), password


def stock(cleanup, owned, page_boundary=False):
    root = Path(cleanup.enter_context(TemporaryDirectory(prefix="moonfin-stock-tvos-book-authors-")))
    (root / "config").mkdir()
    (root / "media").mkdir()
    prepare_media(root / "media", page_boundary)
    container = subprocess.check_output([
        "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
        "--label", "org.moonfin.fixture=stock-tvos-book-authors",
        "--mount", f"type=bind,source={root / 'config'},target=/config",
        "--mount", f"type=bind,source={root / 'media'},target=/media,readonly", IMAGE,
    ], text=True).strip()
    cleanup.callback(subprocess.run, ["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)
    address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
    resources = dict(container=container, temporary=str(root), stockPort=urlsplit(address).port)
    with owned.open("a") as file:
        file.write(json.dumps(resources) + "\n")
    print("Owned stock Books credit fixture " + json.dumps(resources), flush=True)
    return address, resources


class AuthorsRelay(LIBRARY_RELAY):
    def catalog_rejection(self, route, query):
        return None

    def is_credit_page(self, route, query):
        names = set(query.get("fields", "").split(","))
        return route.endswith("/Items") and {"People", "Artists", "AlbumArtist"} <= names

    def request_rejection(self, route, query, payload):
        if self.command == "GET" and self.is_credit_page(route, query) and self.server.refuse_pages.is_set():
            self.record_page(route, query, 403)
            return 403
        if self.command in {"POST", "PUT", "PATCH", "DELETE"} and route not in {
            "/Users/AuthenticateByName", "/Sessions/Capabilities", "/Sessions/Capabilities/Full",
        }:
            with self.server.lock:
                self.server.receipt["writes"].append(route)
            return 403
        return None

    def exchange(self):
        route = urlsplit(self.path).path
        if route in {"/fixture/state", "/fixture/allow-credits"}:
            if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            if route.endswith("/allow-credits"):
                if self.command != "POST":
                    return self.reply(404)
                self.server.refuse_pages.clear()
            elif self.command != "GET":
                return self.reply(404)
            with self.server.lock:
                data = json.dumps(self.server.receipt).encode()
            return self.reply(200, data)
        return super().exchange()

    def authorized(self, query):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return (token[1] if token else query.get("api_key")) in self.server.tokens

    def record_page(self, route, query, status):
        with self.server.lock:
            self.server.receipt["pages"].append(dict(
                route=route, authorized=self.authorized(query), parent=query.get("parentid"),
                offset=int(query.get("startindex", 0)), types=query.get("includeitemtypes"), status=status,
            ))

    def observe_response(self, route, query, payload, status):
        if self.command != "GET":
            return
        if self.is_credit_page(route, query):
            self.record_page(route, query, status)
        expected = f"/Users/{self.server.viewer_id}/Items/"
        with self.server.lock:
            if route.startswith(expected) and route.count("/") == 4:
                self.server.receipt["details"].append(dict(item=route.rsplit("/", 1)[-1],
                                                           authorized=self.authorized(query), status=status))
            if route.startswith(("/Books/", "/Videos/", "/Audio/")):
                self.server.receipt["mediaReads"].append(route)
            if route.startswith(("/Artists", "/Persons")):
                self.server.receipt["globalCreditReads"].append(route)

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = do_HEAD = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", nargs="?")
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--resources", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    args = parser.parse_args()
    if args.device and not (args.derived_data and args.result_bundle):
        parser.error("The signed stock workflow requires derived data and a result bundle.")
    with ExitStack() as cleanup:
        address, resources = stock(cleanup, args.resources, page_boundary=bool(args.device))
        measured, password = seed(address, page_boundary=bool(args.device))
        if not args.device:
            args.receipt.write_text(json.dumps(dict(**measured, resources=resources), indent=2) + "\n")
            return 0
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), AuthorsRelay))
        relay.upstream = urlsplit(address)
        relay.viewer_id = measured["viewer"]
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens, relay.lock = set(), Lock()
        relay.refuse_pages = Event()
        relay.refuse_pages.set()
        resources["relayPort"] = relay.server_port
        relay.receipt = dict(pages=[], details=[], writes=[], mediaReads=[], globalCreditReads=[])
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        endpoint = f"http://127.0.0.1:{relay.server_port}"
        environment = dict(os.environ, TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL=endpoint,
                           TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER=VIEWER,
                           TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD=password,
                           TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED=measured["library"],
                           TEST_RUNNER_MOONFIN_TV_BOOK_AUTHORS_URL=endpoint,
                           TEST_RUNNER_MOONFIN_TV_BOOK_AUTHORS_KEY=relay.fixture_key,
                           TEST_RUNNER_MOONFIN_TV_BOOK_AUTHORS_STOCK=json.dumps(measured))
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + SEED, "-only-testing:" + UNIT, "-only-testing:" + UI,
            ], env=environment).returncode
        finally:
            with relay.lock:
                args.receipt.write_text(json.dumps(dict(stock=measured, resources=resources, **relay.receipt), indent=2) + "\n")
    if status == 0:
        summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                     "--path", str(args.result_bundle.resolve())]))
        assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (3, 0, 0)
    return status


if __name__ == "__main__":
    raise SystemExit(main())
