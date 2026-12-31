#!/usr/bin/env python3
"""Verify deliberate iPhone Book and Comic read state on disposable stock Jellyfin."""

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
from zipfile import ZipFile

NATIVE = Path(__file__).resolve().parents[1]
BOOKS = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-book-series.py"))
LIBRARY, DVR = BOOKS["LIBRARY"], BOOKS["DVR"]
IMAGE = "ghcr.io/jellyfin/jellyfin:12.4"
VIEWER, PEER = "reader-state-viewer", "reader-state-peer"
LIBRARY_NAME, PRIVATE_LIBRARY = "Reader Test Books", "Restricted Reader Books"
COMIC, DENIED = "Harbor Reader Comic", "Restricted Reader Comic"
INITIAL, FINAL, PEER_POSITION = 20_000, 30_000, 10_000
READ_AT = "2024-06-01T12:00:00Z"
UNIT = "MoonfinNativeTests/BookProgressTests/testExactJellyfinReaderReadStateRoutesAndOwnedBookGuard"
UI = ("MoonfinNativeUITests/CompressedComicReaderUITests/"
      "testStockJellyfinReaderMarksReadAndUnreadWithoutLosingItsPlaceOrBookmark")


def media(root):
    for folder, title, pages in [("books", COMIC, 4), ("private", DENIED, 2)]:
        path = root / folder / (title + ".cbz")
        path.parent.mkdir(parents=True, exist_ok=True)
        with ZipFile(path, "w") as archive:
            for index in range(1, pages + 1):
                archive.writestr(f"{index:04d}.png", BOOKS["PIXEL"])
            archive.writestr("ComicInfo.xml", f"<ComicInfo><Title>{title}</Title></ComicInfo>")


def state(client, user, identifier):
    item = client.request(f"/Users/{user}/Items/{identifier}")
    assert item["Id"] == identifier and item["Type"] == "Book"
    data = item["UserData"]
    return {"played": data["Played"], "position": data["PlaybackPositionTicks"],
            "lastPlayedDate": data.get("LastPlayedDate")}


def seed(origin):
    admin = DVR["Jellyfin"](origin)
    admin_id = DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    assert version.startswith("12.4")
    admin.add_library(LIBRARY_NAME, "books", "/media/books")
    admin.add_library(PRIVATE_LIBRARY, "books", "/media/private")
    views = {item["Name"]: item["Id"] for item in admin.request(f"/Users/{admin_id}/Views")["Items"]}
    allowed = views[LIBRARY_NAME]
    users, passwords, clients = {}, {}, {}
    for name in [VIEWER, PEER]:
        passwords[name] = secrets.token_urlsafe(18)
        added = admin.request("/Users/New", "POST", {"Name":name, "Password":passwords[name]})
        user = added["Id"]
        policy = added["Policy"]
        policy.update(EnableAllFolders=False, EnabledFolders=[allowed])
        admin.request(f"/Users/{user}/Policy", "POST", policy)
        client = DVR["Jellyfin"](origin)
        login = client.request("/Users/AuthenticateByName", "POST", {"Username":name, "Pw":passwords[name]})
        assert not login["User"]["Policy"]["IsAdministrator"]
        client.authorization += f', Token="{login["AccessToken"]}"'
        clients[name], users[name] = client, user

    admin.request("/Library/Refresh", "POST")
    for _ in range(45):
        query = urlencode(dict(Recursive="true", IncludeItemTypes="Book", Fields="Path"))
        admin_items = admin.request(f"/Users/{admin_id}/Items?{query}")["Items"]
        books = {item["Name"]: item for item in admin_items}
        if {COMIC, DENIED} <= books.keys():
            break
        sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the exact disposable comics.")

    identifier, denied = books[COMIC]["Id"], books[DENIED]["Id"]
    for name, position in [(VIEWER, INITIAL), (PEER, PEER_POSITION)]:
        user, client = users[name], clients[name]
        client.request(f"/UserPlayedItems/{identifier}", "DELETE")
        client.request(f"/UserItems/{identifier}/UserData", "POST",
                       dict(PlaybackPositionTicks=position, LastPlayedDate=READ_AT))
        assert state(client, user, identifier)["position"] == position
        try:
            state(client, user, denied)
        except RuntimeError as error:
            assert re.search(r"HTTP (401|403|404)$", str(error))
        else:
            raise RuntimeError("The ordinary fixture viewer could read the restricted Comic.")
    return dict(version=version, users=users, library=allowed, comic=identifier, denied=denied), passwords, clients


