#!/usr/bin/env python3
"""Verify deliberate Apple TV Home Refresh against an ordinary stock Jellyfin viewer."""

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
from threading import Lock, Thread
from urllib.parse import parse_qs, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
HOME = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-home-recovery.py"))
BROWSE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinTVHomeRefreshViewer"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinTVExplicitHomeRefreshKeepsTheViewerAndResume"
AUTOMATIC_UI = ("MoonfinNativeTVUITests/NativeMediaBarUITests/"
                "testStockJellyfinTVHomeRecoversOnlyWithTheActiveViewerAtHome")
BOOKMARK_TICKS = 180_000_000


class TVRefreshRelay(HOME["Relay"], BROWSE["TVLibraryCardPlaybackRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def exchange(self):
        path = urlsplit(self.path).path
        playback = path.startswith(("/Videos/", "/Sessions/Playing")) or path.endswith("/PlaybackInfo")
        if playback:
            return BROWSE["TVLibraryCardPlaybackRelay"].exchange(self)
        return super().exchange()

    do_GET = exchange
    do_HEAD = exchange
    do_POST = exchange
    do_DELETE = exchange

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        query = {key.lower(): values for key, values in parse_qs(route.query).items()}
        if route.path == "/UserItems/Resume" and query.get("mediatypes") == ["Video"]:
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            authorized = bool(token and token[1] in self.fixture.app_tokens
                              and query.get("userid", [self.fixture.viewer_id]) == [self.fixture.viewer_id])
            items = json.loads(body)["Items"] if status == 200 else []
            with self.server.lock:
                self.server.receipt["resume"].append(dict(
                    authorized=authorized, status=status, ids=[item["Id"] for item in items],
                    ticks=[item.get("UserData", {}).get("PlaybackPositionTicks") for item in items],
                ))
        if self.command in {"POST", "DELETE"} and (route.path.startswith(("/UserPlayedItems", "/UserFavoriteItems"))
                                                  or route.path.endswith("/UserData")):
            with self.server.lock:
                self.server.receipt["writes"].append(dict(method=self.command, status=status))
        if route.path.startswith("/fixture/") and status == 200 and body:
            with self.server.lock:
                body = json.dumps({**json.loads(body), **self.server.receipt}).encode()
        try:
            return BROWSE["TVLibraryCardPlaybackRelay"].reply(self, status, body, content_type, headers)
        except (BrokenPipeError, ConnectionResetError):
            return None


def ordinary_user(admin, base_url, name):
    password = secrets.token_urlsafe(18)
    user = admin.request("/Users/New", "POST", {"Name": name, "Password": password})
    client = HOME["DVR"]["Jellyfin"](base_url)
    login = client.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
    assert user["Id"] == login["User"]["Id"] and not login["User"]["Policy"]["IsAdministrator"]
    client.authorization += ', Token="' + login["AccessToken"] + '"'
    return client, user["Id"], password


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--automatic", action="store_true", help="Verify real connection loss and foreground TV Home recovery.")
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-stock-tv-home-refresh-") as temporary:
        root = Path(temporary)
        for part in ("media", "config", "cache"):
            (root / part).mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-tv-home-refresh",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            admin = HOME["DVR"]["Jellyfin"](address)
            HOME["DVR"]["initialize_server"](admin, secrets.token_urlsafe(18))
            username = "TV Home Refresh Viewer"
            viewer, viewer_id, password = ordinary_user(admin, address, username)
            peer, peer_id, _ = ordinary_user(admin, address, "TV Home Refresh Peer")
            movies = HOME["arrange_movies"](root, admin, viewer, viewer_id)
            fixture = HOME["Fixture"](urlsplit(address), viewer, viewer_id, movies)
            peer.seed_resume_bookmark(fixture.healthy, peer_id)
            library, = viewer.request(f"/Users/{viewer_id}/Views")["Items"]
            endpoint = f"/Users/{viewer_id}/Items"
            peer_endpoint = f"/Users/{peer_id}/Items"
            version = viewer.request("/System/Info/Public")["Version"]
            assert version.startswith("12.4")
            stock = dict(username=username, viewer=viewer_id, version=version, library=library["Id"],
                         old=fixture.old["Id"], new=fixture.new["Id"], healthy=fixture.healthy["Id"],
                         source=fixture.new["MediaSources"][0]["Id"], bookmark=BOOKMARK_TICKS)

            def readback():
                old = viewer.request(f"{endpoint}/{stock['old']}")["UserData"]
                new = viewer.request(f"{endpoint}/{stock['new']}")["UserData"]
                neighbor = peer.request(f"{peer_endpoint}/{stock['healthy']}")["UserData"]
                return dict(ownerOldPlayed=old["Played"], ownerNewTicks=new["PlaybackPositionTicks"],
                            ownerNewPlayed=new["Played"], peerTicks=neighbor["PlaybackPositionTicks"],
                            peerPlayed=neighbor["Played"])

            print(f"Stock Jellyfin {version} verified an ordinary viewer's initial bookmark and the separate peer bookmark.", flush=True)
            with ThreadingHTTPServer(("127.0.0.1", 0), TVRefreshRelay) as relay:
                relay.fixture = fixture
                relay.upstream = fixture.upstream
                relay.viewer_id = viewer_id
                relay.tokens = fixture.app_tokens
                relay.lock = Lock()
                relay.receipt = dict(resume=[], transport=[], writes=[])
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                prefix = "TEST_RUNNER_MOONFIN_TV_HOME_REFRESH_"
                environment = dict(os.environ, **{
                    prefix + "STOCK": json.dumps(stock), prefix + "PASSWORD": password,
                    prefix + "URL": f"http://127.0.0.1:{relay.server_port}", prefix + "KEY": fixture.key,
                })
                try:
                    status = subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                        "-derivedDataPath", str(args.derived_data.resolve()),
                        "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                        "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", "-only-testing:" + HOST,
                        "-only-testing:" + (AUTOMATIC_UI if args.automatic else UI),
                    ], env=environment).returncode
                    if status == 0:
                        summary = json.loads(subprocess.check_output([
                            "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
                        ]))
                        assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
                        actual = readback()
                        assert actual["ownerOldPlayed"] and actual["ownerNewTicks"] > BOOKMARK_TICKS
                        assert actual["peerTicks"] == BOOKMARK_TICKS and not actual["peerPlayed"]
                finally:
                    relay.shutdown()
                    thread.join()
                    args.receipt.write_text(json.dumps({
                        "stock": stock, "counts": fixture.counts, "readback": readback(), **relay.receipt,
                    }, indent=2) + "\n")
        finally:
            subprocess.check_output(["docker", "stop", container])
    return status


if __name__ == "__main__":
    raise SystemExit(main())
