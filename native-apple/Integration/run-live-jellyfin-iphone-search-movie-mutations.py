#!/usr/bin/env python3
"""Run iPhone or Apple TV Search Movie context mutations against disposable Jellyfin."""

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
from urllib.parse import urlsplit


NATIVE = Path(__file__).resolve().parents[1]
BROWSE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
DVR = BROWSE["DVR"]
UI = ("MoonfinNativeUITests/PlaybackInformationUITests/"
      "testStockJellyfinIPhoneSearchMovieContextUpdatesOnlyTheAuthorizedViewer")
TV_UI = ("MoonfinNativeTVUITests/MoonfinUITests/"
         "testStockJellyfinAppleTVSearchMovieContextUpdatesOnlyTheFocusedMovieForTheActiveViewer")
TV_SEED = ("MoonfinNativeTVTests/JellyfinTVSearchFixtureTests/"
           "testSeedStockJellyfinSearchCategoriesViewer")
ENDPOINTS = {"/UserFavoriteItems", "/UserPlayedItems"}


def prepare(root, address, *, search_person):
    administrator = DVR["Jellyfin"](address)
    DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
    config = administrator.request("/System/Configuration")
    config["MinResumeDurationSeconds"] = 0
    administrator.request("/System/Configuration", "POST", config)

    viewer, peer = (DVR["Jellyfin"](address) for _ in range(2))
    credentials = []
    for client, role in ((viewer, "viewer"), (peer, "peer")):
        name, password = f"search-mutation-{role}-" + secrets.token_hex(4), secrets.token_urlsafe(18)
        administrator.request("/Users/New", "POST", {"Name": name, "Password": password})
        client.authorization = client.authorization.replace('DeviceId="moonfin-fixture"', f'DeviceId="stock-search-{role}"')
        login = client.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
        assert not login["User"]["Policy"]["IsAdministrator"]
        client.authorization += ', Token="' + login["AccessToken"] + '"'
        if role == "viewer":
            credentials = (login["User"]["Id"], name, password)
        else:
            assert login["User"]["Id"] != credentials[0]

    movies = BROWSE["arrange_library_card_play"](root, administrator, viewer, credentials[0], search_person=search_person)
    target, adjacent = movies["FRESH"], movies["RESUME"]
    viewer.request(f"/UserFavoriteItems/{adjacent}", "POST")
    peer.request(f"/UserFavoriteItems/{target}", "POST")
    peer.request(f"/UserPlayedItems/{target}", "POST")

    def read(client, item):
        data = client.request(f"/UserItems/{item}/UserData")
        return dict(favorite=data["IsFavorite"], watched=data["Played"], position=data["PlaybackPositionTicks"])

    def snapshot():
        return dict(ownerAdjacent=read(viewer, adjacent), ownerOutside=read(viewer, movies["DECOY"]),
                    peerTarget=read(peer, target), ownerTarget=read(viewer, target))

    return administrator, credentials, movies, snapshot


class MovieMutationRelay(BROWSE["SearchMoviePlaybackRelay"]):
    do_DELETE = BROWSE["LibraryRelay"].exchange

    def exchange(self):
        if self.path == "/fixture/hold" and self.command == "POST":
            if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            self.server.released.clear()
            return self.reply(200, json.dumps(self.server.receipt).encode())
        return super().exchange()

    do_POST = exchange

    def catalog_rejection(self, path, query):
        status = super().catalog_rejection(path, query)
        if status is not None:
            return status
        server = self.server
        if (self.command == "GET" and path == f"/Users/{server.viewer_id}/Items/{server.adjacent}"
                and not server.released.is_set()):
            with server.lock:
                server.receipt["heldDetails"] += 1
            if not server.released.wait(timeout=24):
                return 504
        return None

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        endpoint, _, item = path.rpartition("/")
        if endpoint in ENDPOINTS and self.command in {"POST", "DELETE"}:
            authorized = self.authorized() and "userid" not in query
            with self.server.lock:
                self.server.receipt["writes"].append(dict(method=self.command, endpoint=endpoint, item=item,
                                                           status=status, authorized=authorized, stock=self.server.snapshot()))