def probe(stock, clients):
    comic, users = stock["comic"], stock["users"]
    viewer, peer = clients[VIEWER], clients[PEER]
    old = state(viewer, users[VIEWER], comic)
    prior_peer = state(peer, users[PEER], comic)
    result = {"stock": stock, "initial": old, "peerBefore": prior_peer}
    for desired in [True, False]:
        tag = "markedRead" if desired else "markedUnread"
        viewer.request(f"/UserPlayedItems/{comic}", "POST" if desired else "DELETE")
        marked = state(viewer, users[VIEWER], comic)
        assert marked["played"] == desired
        result[tag] = marked
        if marked["position"] != old["position"]:
            viewer.request(f"/UserItems/{comic}/UserData", "POST", {"PlaybackPositionTicks":old["position"]})
        restored = state(viewer, users[VIEWER], comic)
        assert restored["played"] == desired and restored["position"] == old["position"]
        result[tag + "Preserved"] = restored
    result["peerAfter"] = state(peer, users[PEER], comic)
    assert prior_peer == result["peerAfter"]
    return result



class Relay(LIBRARY["LibraryRelay"]):
    do_DELETE = LIBRARY["LibraryRelay"].exchange

    def catalog_rejection(self, path, query):
        return None

    def request_rejection(self, path, query, body):
        if self.command not in ("POST", "DELETE") or not path.startswith(("/UserPlayedItems/", "/UserItems/")):
            return None
        fixture = self.server
        prefix, item, *components = path.strip("/").split("/")
        token = re.search(r'Token="([^"]+)"', self.headers.get("Authorization", ""))
        with fixture.lock:
            authorized = token is not None and token.group(1) in fixture.tokens
            matching = item == fixture.stock["comic"] and (prefix == "UserPlayedItems" and not components
                        or prefix == "UserItems" and components == ["UserData"] and self.command == "POST")
            if not authorized or not matching:
                fixture.receipt["unexpected"].append(f"{self.command} {path}")
                return 403
        if prefix == "UserItems":
            update = json.loads(body)
            if (update.get("PlaybackPositionTicks") == FINAL and "LastPlayedDate" in update
                    and not fixture.released.is_set()):
                with fixture.lock:
                    fixture.receipt["held"] = True
                if not fixture.released.wait(timeout=40):
                    return 504
        return None

    def observe_response(self, path, query, body, status):
        with self.server.lock:
            receipt = self.server.receipt
            if path.endswith("/PlaybackInfo") or path.startswith("/Sessions/Playing"):
                receipt["transport"].append(path)
            if self.command in ("POST", "DELETE") and path == f'/UserPlayedItems/{self.server.stock["comic"]}':
                if 200 <= status < 300:
                    receipt["states"].append(self.command)
            elif self.command == "POST" and path == f'/UserItems/{self.server.stock["comic"]}/UserData':
                if 200 <= status < 300:
                    update = json.loads(body)
                    receipt["positions"].append({"ticks":update.get("PlaybackPositionTicks"),
                                                 "progress":"LastPlayedDate" in update})
            elif self.command not in ("GET", "HEAD") and path not in (
                "/Users/AuthenticateByName", "/Sessions/Capabilities", "/Sessions/Capabilities/Full",
            ):
                receipt["unexpected"].append(f"{self.command} {path}")


