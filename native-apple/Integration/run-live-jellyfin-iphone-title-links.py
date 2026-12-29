#!/usr/bin/env python3
"""Verify inbound iPhone Jellyfin title display links using disposable stock."""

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
import time
from urllib.parse import urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
SERIES = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-search-tv-titles.py"))
BROWSE = SERIES["BROWSE"]
DVR = SERIES["DVR"]
PREFIX = "/catalog"
REDIRECT_ID = "5" * 32
MISSING_ID = "6" * 32
TEST = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneOpensOnlyExactCurrentTitleDisplayLinks"


COLD_TEST = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneColdTitleLinksUseOnlyTheRestoredViewer"
COLD_HOLDS = {"wrong-viewer", "wrong-prefix", "missing-viewer", "movie", "pin-protected"}


def prepare(root, address):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    username = "title-link-viewer-" + secrets.token_hex(4)
    owner, viewer, password = SERIES["sign_in"](address, admin, username, "stock-display-link-viewer")
    _, peer, _ = SERIES["sign_in"](address, admin, "Title Link Peer", "stock-display-link-peer")
    asset = BROWSE["create_template"](root)
    titles = ("Verified Link Movie", "Other Link Result")
    for title in titles:
        folder = root / "media" / "films" / (title + " (2025)")
        folder.mkdir(parents=True)
        base = folder / folder.name
        os.link(asset, base.with_suffix(".mp4"))
        base.with_suffix(".nfo").write_text(f"<movie><title>{title}</title><year>2025</year></movie>\n")
    admin.add_library("Title Link Films", "movies", "/media/films")
    SERIES["create_series_library"](root, admin)
    query = urlencode(dict(Recursive="true", IncludeItemTypes="Movie,Series,Episode"))
    for _ in range(55):
        all_items = owner.request(f"/Users/{viewer}/Items?{query}")["Items"]
        indexed = {item["Name"]: item for item in all_items}
        if all(name in indexed for name in (*titles, "Distant Watch", "Cobalt Playhead")):
            break
        time.sleep(1)
    else:
        raise RuntimeError("Did not index the exact stock link titles.")
    library, = [item for item in owner.request(f"/Users/{viewer}/Views")["Items"] if item["Name"] == "Title Link Films"]
    stock = {key: dict(id=row["Id"], title=row["Name"]) for key, row in (
        ("movie", indexed[titles[0]]), ("decoy", indexed[titles[1]]), ("series", indexed["Distant Watch"]),
        ("episode", indexed["Cobalt Playhead"]), ("library", library),
    )}
    assert indexed["Cobalt Playhead"]["SeriesId"] == stock["series"]["id"]
    return admin, (viewer, username, password, peer), stock


def cases(base, stock, viewer, peer):
    def make(item, server=base, user=None, action="item"):
        args = {"id": item}
        if server is not None:
            args["serverId"] = server
        if user is not None:
            args["userId"] = user
        return f"moonfin://{action}?" + urlencode(args)

    decoy = stock["decoy"]["id"]
    return {
        "wrong-prefix": make(decoy, server=base + "/different"),
        "wrong-viewer": make(decoy, user=peer),
        "wrong-origin": make(decoy, server=base.replace("127.0.0.1", "localhost")),
        "unbound": make(decoy, server=None),
        "play": make(decoy, user=viewer, action="play"),
        "credentials": make(decoy, server=base.replace("://", "://mock:mock@")),
        "unsupported": make(stock["library"]["id"]),
        "missing": make(MISSING_ID),
        "redirect": make(REDIRECT_ID),
        **{key: make(stock[key]["id"], user=viewer if key == "movie" else None) for key in ("movie", "series", "episode")},
    }