def verify(receipt, movies):
    initial = receipt["initial"]
    assert initial["ownerTarget"] == dict(favorite=False, watched=False, position=0)
    assert initial["ownerAdjacent"] == dict(favorite=True, watched=False, position=180_000_000)
    assert initial["peerTarget"]["favorite"] and initial["peerTarget"]["watched"]
    assert receipt["final"] == initial
    assert not receipt["transport"] and receipt["wrongViewer"] == 0 and receipt["heldDetails"] == 1
    writes = receipt["writes"]
    assert len(writes) == 4
    assert [(write["endpoint"], write["method"]) for write in writes] == [
        ("/UserFavoriteItems", "POST"), ("/UserPlayedItems", "POST"),
        ("/UserFavoriteItems", "DELETE"), ("/UserPlayedItems", "DELETE"),
    ]
    for write, (favorite, watched) in zip(writes, ((True, False), (True, True), (False, True), (False, False))):
        assert write["item"] == movies["FRESH"] and write["authorized"] and 200 <= write["status"] < 300
        assert write["stock"] == {**initial, "ownerTarget": dict(favorite=favorite, watched=watched, position=0)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Dedicated simulator identifier.")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a fresh result bundle.")
    with TemporaryDirectory(prefix=f"moonfin-live-{args.platform}-search-movie-mutations-",
                            dir=args.receipt.resolve().parent) as temporary:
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
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            administrator, (owner, username, password), movies, snapshot = prepare(root, address, search_person=args.platform == "tvos")
            print("Stock Jellyfin " + administrator.request("/System/Info/Public")["Version"], flush=True)
            with ThreadingHTTPServer(("127.0.0.1", 0), MovieMutationRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = owner
                relay.owned, relay.other = movies["OWNED"], movies["OTHER"]
                relay.lock = Lock()
                relay.released = Event()
                relay.released.set()
                relay.tokens = set()
                relay.movie_ids = {movies[key] for key in ("FRESH", "RESUME", "DECOY")}
                relay.adjacent = movies["RESUME"]
                relay.snapshot = snapshot
                relay.receipt = dict(pages=[], heldPages=0, outsidePages=0, serverSearches=0, wrongViewer=0,
                                     details=[], writes=[], transport=[], heldDetails=0, initial=snapshot())
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                prefix = "TEST_RUNNER_MOONFIN_SEARCH_MOVIE_MUTATIONS_"
                values = {"URL": f"http://127.0.0.1:{relay.server_port}", "KEY": relay.fixture_key, "USER": username,
                          "PASSWORD": password, "TARGET": movies["FRESH"], "ADJACENT": movies["RESUME"]}
                env = dict(os.environ, **{prefix + key: value for key, value in values.items()})
                if args.platform == "tvos":
                    scheme, tests = "MoonfinNativeTV", (TV_SEED, TV_UI)
                    env.update({
                        prefix + "OUTSIDE": movies["DECOY"],
                        prefix + "PERSON": movies["SEARCH_PERSON"],
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_URL": values["URL"],
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_USERNAME": username,
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_PASSWORD": password,
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_VIEWER": owner,
                    })
                else:
                    scheme, tests = "MoonfinNative", (UI,)
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                        "-derivedDataPath", str(args.derived_data.resolve()), "-jobs", "3", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", "-destination", "id=" + args.device, "-parallel-testing-enabled", "NO",
                        *("-only-testing:" + test for test in tests), "-resultBundlePath", str(args.result_bundle.resolve()),
                    ], check=True, env=env)
                    summary = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
                    ]))
                    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
                finally:
                    relay.released.set()
                    relay.shutdown()
                    thread.join()
                    relay.receipt["final"] = snapshot()
                    args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
                verify(relay.receipt, movies)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