def signed_run(args, origin, stock, passwords, clients, contract):
    with ThreadingHTTPServer(("127.0.0.1", 0), Relay) as relay:
        relay.upstream = urlsplit(origin)
        relay.viewer_id = stock["users"][VIEWER]
        relay.stock = stock
        relay.lock = Lock()
        relay.released = Event()
        relay.tokens = set()
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.receipt = dict(states=[], positions=[], held=False, transport=[], unexpected=[])
        worker = Thread(target=relay.serve_forever, daemon=True)
        worker.start()
        data = dict(URL=f"http://127.0.0.1:{relay.server_port}", USER=VIEWER, PASSWORD=passwords[VIEWER],
                    KEY=relay.fixture_key, STOCK=json.dumps(stock))
        env = dict(os.environ, **{"TEST_RUNNER_MOONFIN_JELLYFIN_READER_READ_" + key:value for key,value in data.items()})
        selectors = [UI] if args.ui_only else [UNIT, UI]
        try:
            subprocess.run(["xcodebuild", "test", "-project", str(NATIVE/"MoonfinNative.xcodeproj"),
                            "-scheme", "MoonfinNative", "-destination", "id=" + args.device,
                            "-derivedDataPath", str(args.derived_data), "-jobs", "3", "-testLanguage", "en",
                            "-testRegion", "US", "-parallel-testing-enabled", "NO",
                            "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                            *["-only-testing:" + selector for selector in selectors],
                            "-resultBundlePath", str(args.result_bundle)], check=True, env=env)
            result = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                         "--path", str(args.result_bundle)]))
            assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (len(selectors), 0, 0)
            assert relay.receipt["held"] and relay.receipt["states"] == ["POST", "DELETE"]
            assert relay.receipt["positions"] == [
                {"ticks":INITIAL, "progress":False}, {"ticks":FINAL, "progress":True},
                {"ticks":FINAL, "progress":False},
            ]
            assert not relay.receipt["unexpected"] and not relay.receipt["transport"]
        finally:
            relay.released.set()
            relay.shutdown()
            worker.join()
            current = {name: state(client, stock["users"][name], stock["comic"]) for name,client in clients.items()}
            args.receipt.write_text(json.dumps({**contract, "signedTrace":relay.receipt,
                                                "signedFinal":current}, indent=2) + "\n")
        assert current[VIEWER]["played"] is False and current[VIEWER]["position"] == FINAL
        assert current[PEER] == contract["peerBefore"]

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", nargs="?")
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    parser.add_argument("--ui-only", action="store_true")
    args = parser.parse_args()
    if args.device and (args.derived_data is None or args.result_bundle is None or args.result_bundle.exists()):
        parser.error("Provide derived data and a fresh result bundle for the signed workflow.")
    with TemporaryDirectory(prefix="moonfin-stock-iphone-reader-read-state-") as directory:
        root = Path(directory)
        media(root)
        (root / "config").mkdir()
        label = "org.moonfin.fixture=iphone-reader-read-state-" + secrets.token_hex(6)
        container = subprocess.check_output([
            "docker", "run", "--rm", "--detach", "--publish", "127.0.0.1::8096", "--label", label,
            "--mount", f'type=bind,source={root / "config"},target=/config',
            "--mount", f'type=bind,source={root / "books"},target=/media/books,readonly',
            "--mount", f'type=bind,source={root / "private"},target=/media/private,readonly', IMAGE,
        ], text=True).strip()
        print(f"Owned Jellyfin fixture container {container}", flush=True)
        try:
            origin = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, passwords, clients = seed(origin)
            contract = probe(stock, clients)
            if args.device:
                signed_run(args, origin, stock, passwords, clients, contract)
            else:
                args.receipt.write_text(json.dumps(contract, indent=2) + "\n")
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)
            print(f"Retired owned Jellyfin fixture container {container}", flush=True)


if __name__ == "__main__":
    main()
