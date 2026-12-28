#!/usr/bin/env python3
"""Verify the Apple TV Home Favorites gate with ordinary stock Jellyfin viewers."""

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
STUDIOS = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-studio-row.py"))
GENRES = STUDIOS["GENRES"]
JELLYFIN = STUDIOS["DVR"]["Jellyfin"]
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinFavoriteRowViewers"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoriteRowsGateKeepsTheSavedShelvesAndLibrary"
ANCHOR_GENRE = "Quiet Anchor Fiction"
ACTOR_SERIES = "Paging Next Up Series 00"
PEER_SERIES = "Peer Shore Series"


class FavoritesRelay(STUDIOS["StudioRelay"]):
    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
        if self.command == "GET" and route.path.endswith("/Items") and (
            query.get("isfavorite", "").lower() == "true" or "IsFavorite" in query.get("filters", "").split(",")
        ):
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            with self.server.lock:
                user = self.server.viewer_tokens.get(token[1]) if token else None
                role = "primary" if user == self.server.viewer_id else "peer" if user == self.server.peer_id else "unknown"
                limit = int(query.get("limit", "0"))
                self.server.receipt["favorites"].append({
                    "role": role,
                    "event": "shelf" if limit == 18 else "library",
                    "authorized": user is not None and route.path == f"/Users/{user}/Items",
                    "status": status, "types": query.get("includeitemtypes"), "limit": limit,
                    "sort": query.get("sortby"), "recursive": query.get("recursive"),
                    "ids": [item["Id"] for item in json.loads(body)["Items"]] if status == 200 else [],
                })
        return super().reply(status, body, content_type, headers)


def make_media(root):
    STUDIOS["make_media"](root, selection=False)
    anchor, = root.glob("media/manual/Paging Resume Movie 00 (2025)/*.nfo")
    anchor.write_text(anchor.read_text().replace("</movie>", f"<genre>{ANCHOR_GENRE}</genre></movie>"))
    show = root / "media" / "shows" / f"{PEER_SERIES} (2025)"
    season = show / "Season 01"
    season.mkdir(parents=True)
    (show / "tvshow.nfo").write_text(f"<tvshow><title>{PEER_SERIES}</title><year>2025</year></tvshow>\n")
    source, = root.glob("media/shows/Paging Next Up Series 00 (2025)/Season 01/*S01E01.mp4")
    target = season / f"{PEER_SERIES} S01E01"
    os.link(source, target.with_suffix(".mp4"))
    target.with_suffix(".nfo").write_text(
        "<episodedetails><title>Peer Shore Premiere</title><season>1</season><episode>1</episode>"
        "<aired>2025-02-01</aired></episodedetails>\n"
    )


