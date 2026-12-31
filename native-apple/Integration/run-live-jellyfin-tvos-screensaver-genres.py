#!/usr/bin/env python3
"""Verify the signed Apple TV Jellyfin screensaver genre picker with real stock artwork."""

import argparse
from contextlib import closing
from http.client import HTTPConnection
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
from urllib.parse import parse_qs, urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
SCRIPTS = NATIVE / "Integration"
AYA = runpy.run_path(str(SCRIPTS / "run-live-jellyfin-tvos-home-aya.py"))
LIBRARY = AYA["LIBRARY"]
DVR = AYA["DVR"]
ARTWORK = AYA["ARTWORK"]
USERNAME = "screensaver-genres-viewer"
PEER = "screensaver-genres-peer"
OWN_LIBRARY = "Screensaver Viewer Films"
PEER_LIBRARY = "Screensaver Private Films"
MOVIES = (
    ("excluded", "South Head", "Sharp, Dread", (182, 40, 46)),
    ("survivor", "Garden Walk", "Sharp", (35, 160, 92)),
    ("legacy", "Old Archive", "Archive Noir", (40, 80, 172)),
    ("peer", "Private Terrace", "Private Glade", (152, 55, 190)),
)
HOST_TEST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinScreensaverGenreViewer"
CONTRACT_TEST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testLiteralGenreChoicesPreserveLegacyTextAndExcludeOnlyTheExactLabel"
UI_TEST = "MoonfinNativeTVUITests/ScreensaverUITests/testStockJellyfinSiriScreensaverGenreChoicesFilterExactPreviewArtwork"


def make_media(root):
    clip = root / "fixture.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=navy:s=320x180:r=24:d=2",
        "-f", "lavfi", "-i", "anullsrc=channel_layout=stereo:sample_rate=48000", "-shortest", "-c:v", "libx264",
        "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart", str(clip),
    ], check=True)
    for key, title, genre, color in MOVIES:
        folder = root / "media" / ("peer" if key == "peer" else "viewer") / f"{title} (2025)"
        folder.mkdir(parents=True)
        os.link(clip, folder / f"{folder.name}.mp4")
        (folder / f"{folder.name}.nfo").write_text(
            f"<movie><title>{title}</title><year>2025</year><genre>{genre}</genre><mpaa>PG</mpaa></movie>\n"
        )
        (folder / "fanart.png").write_bytes(ARTWORK(color))


def genre_params(user):
    return {"UserId": user, "Recursive": "true", "SortBy": "SortName",
            "SortOrder": "Ascending", "IncludeItemTypes": "Movie,Series"}


def prepare(address):
    admin = DVR["Jellyfin"](address)
    administrator = DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    assert version.startswith("12.4"), version
    admin.add_library(OWN_LIBRARY, "movies", "/media/viewer")
    admin.add_library(PEER_LIBRARY, "movies", "/media/peer")
    libraries = {item["Name"]: item["Id"] for item in admin.request(f"/Users/{administrator}/Views")["Items"]}

    def sign_in(username, library):
        password = secrets.token_urlsafe(18)
        user = admin.request("/Users/New", "POST", {"Name": username, "Password": password})
        policy = user["Policy"]
        policy.update(EnableAllFolders=False, EnabledFolders=[libraries[library]])
        admin.request(f"/Users/{user['Id']}/Policy", "POST", policy)
        client = DVR["Jellyfin"](address)
        login = client.request("/Users/AuthenticateByName", "POST", {"Username": username, "Pw": password})
        assert not login["User"]["Policy"]["IsAdministrator"]
        assert login["User"]["Id"] == user["Id"]
        client.authorization += ', Token="' + login["AccessToken"] + '"'
        return client, user["Id"], password

    viewer, viewer_id, password = sign_in(USERNAME, OWN_LIBRARY)
    peer, peer_id, _ = sign_in(PEER, PEER_LIBRARY)
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie,Series",
                       "Fields": "Genres,BackdropImageTags,OfficialRating", "Limit": "60"})
    admin.request("/Library/Refresh", "POST")
    for _ in range(50):
        visible = {row["Name"]: row for row in viewer.request(f"/Users/{viewer_id}/Items?" + query)["Items"]}
        private = {row["Name"]: row for row in peer.request(f"/Users/{peer_id}/Items?" + query)["Items"]}
        genres = {row["Name"]: row["Id"] for row in viewer.request("/Genres?" + urlencode(genre_params(viewer_id)))["Items"]}
        private_genres = {row["Name"] for row in peer.request("/Genres?" + urlencode(genre_params(peer_id)))["Items"]}
        if (set(visible) == {m[1] for m in MOVIES[:3]} and set(private) == {MOVIES[3][1]}
                and set(genres) == {m[2] for m in MOVIES[:3]} and private_genres == {MOVIES[3][2]}
                and all(row.get("BackdropImageTags") and row.get("Genres") for row in [*visible.values(), *private.values()])):
            break
        time.sleep(1)
    else:
        raise RuntimeError(f"Stock did not index the exact viewer films, genre names and backdrop tags: {list(visible)}, {list(private)}, {genres}.")
    stock = {"viewer": viewer_id, "peerViewer": peer_id, "genres": genres, "version": version}
    for key, title, genre, _ in MOVIES:
        item = (private if key == "peer" else visible)[title]
        assert item["Genres"] == [genre]
        tag = item["BackdropImageTags"][0]
        image = (peer if key == "peer" else viewer).request(f"/Items/{item['Id']}/Images/Backdrop/0?Tag={tag}")
        assert isinstance(image, bytes) and image
        stock[key] = {"id": item["Id"], "tag": tag}
    return stock, password