class TitleLinkRelay(BROWSE["LibraryRelay"]):
    def authorized(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return bool(token and token[1] in self.server.tokens)

    def dispatch(self):
        route = urlsplit(self.path)
        server = self.server
        if route.path.startswith("/fixture/open/") and self.command == "POST":
            key = route.path.rsplit("/", 1)[-1]
            if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key or key not in server.links:
                return self.reply(404)
            subprocess.run(["xcrun", "simctl", "openurl", server.device, server.links[key]], check=True)
            with server.lock:
                server.receipt["opened"].append(key)
                body = json.dumps(server.receipt).encode()
            return self.reply(200, body)
        if route.path == "/fixture/state":
            return self.exchange()
        if route.path == PREFIX + "/redirect-probe":
            with server.lock:
                server.receipt["redirectFollowed"] += 1
            return self.reply(403)
        if not route.path.startswith(PREFIX + "/"):
            return self.reply(404)
        self.path = self.path[len(PREFIX):]
        return self.exchange()

    do_GET = do_POST = do_DELETE = do_PUT = do_HEAD = dispatch

    def catalog_rejection(self, path, query):
        return None

    def exchange(self):
        # A synthetic redirect must never be forwarded or followed.
        server = self.server
        path = urlsplit(self.path).path
        if path == f"/Users/{server.viewer_id}/Items/{REDIRECT_ID}" and self.command == "GET":
            authorized = self.authorized()
            with server.lock:
                server.receipt["details"].append(dict(item=REDIRECT_ID, status=302, authorized=authorized))
            self.send_response(302)
            self.send_header("Location", PREFIX + "/redirect-probe")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return None
        return super().exchange()

    def request_rejection(self, path, query, body):
        server = self.server
        if (path.startswith("/Sessions/Playing") or path.endswith("/PlaybackInfo") or
                path.startswith("/Videos/") and ("stream" in path.lower() or path.endswith(".m3u8"))):
            with server.lock:
                server.receipt["transport"].append(path)
            return 403
        if self.command in {"POST", "DELETE", "PUT"} and path.startswith(("/Items", "/UserItems", "/UserPlayedItems", "/Playlists")):
            with server.lock:
                server.receipt["writes"].append(path)
            return 403
        return None

    def observe_response(self, path, query, body, status):
        parts = path.strip("/").split("/")
        if (self.command == "GET" and len(parts) == 4 and parts[0] == "Users" and parts[2] == "Items"
                and re.fullmatch(r"[0-9a-f]{32}", parts[3])):
            authorized = self.authorized() and parts[1] == self.server.viewer_id
            with self.server.lock:
                self.server.receipt["details"].append(dict(item=parts[3], status=status, authorized=authorized))


class ColdTitleLinkRelay(TitleLinkRelay):
    def dispatch(self):
        path = urlsplit(self.path).path
        if path.startswith("/fixture/open/") and self.command == "POST":
            name = path.rsplit("/", 1)[-1]
            if self.headers.get("X-Moonfin-Fixture-Key") == self.server.fixture_key and name in COLD_HOLDS:
                with self.server.lock:
                    self.server.startup = (name, Event())
        if path == "/fixture/release-startup" and self.command == "POST":
            if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            with self.server.lock:
                name, release = self.server.startup
                if not any(row["name"] == name for row in self.server.receipt["startup"]):
                    return self.reply(409)
                release.set()
                body = json.dumps(self.server.receipt).encode()
            return self.reply(200, body)
        return super().dispatch()

    do_GET = do_POST = do_DELETE = do_PUT = do_HEAD = dispatch

    def exchange(self):
        server = self.server
        if self.command == "GET" and urlsplit(self.path).path == "/Moonfin/Pin":
            with server.lock:
                if server.startup is None:
                    hold = None
                else:
                    name, release = server.startup
                    hold = None if any(row["name"] == name for row in server.receipt["startup"]) else {
                        "name": name, "authorized": self.authorized(), "released": False,
                    }
                    if hold is not None:
                        server.receipt["startup"].append(hold)
            if hold is not None:
                released = release.wait(timeout=4.5)
                with server.lock:
                    hold["released"] = released
                if name == "pin-protected" and hold["authorized"]:
                    # Jellyfin stock has no Moonfin PIN plugin. Exercise its documented status shape here.
                    return self.reply(200, b'{"enabled":true}')
        return super().exchange()

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if self.command == "POST" and path == "/Users/AuthenticateByName" and status == 200:
            with self.server.lock:
                self.server.receipt["signIns"] += 1


def assert_cold_receipt(receipt, stock):
    assert receipt["opened"] == ["signed-out", "wrong-viewer", "wrong-prefix", "missing-viewer", "movie", "pin-protected"]
    assert receipt["writes"] == receipt["transport"] == [] and receipt["redirectFollowed"] == 0
    assert receipt["signIns"] == 1
    assert [row["name"] for row in receipt["startup"]] == receipt["opened"][1:]
    assert all(row["authorized"] and row["released"] for row in receipt["startup"])
    assert receipt["details"] and all(row == {"item": stock["movie"]["id"], "status": 200, "authorized": True}
                                      for row in receipt["details"])


def assert_receipt(receipt, stock):
    assert receipt["writes"] == receipt["transport"] == [] and receipt["redirectFollowed"] == 0
    assert all(row["authorized"] for row in receipt["details"])
    assert {row["item"] for row in receipt["details"]} == {
        stock[key]["id"] for key in ("movie", "series", "episode", "library")
    } | {MISSING_ID, REDIRECT_ID}
    assert [row["status"] for row in receipt["details"] if row["item"] == MISSING_ID] == [404]
    assert [row["status"] for row in receipt["details"] if row["item"] == REDIRECT_ID] == [302]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--cold", action="store_true", help="Run only the OS cold title display link scope.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a fresh result bundle.")
    with TemporaryDirectory(prefix="stock-iphone-title-links-") as temporary:
        root = Path(temporary)
        for name in ("media", "config", "cache"):
            (root / name).mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            admin, (viewer, username, password, peer), stock = prepare(root, address)
            print("Stock Jellyfin " + admin.request("/System/Info/Public")["Version"], flush=True)
            handler = ColdTitleLinkRelay if args.cold else TitleLinkRelay
            with ThreadingHTTPServer(("127.0.0.1", 0), handler) as relay:
                relay.upstream = urlsplit(address)
                relay.viewer_id, relay.device = viewer, args.device
                relay.fixture_key, relay.lock, relay.tokens = secrets.token_urlsafe(24), Lock(), set()
                origin = f"http://127.0.0.1:{relay.server_port}"
                relay.links = cases(origin + PREFIX, stock, viewer, peer)
                relay.receipt = dict(opened=[], details=[], redirectFollowed=0, transport=[], writes=[])
                if args.cold:
                    relay.links.update({"signed-out": relay.links["movie"], "missing-viewer": relay.links["series"],
                                        "pin-protected": relay.links["movie"]})
                    relay.startup = None
                    relay.receipt.update(startup=[], signIns=0)
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                env = dict(os.environ, **{"TEST_RUNNER_MOONFIN_IPHONE_TITLE_LINK_" + key: value for key, value in {
                    "URL": origin, "SERVER": origin + PREFIX, "KEY": relay.fixture_key, "USER": username,
                    "PASSWORD": password, "STOCK": json.dumps(stock),
                }.items()})
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNative",
                        "-derivedDataPath", str(args.derived_data.resolve()), "-jobs", "3", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", "-destination", "id=" + args.device, "-parallel-testing-enabled", "NO",
                        "-only-testing:" + (COLD_TEST if args.cold else TEST), "-resultBundlePath", str(args.result_bundle.resolve()),
                    ], check=True, env=env)
                    summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results",
                        "summary", "--path", str(args.result_bundle.resolve())]))
                    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (1, 0, 0)
                finally:
                    relay.shutdown()
                    thread.join()
                    args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
                (assert_cold_receipt if args.cold else assert_receipt)(relay.receipt, stock)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
