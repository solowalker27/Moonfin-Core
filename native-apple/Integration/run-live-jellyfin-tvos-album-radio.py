#!/usr/bin/env python3
"""Verify Siri Album Radio using the ordinary stock Jellyfin music fixture."""

import argparse
from contextlib import ExitStack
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
RADIO = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-album-radio.py"))
SEED = "MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVJellyfinSyncPlayGuest"
TEST = ("MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/"
        "testAppleTVPresentsStockAlbumRadioAndAwaitsTheExactNaturalPredecessorStop")


class TVRadioRelay(RADIO["RadioRelay"]):
    def exchange(self):
        if self.path != "/fixture/refuse-radio-read":
            return super().exchange()
        if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
            return self.reply(404)
        with self.server.lock:
            self.server.refuse_radio_read = True
        return self.reply(200, json.dumps(self.server.snapshot()).encode())

    def request_rejection(self, path, query, payload):
        fixture = self.server
        if self.command == "GET" and path == fixture.radio_details_path and self.authorized():
            with fixture.lock:
                refused = fixture.refuse_radio_read
                fixture.refuse_radio_read = False
            if refused:
                return 403
        return super().request_rejection(path, query, payload)

    do_GET = do_POST = do_HEAD = do_PUT = do_DELETE = do_PATCH = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--resources", type=Path, required=True)
    options = parser.parse_args()
    os.environ["MOONFIN_TEST_STOCK_RESOURCES"] = str(options.resources)
    with ExitStack() as cleanup:
        address, viewer_id, password, receipt = RADIO["stock"](cleanup)
        connection = RADIO["LEAVE"]["LIVE"]["Jellyfin"](address)
        auth = connection.request("/Users/AuthenticateByName", "POST",
                                  {"Username": RADIO["VIEWER"], "Pw": password})
        assert auth["User"]["Id"] == viewer_id and not auth["User"]["Policy"]["IsAdministrator"]
        token = auth["AccessToken"]

        server = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), TVRadioRelay))
        server.receipt, server.viewer_id = receipt, viewer_id
        receipt["viewerID"] = viewer_id
        receipt["stockPort"], receipt["relayPort"] = urlsplit(address).port, server.server_port
        receipt["signedIn"].append(auth["User"]["Name"])
        server.upstream, server.fixture_key, server.tokens = urlsplit(address), secrets.token_urlsafe(24), {token}
        server.lock, server.release_stop, server.release_mix = Lock(), Event(), Event()
        server.phase, server.refuse_held_stop, server.hold_mix = "allow", False, False
        server.refuse_radio_read = False
        server.radio_details_path = f"/Users/{viewer_id}/Items/{receipt['radio']['id']}"

        def snapshot():
            with server.lock:
                return json.loads(json.dumps(receipt))

        server.snapshot = snapshot
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(server.shutdown)
        cleanup.callback(server.release_stop.set)
        cleanup.callback(server.release_mix.set)
        endpoint = f"http://127.0.0.1:{server.server_port}"
        environment = dict(os.environ, TEST_RUNNER_MOONFIN_STOCK_ALBUM_RADIO_URL=endpoint,
                           TEST_RUNNER_MOONFIN_STOCK_ALBUM_RADIO_KEY=server.fixture_key,
                           TEST_RUNNER_MOONFIN_STOCK_ALBUM_RADIO_USER_ID=viewer_id,
                           TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_URL=endpoint,
                           TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_USER=viewer_id,
                           TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_TOKEN=token)
        print(f"Stock Jellyfin {receipt['version']}, ports {receipt['stockPort']}/{receipt['relayPort']}", flush=True)
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV", "-destination", "id=" + options.device,
                "-derivedDataPath", str(options.derived_data.resolve()), "-resultBundlePath", str(options.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + SEED, "-only-testing:" + TEST,
            ], env=environment, check=True)
        finally:
            options.receipt.write_text(json.dumps(snapshot(), indent=2) + "\n")

    summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                 "--path", str(options.result_bundle.resolve())]))
    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)


if __name__ == "__main__":
    main()
