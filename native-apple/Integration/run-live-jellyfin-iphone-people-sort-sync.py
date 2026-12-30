#!/usr/bin/env python3
"""Verify the iPhone's owned Global People sort with an installed Moonbase companion."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from threading import Event, Lock, Thread
from urllib.parse import urlsplit

NATIVE = Path(__file__).resolve().parents[1]
PERSON = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-person-filmography.py"))
TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
        "testStockJellyfinIPhoneImportsAndPublishesOnlyTheOwnedGlobalPeopleSort")
RAW = "/Moonfin/Settings"
GLOBAL = RAW + "/Profile/global"
FIELD = "personPageSortOption"
DEVICE_ORDER = "alphabetical"
INCOMING_ORDER = "releaseDateDesc"
PUBLISHED_ORDER = "releaseDateAsc"


def save(client, profile, fields):
    result = client.request(f"{RAW}/Profile/{profile}", "POST", {"profile": fields, "clientId": "fixture-peer-device"})
    assert any(key.casefold() == "success" and value is True for key, value in result.items())


def resolved(client, profile):
    return client.request(f"{RAW}/Resolved/{profile}").get(FIELD)


class PeopleSortRelay(PERSON["PersonFilmographyRelay"]):
    def do_POST(self):
        routes = {"/fixture/incoming": {FIELD: INCOMING_ORDER}, "/fixture/race": {"mediaBarItemCount": 9}}
        if self.path not in routes:
            return self.exchange()
        server = self.server
        if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
            return self.reply(404)
        save(server.owner, "global", routes[self.path])
        if self.path == "/fixture/race":
            with server.lock:
                server.receipt["raced"] = True
        return self.reply(200, json.dumps(server.state()).encode())

    def do_GET(self):
        if self.path != "/fixture/state":
            return self.exchange()
        if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
            return self.reply(404)
        return self.reply(200, json.dumps(self.server.state()).encode())

    def request_rejection(self, path, query, body):
        server = self.server
        if path.startswith(RAW) or path == "/Moonfin/Ping":
            if not self.is_viewer(f"/Users/{server.viewer_id}/Items"):
                with server.lock:
                    server.receipt["wrongScope"] += 1
                return 403
        if path.startswith(RAW) and self.command in {"POST", "PUT", "PATCH", "DELETE"}:
            with server.lock:
                server.receipt["attempts"] += 1
                expected = {"clientId": "moonfin-native-apple", "profile": {FIELD: PUBLISHED_ORDER}}
                if self.command != "POST" or path != GLOBAL or query or json.loads(body or b"null") != expected:
                    server.receipt["unexpectedWrites"] += 1
                    return 422
                if server.receipt["attempts"] != 1:
                    server.receipt["unexpectedWrites"] += 1
                    return 409
        return None

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        server = self.server
        with server.lock:
            if self.command == "POST" and path == GLOBAL and status == 200:
                server.receipt["published"] += 1
            if self.command == "GET" and path in {RAW, RAW + "/Resolved/global"}:
                server.receipt["peopleSortReads"].append(dict(path=path, status=status, afterPublication=server.receipt["published"]))

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        if self.command == "POST" and urlsplit(self.path).path == GLOBAL and status == 200:
            with self.server.lock:
                if not self.server.receipt["lostReceipt"]:
                    self.server.receipt["lostReceipt"] = True
                    return super().reply(503)
        return super().reply(status, body, content_type, headers)


def run(address, stock, args):
    owner = PERSON["DVR"]["Jellyfin"](address)
    login = owner.request("/Users/AuthenticateByName", "POST", {"Username": PERSON["USERNAME"], "Pw": stock["password"]})
    assert login["User"]["Id"] == stock["viewer"] and not login["User"]["Policy"]["IsAdministrator"]
    owner.authorization += ', Token="' + login["AccessToken"] + '"'
    ping = owner.request("/Moonfin/Ping")
    assert ping["installed"] and ping["settingsSyncEnabled"]
    print(f"Stock Jellyfin {stock['version']}, installed Moonbase {ping['version']}", flush=True)

    save(owner, "global", {"personPageGroupItems": True, "mediaBarItemCount": 7, "hideHomeUnwatchedCount": False})
    save(owner, "mobile", {"mediaBarItemCount": 6})
    save(owner, "tv", {FIELD: DEVICE_ORDER, "mediaBarItemCount": 5})
    peer = stock["peer"]
    save(peer, "global", {FIELD: DEVICE_ORDER, "personPageGroupItems": False, "mediaBarItemCount": 2})
    initial = owner.request(RAW)
    peer_initial = peer.request(RAW)
    assert initial["lastUpdated"] > 0 and initial["global"].get(FIELD) is None and initial["tv"][FIELD] == DEVICE_ORDER

    with ThreadingHTTPServer(("127.0.0.1", 0), PeopleSortRelay) as relay:
        relay.upstream = urlsplit(address)
        relay.viewer_id, relay.person, relay.owner = stock["viewer"], stock["person"], owner
        relay.tokens, relay.lock = set(), Lock()
        relay.fixture_key = secrets.token_urlsafe(20)
        relay.allowed_people = {stock["person"]}
        relay.requires_person_approval, relay.released = False, Event()
        relay.receipt = dict(filmography=[], scopeReads=[], detailIDs=[], wrongScope=0, writes=[], playback=[],
                             attempts=0, published=0, unexpectedWrites=0, raced=False, lostReceipt=False, peopleSortReads=[])

        def state():
            raw = owner.request(RAW)
            own_global = raw["global"]
            with relay.lock:
                result = dict(relay.receipt)
            return result | dict(globalOrder=own_global.get(FIELD), localConsumer=resolved(owner, "mobile"),
                                 desktopConsumer=resolved(owner, "desktop"), tvOverride=resolved(owner, "tv"),
                                 peerUnchanged=peer.request(RAW) == peer_initial,
                                 unrelatedPreserved=(own_global == initial["global"] | {
                                     **({FIELD: own_global[FIELD]} if own_global.get(FIELD) is not None else {}),
                                     **({"mediaBarItemCount": 9} if result["raced"] else {}),
                                 } and raw["mobile"] == initial["mobile"] and raw["tv"] == initial["tv"]))

        relay.state = state
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        env = dict(os.environ, TEST_RUNNER_MOONFIN_PEOPLE_SORT_SYNC_URL=f"http://127.0.0.1:{relay.server_port}",
                   TEST_RUNNER_MOONFIN_PEOPLE_SORT_SYNC_USERNAME=PERSON["USERNAME"],
                   TEST_RUNNER_MOONFIN_PEOPLE_SORT_SYNC_PASSWORD=stock["password"],
                   TEST_RUNNER_MOONFIN_PEOPLE_SORT_SYNC_KEY=relay.fixture_key,
                   TEST_RUNNER_MOONFIN_PEOPLE_SORT_SYNC_STOCK=json.dumps({
                       key: stock[key] for key in ("person", "origin", "library", "authorized")
                   }))
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNative",
                "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data), "-jobs", "3",
                "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + TEST, "-resultBundlePath", str(args.result_bundle),
            ], env=env, check=True)
        finally:
            relay.shutdown()
            thread.join()
            final = state()
            args.receipt.write_text(json.dumps(final, indent=2) + "\n")
        results = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                      "--path", str(args.result_bundle)]))
        assert (results["passedTests"], results["failedTests"], results["skippedTests"]) == (1, 0, 0)
        assert final["attempts"] == final["published"] == 1 and final["raced"] and final["lostReceipt"]
        assert final["globalOrder"] == final["localConsumer"] == final["desktopConsumer"] == PUBLISHED_ORDER
        assert final["tvOverride"] == DEVICE_ORDER and final["peerUnchanged"] and final["unrelatedPreserved"]
        assert final["wrongScope"] == final["unexpectedWrites"] == 0 and not final["writes"] and not final["playback"]
        assert len(final["filmography"]) == 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("moonbase_archive", type=Path)
    parser.add_argument("device")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a new signed result bundle.")
    with PERSON["stock_server"](args.moonbase_archive) as address:
        run(address, PERSON["prepare"](address, enables_moonbase=True), args)


if __name__ == "__main__":
    main()
