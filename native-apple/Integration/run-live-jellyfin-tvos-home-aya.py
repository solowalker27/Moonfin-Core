#!/usr/bin/env python3
"""Exercise the focused Aya Media Bar with real stock Jellyfin art and playback."""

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
import time
from urllib.parse import urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
SCRIPTS = NATIVE / "Integration"
DVR = runpy.run_path(str(SCRIPTS / "run-live-jellyfin-dvr.py"))
LIBRARY = runpy.run_path(str(SCRIPTS / "run-live-jellyfin-library-browse-search.py"))
ARTWORK = runpy.run_path(str(SCRIPTS / "run-dvr-saved-shelves-fixture.py"))["primary_png"]
IMAGE = "ghcr.io/jellyfin/jellyfin:12.4"
USERNAME = "aya-fixture-viewer"
FEATURED = "Aya Featured Library"
OTHER = "Aya Other Library"
BOOKMARK = 180_000_000
MOVIES = (
    ("first", "Aya First Light", "2025-10-04", (39, 175, 100)),
    ("second", "Aya Evening Harbour", "2025-09-02", (40, 80, 220)),
    ("outside", "Aya Outside Library", "2025-12-01", (221, 45, 48)),
)
HOST_TEST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinHomeAyaViewer"
UI_TEST = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinAyaRemoteMovesTheFocusedArtworkAndOpensTheSelectedTitle"


def media(root):
    clip = root / "fixture.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=navy:s=320x180:r=24:d=120",
        "-f", "lavfi", "-i", "anullsrc=channel_layout=stereo:sample_rate=48000", "-shortest", "-c:v", "libx264",
        "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart", str(clip),
    ], check=True)
    for key, title, premiere, color in MOVIES:
        folder = root / "media" / ("outside" if key == "outside" else "featured") / f"{title} (2025)"
        folder.mkdir(parents=True)
        os.link(clip, folder / f"{folder.name}.mp4")
        (folder / f"{folder.name}.nfo").write_text(
            f"<movie><title>{title}</title><year>2025</year><premiered>{premiere}</premiered>"
            f"<plot>{title} stock fixture synopsis.</plot></movie>\n"
        )
        (folder / "fanart.png").write_bytes(ARTWORK(color))
        (folder / "poster.png").write_bytes(ARTWORK(color))


def prepare(address):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    if not version.startswith("12.4"):
        raise RuntimeError(f"Expected stock Jellyfin 12.4, got {version}.")
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": USERNAME, "Password": password})
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": USERNAME, "Pw": password})
    if login["User"]["Policy"]["IsAdministrator"]:
        raise RuntimeError("The app must use the ordinary stock viewer.")
    viewer_id = login["User"]["Id"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    config = admin.request("/System/Configuration")
    config["MinResumeDurationSeconds"] = 0
    admin.request("/System/Configuration", "POST", config)
    admin.add_library(FEATURED, "movies", "/media/featured")
    admin.add_library(OTHER, "movies", "/media/outside")
    admin.request("/Library/Refresh", "POST")
    for _ in range(48):
        libraries = {row["Name"]: row["Id"] for row in viewer.request(f"/Users/{viewer_id}/Views")["Items"]}
        if FEATURED in libraries and OTHER in libraries:
            query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "Fields": "MediaSources,Overview",
                               "SortBy": "PremiereDate", "SortOrder": "Descending"})
            selected = viewer.request(f"/Users/{viewer_id}/Items?ParentId={libraries[FEATURED]}&{query}")["Items"]
            outside = viewer.request(f"/Users/{viewer_id}/Items?ParentId={libraries[OTHER]}&{query}")["Items"]
            if ([row["Name"] for row in selected] == [entry[1] for entry in MOVIES[:2]]
                    and [row["Name"] for row in outside] == [MOVIES[2][1]]
                    and all(row.get("BackdropImageTags") and row.get("MediaSources") for row in selected)):
                break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the exact ordered library, backdrop tags and playable sources.")
    bookmark_route = f"/UserItems/{selected[1]['Id']}/UserData"
    viewer.request(bookmark_route, "POST", {"PlaybackPositionTicks": BOOKMARK})
    if viewer.request(bookmark_route)["PlaybackPositionTicks"] != BOOKMARK:
        raise RuntimeError("Stock Jellyfin did not retain the ordinary viewer's authored bookmark.")
    stock = {"version": version, "library": libraries[FEATURED], "viewer": viewer_id, "outside": outside[0]["Id"],
             "bookmark": BOOKMARK, "movies": [
                 {"id": row["Id"], "title": row["Name"], "source": row["MediaSources"][0]["Id"],
                  "backdrop": row["BackdropImageTags"][0], "synopsis": row["Overview"]} for row in selected]}
    return stock, password


class AyaRelay(LIBRARY["TVLibraryCardPlaybackRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if self.command != "GET":
            return
        kind = None
        if (path.lower().endswith("/items") and query.get("parentid") == self.server.stock["library"]
                and query.get("sortby") == "PremiereDate" and query.get("enableimagetypes") == "Primary,Backdrop,Logo,Banner"):
            kind, subject = "featured", query["parentid"]
        elif match := re.fullmatch(r"/(?:Users/[^/]+/)?Items/([^/]+)", path):
            kind, subject = "details", match[1]
        elif match := re.fullmatch(r"/Items/([^/]+)/Images/Backdrop/0", path):
            kind, subject = "artwork", match[1]
        if kind:
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            authorized = (token[1] if token else query.get("api_key") or query.get("apikey")) in self.server.tokens
            with self.server.lock:
                self.server.receipt[kind].append({"item": subject, "status": status, "authorized": authorized,
                                                  "tag": query.get("tag")})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated Apple TV simulator ID.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-stock-aya-") as temporary:
        root = Path(temporary)
        for part in ("media", "config", "cache"):
            (root / part).mkdir()
        media(root)
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096", "--label", "org.moonfin.fixture=stock-tvos-aya",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache", IMAGE,
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = prepare(address)
            print(json.dumps(stock), flush=True)
            with ThreadingHTTPServer(("127.0.0.1", 0), AyaRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = stock["viewer"]
                relay.stock = stock
                relay.tokens = set()
                relay.lock = Lock()
                relay.receipt = {"transport": [], "featured": [], "details": [], "artwork": []}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                environment = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_TV_HOME_AYA_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_TV_HOME_AYA_USERNAME": USERNAME,
                    "TEST_RUNNER_MOONFIN_TV_HOME_AYA_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_TV_HOME_AYA_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_HOME_AYA_STOCK": json.dumps(stock),
                })
                try:
                    result = subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNativeTV",
                        "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data.resolve()),
                        "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                        "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", "-only-testing:" + HOST_TEST, "-only-testing:" + UI_TEST,
                    ], env=environment).returncode
                    if result == 0:
                        summary = json.loads(subprocess.check_output([
                            "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
                        ]))
                        assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
                finally:
                    with relay.lock:
                        args.receipt.write_text(json.dumps({"stock": stock, **relay.receipt}, indent=2) + "\n")
                    relay.shutdown()
                    thread.join()
        finally:
            subprocess.check_output(["docker", "stop", container])
    return result


if __name__ == "__main__":
    raise SystemExit(main())
