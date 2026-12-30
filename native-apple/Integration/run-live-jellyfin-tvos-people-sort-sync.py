#!/usr/bin/env python3
"""Verify explicit Siri People sort import with stock Jellyfin and installed Moonbase."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import subprocess
from threading import Event, Lock, Thread
from urllib.parse import urlsplit

NATIVE = Path(__file__).resolve().parents[1]
DONOR = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-people-sort-sync.py"))
PERSON = DONOR["PERSON"]
RAW, FIELD = DONOR["RAW"], DONOR["FIELD"]
RESOLVED_TV = RAW + "/Resolved/tv"
UNRELATED_READS = {RAW + "/Resolved/global", RAW + "/Stream"}
INHERITED, OVERRIDE, HELD = "releaseDateAsc", "releaseDateDesc", "alphabetical"
SEED = "MoonfinNativeTVTests/LiveTVChannelPickerTests/testSeedAppleTVJellyfinPeopleSortViewers"


class ReceiverRelay(PERSON["PersonFilmographyRelay"]):
    def do_GET(self):
        if self.path == RAW + "/Stream":
            # The native Messages observer is independent of People settings.
            return self.reply(204)
        if self.path != "/fixture/state":
            return self.exchange()
        if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
            return self.reply(404)
        return self.reply(200, json.dumps(self.server.state()).encode())

    def do_POST(self):
        routes = {"/fixture/inherit", "/fixture/override", "/fixture/hold", "/fixture/deny", "/fixture/release"}
        if self.path not in routes:
            return self.exchange()
        server = self.server
        if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
            return self.reply(404)
        if self.path == "/fixture/inherit":
            result = server.owner.request(DONOR["GLOBAL"], "POST", {
                "clientId": "moonfin-native-apple", "profile": {FIELD: INHERITED},
            })
            assert any(key.casefold() == "success" and value is True for key, value in result.items())
            assert server.owner.request(RAW)["global"][FIELD] == DONOR["resolved"](server.owner, "global") == INHERITED
            with server.lock:
                server.receipt["sortSync"]["donorWrites"] += 1
        elif self.path == "/fixture/override":
            DONOR["save"](server.owner, "tv", {FIELD: OVERRIDE})
        elif self.path == "/fixture/hold":
            DONOR["save"](server.owner, "tv", {FIELD: HELD})
            with server.lock:
                server.hold = True
        elif self.path == "/fixture/deny":
            with server.lock:
                server.deny = True
        elif self.path == "/fixture/release":
            server.released.set()
        return self.reply(200, json.dumps(server.state()).encode())

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        server = self.server
        path = urlsplit(self.path).path
        if self.command == "POST" and path == "/Users/AuthenticateByName" and status == 200:
            login = json.loads(body)
            if login["User"]["Id"] == server.peer_id and not login["User"]["Policy"]["IsAdministrator"]:
                with server.lock:
                    server.peer_tokens.add(login["AccessToken"])
        if self.command == "GET" and path == RAW and status == 200:
            with server.lock:
                wait = server.hold and server.awaiting_final_raw
                if wait:
                    server.hold = False
                    server.receipt["sortSync"]["held"] += 1
            if wait and not server.released.wait(timeout=85):
                return super().reply(504)
        return super().reply(status, body, content_type, headers)

    def is_peer(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return bool(token and token[1] in self.server.peer_tokens)

    def catalog_rejection(self, path, query):
        server = self.server
        if (path == f"/Users/{server.peer_id}/Items" and self.is_peer()
                and query.get("personids") in server.allowed_people):
            return None
        return super().catalog_rejection(path, query)

    def request_rejection(self, path, query, body):
        if path != "/Moonfin/Ping" and not path.startswith(RAW):
            return None
        server = self.server
        with server.lock:
            receipt = server.receipt["sortSync"]
            if self.command != "GET":
                receipt["deviceWrites"].append(path)
                return 422
            if path == "/Moonfin/Ping":
                return None
            is_owner = self.is_viewer(f"/Users/{server.viewer_id}/Items")
            if path in UNRELATED_READS:
                return None if self.is_peer() or is_owner else 403
            if path not in {RAW, RESOLVED_TV} or query or not is_owner:
                server.receipt["wrongScope"] += 1
                receipt["scopeRejections"].append(path)
                return 403
            if path == RESOLVED_TV and server.deny:
                server.deny = False
                receipt["denied"] += 1
                return 403
        return None

    def observe_response(self, path, query, body, status):
        if self.is_peer() and path == f"/Users/{self.server.peer_id}/Items" and query.get("personids") == self.server.person:
            if status == 200:
                with self.server.lock:
                    self.server.receipt["sortSync"]["verifiedPeerFilmography"] += 1
            return
        super().observe_response(path, query, body, status)
        if self.command != "GET" or path not in {RAW, RESOLVED_TV}:
            return
        with self.server.lock:
            self.server.receipt["sortSync"]["reads"].append(dict(path=path, status=status))
            if path == RESOLVED_TV and status == 200 and self.server.hold:
                self.server.awaiting_final_raw = True


def run(address, stock, args):
    owner = PERSON["DVR"]["Jellyfin"](address)
    login = owner.request("/Users/AuthenticateByName", "POST", {"Username": PERSON["USERNAME"], "Pw": stock["password"]})
    assert login["User"]["Id"] == stock["viewer"] and not login["User"]["Policy"]["IsAdministrator"]
    owner.authorization += ', Token="' + login["AccessToken"] + '"'
    ping = owner.request("/Moonfin/Ping")
    assert ping["installed"] and ping["settingsSyncEnabled"]
    print(f"Stock Jellyfin {stock['version']}, installed Moonbase {ping['version']}", flush=True)

    DONOR["save"](owner, "global", {"personPageGroupItems": True, "mediaBarItemCount": 7})
    DONOR["save"](owner, "tv", {"mediaBarItemCount": 5})
    peer = stock["peer"]
    DONOR["save"](peer, "global", {FIELD: OVERRIDE, "personPageGroupItems": False})
    # Stock lazily materializes its hidden-content baseline on the normal Home chart read.
    assert DONOR["resolved"](peer, "global") == OVERRIDE
    initial, peer_initial = owner.request(RAW), peer.request(RAW)
    assert initial["lastUpdated"] > 0 and initial["global"].get(FIELD) is None and initial["tv"].get(FIELD) is None

    with ThreadingHTTPServer(("127.0.0.1", 0), ReceiverRelay) as relay:
        relay.upstream = urlsplit(address)
        relay.viewer_id, relay.peer_id, relay.person, relay.owner = stock["viewer"], stock["peerID"], stock["person"], owner
        relay.tokens, relay.peer_tokens, relay.lock = set(), set(), Lock()
        relay.fixture_key = secrets.token_urlsafe(20)
        relay.allowed_people = {stock["person"]}
        relay.requires_person_approval, relay.released = False, Event()
        relay.hold = relay.deny = relay.awaiting_final_raw = False
        relay.receipt = dict(filmography=[], scopeReads=[], detailIDs=[], wrongScope=0, writes=[], playback=[],
                             refusedPersonReads=0, sortSync=dict(held=0, denied=0, deviceWrites=[], reads=[], donorWrites=0,
                                                                 scopeRejections=[], verifiedPeerFilmography=0))

        def state():
            raw = owner.request(RAW)
            with relay.lock:
                result = dict(relay.receipt)
                sync = dict(result.pop("sortSync"))
            return result | {"sortSync": sync | dict(donorGlobal=raw["global"].get(FIELD), resolvedTV=DONOR["resolved"](owner, "tv"),
                            released=relay.released.is_set(), peerUnchanged=peer.request(RAW) == peer_initial,
                            ownerUnchanged=(raw["global"] == initial["global"] | ({FIELD: INHERITED} if sync["donorWrites"] else {})
                                            and raw["tv"] == initial["tv"] | ({FIELD: raw["tv"][FIELD]} if FIELD in raw["tv"] else {})))}

        relay.state = state
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        relay_url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ,
                   TEST_RUNNER_MOONFIN_TV_PERSON_SORT_MOONBASE="1",
                   TEST_RUNNER_MOONFIN_TV_PERSON_SORT_STALE_ONLY="1" if args.stale_only else "0",
                   TEST_RUNNER_MOONFIN_PERSON_FILMOGRAPHY_URL=relay_url,
                   TEST_RUNNER_MOONFIN_PERSON_FILMOGRAPHY_KEY=relay.fixture_key,
                   TEST_RUNNER_MOONFIN_PERSON_FILMOGRAPHY_STOCK=json.dumps({
                       key: stock[key] for key in ("person", "other", "origin", "library", "authorized")
                   }),
                   TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL=relay_url,
                   TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER=PERSON["USERNAME"],
                   TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD=stock["password"],
                   TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED=stock["library"],
                   TEST_RUNNER_MOONFIN_BROWSE_SEARCH_DECADE_PEER_NAME=stock["peerName"],
                   TEST_RUNNER_MOONFIN_BROWSE_SEARCH_DECADE_PEER_ID=stock["peerID"],
                   TEST_RUNNER_MOONFIN_BROWSE_SEARCH_DECADE_PEER_PASSWORD=stock["peerPassword"])
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNativeTV",
                "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data), "-jobs", "3",
                "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + SEED, "-only-testing:" + PERSON["TV_TEST"], "-resultBundlePath", str(args.result_bundle),
            ], env=env, check=True)
        finally:
            relay.shutdown()
            thread.join()
            final = state()
            args.receipt.write_text(json.dumps(final, indent=2) + "\n")
            relay.released.set()
        results = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                      "--path", str(args.result_bundle)]))
        assert (results["passedTests"], results["failedTests"], results["skippedTests"]) == (2, 0, 0)
        sync = final["sortSync"]
        assert sync["donorWrites"] == sync["held"] == 1 and sync["denied"] == (0 if args.stale_only else 1)
        assert sync["donorGlobal"] == INHERITED and sync["resolvedTV"] == HELD and sync["released"]
        assert sync["peerUnchanged"] and sync["ownerUnchanged"] and not sync["deviceWrites"]
        assert not sync["scopeRejections"] and sync["verifiedPeerFilmography"] == 1
        assert final["wrongScope"] == 0 and not final["writes"] and not final["playback"]
        assert sum(row["path"] == RESOLVED_TV for row in sync["reads"]) == (1 if args.stale_only else 3)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("moonbase_archive", type=Path)
    parser.add_argument("device")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--stale-only", action="store_true", help="Rerun only profile-switch protection after a completed import check.")
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a new signed result bundle.")
    with PERSON["stock_server"](args.moonbase_archive) as address:
        run(address, PERSON["prepare"](address, enables_moonbase=True, signed_in_peer=True), args)


if __name__ == "__main__":
    main()