def seed(address):
    stock, password, peer_password, read_bookmark = STUDIOS["seed"](address, selection=False)

    def sign_in(name, password, viewer, role):
        client = JELLYFIN(address)
        # Keep the seed client’s server-issued token valid for its independent bookmark readback.
        client.authorization = client.authorization.replace('DeviceId="moonfin-fixture"',
                                                            f'DeviceId="moonfin-favorite-proof-{role}"')
        login = client.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
        assert login["User"]["Id"] == viewer and not login["User"]["Policy"]["IsAdministrator"]
        client.authorization += ', Token="' + login["AccessToken"] + '"'
        return client

    primary = sign_in(stock["username"], password, stock["viewer"], "primary")
    peer = sign_in(stock["peerName"], peer_password, stock["peer"], "peer")
    query_items = GENRES["query_items"]
    actor_items = {item["Name"]: item["Id"] for item in query_items(primary, stock["viewer"], IncludeItemTypes="Movie,Series")}
    peer_items = {item["Name"]: item["Id"] for item in query_items(peer, stock["peer"], IncludeItemTypes="Movie,Series")}
    primary_favorites = [stock["target"], actor_items[ACTOR_SERIES]]
    peer_favorites = [stock["deniedItem"], peer_items[PEER_SERIES]]
    assert set(primary_favorites).isdisjoint(peer_favorites)
    assert stock["deniedItem"] not in actor_items.values() and stock["target"] not in peer_items.values()
    for client, viewer_id, ids in ((primary, stock["viewer"], primary_favorites), (peer, stock["peer"], peer_favorites)):
        for item in ids:
            client.request(f"/UserFavoriteItems/{item}", "POST")
        assert {item["Id"] for item in query_items(client, viewer_id, Filters="IsFavorite",
                                               IncludeItemTypes="Movie,Series")} == set(ids)

    primary_genre = next(genre["Id"] for genre in GENRES["query_genres"](primary, stock["viewer"], "Movie")
                         if genre["Name"] == ANCHOR_GENRE)
    peer_genre = next(genre["Id"] for genre in GENRES["query_genres"](peer, stock["peer"], "Movie")
                      if genre["Name"] == ANCHOR_GENRE)
    stock.update(genre=primary_genre, peerGenre=peer_genre, actorSeries=primary_favorites[1],
                 peerSeries=peer_favorites[1], primaryFavorites=primary_favorites, peerFavorites=peer_favorites,
                 anchorID=actor_items["Paging Resume Movie 00"])
    assert stock["anchorID"] == peer_items["Paging Resume Movie 00"]

    def verify():
        check = read_bookmark()
        for client, viewer_id, ids in ((primary, stock["viewer"], primary_favorites), (peer, stock["peer"], peer_favorites)):
            data = query_items(client, viewer_id, Filters="IsFavorite", IncludeItemTypes="Movie,Series")
            assert {item["Id"] for item in data} == set(ids)
        return {**check, "primaryFavoritesUnchanged": True, "peerFavoritesUnchanged": True}

    return stock, password, peer_password, verify


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated Apple TV simulator ID.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-stock-jellyfin-favorite-rows-") as temporary:
        root = Path(temporary)
        for part in ("media", "config", "cache"):
            (root / part).mkdir()
        make_media(root)
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-tv-favorite-rows",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password, peer_password, verify = seed(address)
            with ThreadingHTTPServer(("127.0.0.1", 0), FavoritesRelay) as relay:
                relay.upstream, relay.fixture_key = urlsplit(address), secrets.token_urlsafe(24)
                relay.viewer_id, relay.peer_id = stock["viewer"], stock["peer"]
                relay.tokens, relay.viewer_tokens = set(), {}
                relay.lock = Lock()
                relay.receipt = {key: [] for key in ("catalog", "favorites", "transport", "edl", "details", "shelves", "writes")}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                values = {
                    "URL": f"http://127.0.0.1:{relay.server_port}", "KEY": relay.fixture_key,
                    "PASSWORD": password, "PEER_PASSWORD": peer_password, "STOCK": json.dumps(stock),
                }
                environment = dict(os.environ, **{f"TEST_RUNNER_MOONFIN_TV_FAVORITE_ROWS_{key}": value for key, value in values.items()})
                readback = {}
                try:
                    status = subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNativeTV",
                        "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data.resolve()),
                        "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO",
                        "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                        "-only-testing:" + HOST, "-only-testing:" + UI,
                    ], env=environment).returncode
                    if status == 0:
                        report = json.loads(subprocess.check_output([
                            "xcrun", "xcresulttool", "get", "test-results", "summary",
                            "--path", str(args.result_bundle.resolve()),
                        ]))
                        assert (report["passedTests"], report["failedTests"], report["skippedTests"]) == (2, 0, 0)
                        readback = verify()
                finally:
                    with relay.lock:
                        args.receipt.write_text(json.dumps({"stock": stock, "readback": readback, **relay.receipt}, indent=2) + "\n")
                    relay.shutdown()
                    thread.join()
        finally:
            subprocess.check_output(["docker", "stop", container])
    return status


if __name__ == "__main__":
    raise SystemExit(main())