class ScreensaverRelay(LIBRARY["LibraryRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def authorized(self, query):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return (token[1] if token else query.get("api_key") or query.get("apikey")) in self.server.tokens

    def do_GET(self):
        route = urlsplit(self.path)
        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
        if (route.path != "/Genres" or query.get("sortby") != "SortName" or query.get("limit")
                or query.get("includeitemtypes") != "Movie,Series"):
            return super().exchange()
        server = self.server
        authorized = self.authorized(query) and query.get("userid") == server.viewer_id
        headers = {key: value for key, value in self.headers.items() if key.lower() not in {"host", "connection", "accept-encoding"}}
        with server.lock:
            denied = server.deny
        stock_names, visible_names = [], []
        data, status = b"{}", 403
        if authorized and not denied:
            with closing(HTTPConnection(server.upstream.hostname, server.upstream.port, timeout=15)) as connection:
                connection.request("GET", self.path, headers=headers)
                response = connection.getresponse()
                status, data = response.status, response.read()
            if status == 200:
                page = json.loads(data)
                stock_names = [item["Name"] for item in page["Items"]]
                # Keep the actual stock rows and total. Omit one existing row to exercise incomplete directories.
                page["Items"] = [item for item in page["Items"] if item["Name"] != "Archive Noir"]
                visible_names = [item["Name"] for item in page["Items"]]
                data = json.dumps(page).encode()
        with server.lock:
            server.receipt["genres"].append({"status": status, "authorized": authorized, "stockNames": stock_names,
                                             "visibleNames": visible_names})
        return self.reply(status, data)

    def do_POST(self):
        route = urlsplit(self.path)
        if route.path in {"/fixture/deny", "/fixture/partial", "/fixture/watch-art"}:
            if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            with self.server.lock:
                if route.path == "/fixture/watch-art":
                    self.server.watch_art = True
                else:
                    self.server.deny = route.path == "/fixture/deny"
                state = json.dumps(self.server.receipt).encode()
            return self.reply(200, state)
        return super().exchange()

    def do_DELETE(self):
        return self.exchange()

    def observe_response(self, path, query, body, status):
        with self.server.lock:
            if path.startswith(("/Sessions/Playing", "/Videos/")) or path.endswith("/PlaybackInfo"):
                self.server.receipt["transport"].append(path)
            elif self.command not in {"GET", "HEAD"} and path not in {"/Users/AuthenticateByName", "/Sessions/Capabilities/Full"}:
                self.server.receipt["writes"].append(path)
            elif self.server.watch_art and (match := re.fullmatch(r"/Items/([^/]+)/Images/Backdrop/0", path)):
                self.server.receipt["watchedArtwork"].append({"item": match[1], "tag": query.get("tag"), "status": status,
                                                             "authorized": self.authorized(query)})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated slim Apple TV simulator ID.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-stock-tv-screensaver-genres-") as temporary:
        root = Path(temporary)
        for directory in ("media", "config", "cache"):
            (root / directory).mkdir()
        make_media(root)
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-tv-screensaver-genres",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache", AYA["IMAGE"],
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            print(f"Screensaver genre fixture container={container} stockPort={urlsplit(address).port}", flush=True)
            stock, password = prepare(address)
            with ThreadingHTTPServer(("127.0.0.1", 0), ScreensaverRelay) as relay:
                print(f"Screensaver genre fixture relayPort={relay.server_port}", flush=True)
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id, relay.tokens = stock["viewer"], set()
                relay.lock = Lock()
                relay.deny = relay.watch_art = False
                relay.receipt = {key: [] for key in ("genres", "watchedArtwork", "writes", "transport")}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                parameters = {"URL": f"http://127.0.0.1:{relay.server_port}", "USERNAME": USERNAME,
                              "PASSWORD": password, "KEY": relay.fixture_key, "STOCK": json.dumps(stock)}
                environment = dict(os.environ, **{"TEST_RUNNER_MOONFIN_TV_SCREENSAVER_GENRES_" + key: value
                                                  for key, value in parameters.items()})
                try:
                    status = subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNativeTV",
                        "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data.resolve()),
                        "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                        "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                        "-only-testing:" + HOST_TEST, "-only-testing:" + CONTRACT_TEST, "-only-testing:" + UI_TEST,
                    ], env=environment).returncode
                    if status == 0:
                        summary = json.loads(subprocess.check_output([
                            "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
                        ]))
                        assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (3, 0, 0)
                finally:
                    with relay.lock:
                        args.receipt.write_text(json.dumps({"stock": stock, "fixtureContainer": container,
                                                            "fixtureStockPort": relay.upstream.port,
                                                            "fixtureRelayPort": relay.server_port,
                                                            **relay.receipt}, indent=2) + "\n")
                    relay.shutdown()
                    thread.join()
        finally:
            subprocess.check_output(["docker", "stop", container])
    return status


if __name__ == "__main__":
    raise SystemExit(main())
