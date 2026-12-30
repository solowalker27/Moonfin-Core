#!/usr/bin/env python3
"""Check iPhone mixed Favorites order against disposable Jellyfin and installed Moonbase."""

import argparse
from contextlib import contextmanager
from copy import deepcopy
from datetime import datetime, timezone
from hashlib import sha256
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock, Thread
from time import sleep
from urllib.parse import urlencode, urlsplit
from zipfile import ZipFile


NATIVE = Path(__file__).resolve().parents[1]
DVR = runpy.run_path(NATIVE / "Integration/run-live-jellyfin-dvr.py")
BROWSE = runpy.run_path(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py")
TEST = ("MoonfinNativeUITests/MoonbaseHomeSettingsUITests/"
        "testJellyfinMixedHomeOrderSynchronizesBothFavoriteShelves")
BUILTIN_TEST = ("MoonfinNativeUITests/MoonbaseHomeSettingsUITests/"
                "testJellyfinBuiltinHomeOrderRequiresAnOwnedMobileLayout")
VISIBILITY_TEST = ("MoonfinNativeUITests/MoonbaseHomeSettingsUITests/"
                   "testJellyfinHomeVisibilityImportsOnlyFreshOwnedMobileShelves")
PUBLISH_VISIBILITY_TEST = ("MoonfinNativeUITests/MoonbaseHomeSettingsUITests/"
                           "testJellyfinHomeVisibilityPublishesOnlyConfirmedOwnedShelfEdits")
ACTIVITY_ORDER_TEST = ("MoonfinNativeUITests/MoonbaseHomeSettingsUITests/"
                       "testJellyfinBuiltinHomeActivityOrderRequiresTheExactOwnedPair")
ADOPT_ORDER_TEST = ("MoonfinNativeUITests/MoonbaseHomeSettingsUITests/"
                    "testJellyfinCanAdoptOwnedMoonbaseOrderAfterMovingALocalShelf")
CONFIG = "/Plugins/8c5d0e91-4f2a-4b6d-9e3f-1a7c8d9e0f2b/Configuration"
RAW = "/Moonfin/Settings"
MOBILE = RAW + "/Profile/mobile"
FAVORITES = {"Movie": "Exact Mixed Stock Movie", "Series": "Exact Mixed Stock Show"}
CUSTOM = "custom_row_170"
TYPES = ["favoriteseries", CUSTOM, "favoritemovies"]
EXPECTED = [CUSTOM, "favoriteseries", "favoritemovies"]
PARAMS = {"id": "25"}
ACTIVITY_MODE = "mergeContinueWatchingNextUp"
ACTIVITY_BOOKMARK = 30_000_000


def activity_layout(order, merged):
    rows = [{"type": "future_fixture_layout", "order": 1, "enabled": False}]
    rows += [{"type": name, "order": rank, "enabled": not (merged and name == "nextup")}
             for name, rank in zip(order, (5, 12, 13))]
    return rows + [{"type": "collections", "order": 21, "enabled": False}]


SPLIT_ACTIVITY = activity_layout(["nextup", "favoritemovies", "resume"], False)
MERGED_ACTIVITY = activity_layout(["favoritemovies", "resume", "nextup"], True)
SHIFTED_ACTIVITY = activity_layout(["resume", "nextup", "favoritemovies"], True)


def canonical(value):
    return json.dumps(value, separators=(",", ":"), sort_keys=True)


def make_fixture(root, archive, builtins_only, activity_order=False):
    for name in ("config", "cache", "media"):
        (root / name).mkdir()
    plugin = root / "config/plugins/Moonfin"
    plugin.mkdir(parents=True)
    with ZipFile(archive) as package:
        if "Moonfin.Server.dll" not in package.namelist():
            raise RuntimeError("The package does not contain the Jellyfin Moonbase plugin.")
        package.extractall(plugin)

    # The installed plugin serves one synthetic cache entry through its real
    # custom row endpoint. No third-party list credential is needed.
    digest = sha256(canonical(PARAMS).encode()).hexdigest().upper()
    cache_key = f"tmdb:user_list:{digest}"
    entry = {"cachedAt": datetime.now(timezone.utc).isoformat(), "ratingsFilled": True,
             "items": [{"id": 25, "name": "Exact Cached Moonbase Pick", "type": "Movie", "providerIds": {"Tmdb": "25"}}]}
    data = root / "config/plugins/configurations/Moonfin"
    data.mkdir(parents=True)
    (data / "custom_rows_cache.json").write_text(canonical({cache_key + suffix: entry for suffix in ("", ":en", ":en-us")}))

    movie_name = FAVORITES["Movie"]
    movie = root / f"media/movies/{movie_name} (2025)"
    movie.mkdir(parents=True)
    genre = "<genre>Moonbase Order Fixture Genre</genre>" if builtins_only else ""
    (movie / f"{movie_name}.nfo").write_text(f"<movie><title>{movie_name}</title><year>2025</year>{genre}</movie>")
    media = movie / f"{movie_name}.mp4"
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=navy:s=160x90:r=24",
                    "-t", "12" if activity_order else "2", "-c:v", "libx264", "-pix_fmt", "yuv420p", str(media)], check=True)
    show_name = FAVORITES["Series"]
    show = root / f"media/shows/{show_name}"
    (show / "Season 01").mkdir(parents=True)
    (show / "tvshow.nfo").write_text(f"<tvshow><title>{show_name}</title></tvshow>")
    os.link(media, show / "Season 01" / f"{show_name} S01E01.mp4")
    if activity_order:
        os.link(media, show / "Season 01" / f"{show_name} S01E02.mp4")


def publish(client, name, fields):
    reply = client.request(f"{RAW}/Profile/{name}", "POST", {"profile": fields, "clientId": "fixture-peer-device"})
    assert any(key.lower() == "success" and value is True for key, value in reply.items())


def row_id(row):
    return row.get("pluginSection") or row["type"]


def bootstrap(address, builtins_only, visibility=False, activity_order=False, adopt_order=False):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    config = admin.request(CONFIG)
    known_keys = {key.lower(): key for key in config}
    if not builtins_only:
        config[known_keys.get("tmdbapikey", "TmdbApiKey")] = "synthetic-local-cache-fixture"
    config[known_keys.get("enablesettingssync", "EnableSettingsSync")] = True
    admin.request(CONFIG, "POST", config)
    if activity_order:
        general = admin.request("/System/Configuration")
        general["MinResumeDurationSeconds"] = 0
        admin.request("/System/Configuration", "POST", general)
    admin.add_library("Fixture Movies", "movies", "/media/movies")
    admin.add_library("Fixture Shows", "tvshows", "/media/shows")

    def viewer(name):
        password = secrets.token_urlsafe(18)
        admin.request("/Users/New", "POST", {"Name": name, "Password": password})
        client = DVR["Jellyfin"](address)
        login = client.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
        assert not login["User"]["Policy"]["IsAdministrator"]
        client.authorization += ', Token="' + login["AccessToken"] + '"'
        return client, login["User"]["Id"], password

    # The stock startup wizard seeds its own administrator named viewer.
    owner, owner_id, password = viewer("favorite-order-viewer")
    peer, peer_id, _ = viewer("favorite-order-peer")
    admin.request("/Library/Refresh", "POST")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie,Series"})
    for _ in range(45):
        media = owner.request(f"/Users/{owner_id}/Items?{query}")["Items"]
        selected = {item["Type"]: item["Id"] for item in media if FAVORITES.get(item["Type"]) == item["Name"]}
        if selected.keys() == FAVORITES.keys():
            break
        sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index both synthetic favorites.")
    for item in selected.values():
        owner.request(f"/UserFavoriteItems/{item}", "POST")
        assert owner.request(f"/Users/{owner_id}/Items/{item}")["UserData"]["IsFavorite"] is True
        assert peer.request(f"/Users/{peer_id}/Items/{item}")["UserData"]["IsFavorite"] is False
    if activity_order:
        for _ in range(30):
            episodes = owner.request(f"/Shows/{selected['Series']}/Episodes?UserId={owner_id}")["Items"]
            by_number = {item.get("IndexNumber"): item["Id"] for item in episodes}
            if {1, 2} <= by_number.keys():
                break
            sleep(1)
        else:
            raise RuntimeError("The disposable show's two stock episodes did not index.")
        owner.request(f"/UserPlayedItems/{by_number[1]}", "POST")
        owner.request(f"/UserItems/{selected['Movie']}/UserData", "POST", {
            "PlaybackPositionTicks": ACTIVITY_BOOKMARK, "IsFavorite": True, "LastPlayedDate": datetime.now(timezone.utc).isoformat()
        })
        resumed = owner.request("/UserItems/Resume?MediaTypes=Video")["Items"]
        next_up = owner.request(f"/Shows/NextUp?UserId={owner_id}")["Items"]
        assert [item["Id"] for item in resumed] == [selected["Movie"]]
        assert [item["Id"] for item in next_up] == [by_number[2]]

    ping = owner.request("/Moonfin/Ping")
    assert ping["installed"] and ping["settingsSyncEnabled"] and ping["tmdbAvailable"] != builtins_only
    print(f"Jellyfin {admin.request('/System/Info/Public')['Version']}, Moonbase {ping['version']}", flush=True)
    rows = [
        {"type": "favoriteseries", "order": 5, "enabled": True},
        {"type": "future_fixture_layout", "order": 9, "enabled": False},
        {"type": "none", "order": 15, "enabled": True, "kind": "pluginDynamic", "serverId": "custom",
         "pluginSource": "custom", "pluginSection": CUSTOM, "pluginDisplayText": "Exact Mixed Picks",
         "pluginAdditionalData": canonical({"source": "tmdb", "type": "user_list", "params": PARAMS})},
        {"type": "collections", "order": 21, "enabled": False},
        {"type": "favoritemovies", "order": 28, "enabled": True},
    ]
    if builtins_only:
        rows[2] = {"type": "genres", "order": 15, "enabled": True}
    if visibility:
        rows[0]["enabled"] = False
        rows[2]["enabled"] = None
        rows.append({"type": "recentlyreleased", "order": 39, "enabled": False})
    global_fields = {"hideHomeUnwatchedCount": False}
    if activity_order and not adopt_order:
        rows = SPLIT_ACTIVITY
        global_fields[ACTIVITY_MODE] = False
    if builtins_only:
        global_fields["homeSections"] = rows
    publish(owner, "global", global_fields)
    publish(owner, "tv", {"mediaBarItemCount": 7})
    mobile = {"mediaBarItemCount": 4}
    if not builtins_only:
        mobile["homeSections"] = rows
    if activity_order and not adopt_order:
        mobile["homeSections"] = rows
    publish(owner, "mobile", mobile)
    publish(peer, "mobile", {"mediaBarItemCount": 2, "homeSections": [{"type": "genres", "order": 2, "enabled": True}]})
    initial = owner.request(RAW)
    resolved = owner.request(RAW + "/Resolved/mobile")["homeSections"]
    layout = initial["global" if builtins_only else "mobile"]["homeSections"]
    assert layout == resolved
    assert [row_id(row) for row in layout] == [row_id(row) for row in rows]
    if visibility:
        assert layout[0]["enabled"] is False and layout[2].get("enabled") is None and layout[4]["enabled"] is True
    assert initial["mobile"]["mediaBarItemCount"] == 4 and initial["tv"]["mediaBarItemCount"] == 7
    if activity_order and not adopt_order:
        assert initial["mobile"].get(ACTIVITY_MODE) is None
        assert owner.request(RAW + "/Resolved/mobile")[ACTIVITY_MODE] is False
    elif builtins_only:
        assert initial["mobile"].get("homeSections") is None
        assert any(row["Name"] == "Moonbase Order Fixture Genre" for row in owner.request("/Genres?UserId=" + owner_id)["Items"])
    else:
        custom = owner.request("/Moonfin/CustomRows/Items?" + urlencode({"source": "tmdb", "type": "user_list",
                               "params": canonical(PARAMS), "language": "en-US"}))
        assert custom["success"] and [item["name"] for item in custom["items"]] == ["Exact Cached Moonbase Pick"]
    return owner, owner_id, password, peer, selected, initial


class Relay(BROWSE["LibraryRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        if status == 200 and urlsplit(self.path).path == "/Moonfin/CustomRows/Items":
            page = json.loads(body)
            if page.get("success") and [item["name"] for item in page.get("items", [])] == ["Exact Cached Moonbase Pick"]:
                with self.server.lock:
                    self.server.cached_custom_requests += 1
        return super().reply(status, body, content_type, headers)

    def exchange(self):
        route = urlsplit(self.path)
        server = self.server
        if route.path.startswith("/fixture/"):
            if self.headers.get("X-Moonfin-Favorite-Order-Key") != server.fixture_key:
                return self.reply(404)
            with server.lock:
                if route.path == "/fixture/race" and self.command == "POST":
                    server.race_in_reads = 2
                elif server.activity_order and route.path == "/fixture/activity-split" and self.command == "POST":
                    publish(server.owner, "mobile", {ACTIVITY_MODE: False, "homeSections": SPLIT_ACTIVITY})
                elif server.activity_order and route.path == "/fixture/activity-omitted" and self.command == "POST":
                    publish(server.owner, "mobile", {ACTIVITY_MODE: True, "homeSections": [
                        row for row in MERGED_ACTIVITY if row["type"] != "nextup"
                    ]})
                elif server.activity_order and route.path == "/fixture/activity-ambiguous" and self.command == "POST":
                    duplicate = {"type": "nextup", "order": 31, "enabled": False}
                    publish(server.owner, "mobile", {ACTIVITY_MODE: True, "homeSections": MERGED_ACTIVITY + [duplicate]})
                elif server.activity_order and route.path == "/fixture/activity-merged" and self.command == "POST":
                    publish(server.owner, "mobile", {ACTIVITY_MODE: True, "homeSections": MERGED_ACTIVITY})
                elif server.activity_order and route.path == "/fixture/activity-shifted" and self.command == "POST":
                    publish(server.owner, "mobile", {ACTIVITY_MODE: True, "homeSections": SHIFTED_ACTIVITY})
                elif route.path == "/fixture/own-mobile-layout" and self.command == "POST" and server.builtins_only:
                    publish(server.owner, "mobile", {"homeSections": server.original_layout})
                elif route.path == "/fixture/restore-visibility" and self.command == "POST" and server.visibility:
                    publish(server.owner, "mobile", {"homeSections": server.original_layout})
                elif route.path == "/fixture/restore-order" and self.command == "POST" and server.adopt_order:
                    publish(server.owner, "mobile", {"homeSections": server.original_layout})
                elif route.path == "/fixture/restore-and-lose-receipt" and self.command == "POST":
                    publish(server.owner, "mobile", {"homeSections": server.original_layout})
                    server.lose_receipt = True
                elif route.path != "/fixture/state" or self.command != "GET":
                    return self.reply(404)
                return self.reply(200, canonical(server.state()).encode())
        if route.path == RAW and self.command == "GET" and self.is_viewer(f"/Users/{server.viewer_id}/Items"):
            with server.lock:
                if server.race_in_reads:
                    server.race_in_reads -= 1
                    if not server.race_in_reads:
                        if server.activity_order:
                            publish(server.owner, "mobile", {ACTIVITY_MODE: False})
                        else:
                            edited = deepcopy(server.original_layout)
                            edited[1]["enabled"] = True
                            publish(server.owner, "mobile", {"homeSections": edited})
                        server.raced = True
                if server.lose_receipt and server.writes and not server.lost_receipt:
                    server.lost_receipt = True
                    return self.reply(503)
        return super().exchange()

    def request_rejection(self, path, query, body):
        server = self.server
        viewer_path = f"/Users/{server.viewer_id}/Items"
        if path.startswith("/Moonfin/") and not self.is_viewer(viewer_path):
            return 401
        if (server.visibility or server.adopt_order) and self.command == "POST" and path.startswith(RAW):
            with server.lock:
                server.attempts += 1
            return 422
        if server.publish_visibility and self.command == "POST" and path.startswith(RAW) and path != MOBILE:
            with server.lock:
                server.attempts += 1
            return 422
        if path != MOBILE or self.command != "POST":
            return None
        with server.lock:
            server.attempts += 1
            expected = {"clientId": "moonfin-native-apple", "profile": {"homeSections": server.expected_layout}}
            return None if server.attempts == 1 and json.loads(body) == expected else 422

    def observe_response(self, path, query, body, status):
        server = self.server
        with server.lock:
            if self.command == "POST" and path == MOBILE and status == 200:
                server.writes += 1
            if self.command == "GET" and status == 200 and path == f"/Users/{server.viewer_id}/Items" and self.is_viewer(path):
                if query.get("isfavorite", "").lower() == "true" or "IsFavorite" in query.get("filters", "").split(","):
                    server.stock_types.add(query.get("includeitemtypes"))
            if (server.activity_order or server.adopt_order) and self.is_viewer(f"/Users/{server.viewer_id}/Items"):
                if self.command == "GET" and status == 200:
                    if path == "/UserItems/Resume":
                        server.activity_shelves.add("Resume")
                    elif path == "/Shows/NextUp" and query.get("userid") == server.viewer_id:
                        server.activity_shelves.add("NextUp")
                if self.command in {"POST", "DELETE"} and (path.endswith("/UserData") or path.startswith((
                        "/Sessions/Playing", "/UserPlayedItems/", "/UserFavoriteItems/"))):
                    server.activity_mutations += 1

    do_GET = exchange
    do_POST = exchange


@contextmanager
def jellyfin(archive, builtins_only, activity_order=False):
    with TemporaryDirectory(prefix="moonfin-favorite-home-order-server-") as folder:
        root = Path(folder)
        make_fixture(root, archive, builtins_only, activity_order)
        arguments = ["docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096"]
        for name in ("config", "cache", "media"):
            mount = f"type=bind,source={root / name},target=/{name}"
            arguments.extend(["--mount", mount + (",readonly" if name == "media" else "")])
        container = subprocess.check_output(arguments + ["ghcr.io/jellyfin/jellyfin:12.4"], text=True).strip()
        print("Dedicated mixed Favorites Jellyfin container " + container, flush=True)
        try:
            port = subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            yield "http://" + port
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


def signed_case(address, stock, options):
    owner, owner_id, password, peer, selected, baseline = stock
    with ThreadingHTTPServer(("127.0.0.1", 0), Relay) as relay:
        builtins_only = options.builtins_only or options.visibility or options.publish_visibility or options.activity_order or options.adopt_order
        relay.upstream = urlsplit(address)
        relay.owner, relay.viewer_id = owner, owner_id
        relay.builtins_only, relay.visibility = builtins_only, options.visibility
        relay.publish_visibility = options.publish_visibility
        relay.activity_order = options.activity_order
        relay.adopt_order = options.adopt_order
        relay.original_layout = baseline["global" if builtins_only else "mobile"]["homeSections"]
        relay.expected_layout = deepcopy(relay.original_layout)
        if options.activity_order:
            relay.expected_layout = MERGED_ACTIVITY
        elif options.publish_visibility:
            relay.expected_layout[0]["enabled"] = True
            relay.expected_layout[4]["enabled"] = False
        elif not options.visibility and not options.adopt_order:
            earlier, later = 0, 2
            relay.expected_layout[earlier], relay.expected_layout[later] = relay.expected_layout[later], relay.expected_layout[earlier]
            relay.expected_layout[earlier]["order"], relay.expected_layout[later]["order"] = 5, 15
        relay.tokens, relay.stock_types = set(), set()
        relay.activity_shelves, relay.activity_mutations = set(), 0
        relay.lock = Lock()
        relay.fixture_key = secrets.token_urlsafe(20)
        relay.race_in_reads = relay.attempts = relay.writes = relay.cached_custom_requests = 0
        relay.lose_receipt = relay.lost_receipt = relay.raced = False
        peer_baseline = peer.request(RAW)

        def state():
            saved = owner.request(RAW)
            sections = saved["mobile"].get("homeSections") or []
            preserved = sections == relay.expected_layout and all(saved.get(key) == baseline.get(key) for key in ("global", "tv"))
            preserved = preserved and saved["mobile"]["mediaBarItemCount"] == baseline["mobile"]["mediaBarItemCount"]
            if options.activity_order:
                types = ["resume", "nextup", "favoritemovies"]
            else:
                types = ["favoriteseries", "genres", "favoritemovies"] if builtins_only else TYPES
            order = [row_id(row) for row in sorted(sections, key=lambda row: row["order"]) if row_id(row) in types]
            for kind, item in selected.items():
                assert owner.request(f"/Users/{owner_id}/Items/{item}")["UserData"]["IsFavorite"] is True, kind
            receipt = {"writes": relay.writes, "attempts": relay.attempts, "lostReceipt": relay.lost_receipt, "raced": relay.raced,
                    "cachedCustomRequests": relay.cached_custom_requests,
                    "ownerOrder": order, "preserved": preserved, "stockFavorites": sorted(relay.stock_types.intersection(FAVORITES)),
                    "peerUnchanged": peer.request(RAW) == peer_baseline}
            if options.visibility or options.publish_visibility:
                receipt["visibility"] = {row_id(row): json.dumps(row.get("enabled")) for row in sections}
            if options.activity_order:
                receipt.update(ownedMode=saved["mobile"].get(ACTIVITY_MODE),
                               resolvedMode=owner.request(RAW + "/Resolved/mobile").get(ACTIVITY_MODE),
                               activityShelves=sorted(relay.activity_shelves), activityMutations=relay.activity_mutations,
                               visibility={row_id(row): row.get("enabled") for row in sections},
                               movieBookmark=owner.request(f"/Users/{owner_id}/Items/{selected['Movie']}")["UserData"]["PlaybackPositionTicks"])
            if options.adopt_order:
                receipt.update(activityShelves=sorted(relay.activity_shelves), activityMutations=relay.activity_mutations,
                               movieBookmark=owner.request(f"/Users/{owner_id}/Items/{selected['Movie']}")["UserData"]["PlaybackPositionTicks"])
            return receipt

        relay.state = state
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        try:
            environment = dict(os.environ, **{
                "TEST_RUNNER_MOONFIN_FAVORITE_HOME_ORDER_URL": f"http://127.0.0.1:{relay.server_port}",
                "TEST_RUNNER_MOONFIN_FAVORITE_HOME_ORDER_PASSWORD": password,
                "TEST_RUNNER_MOONFIN_FAVORITE_HOME_ORDER_KEY": relay.fixture_key,
            })
            if options.adopt_order:
                test = ADOPT_ORDER_TEST
            elif options.activity_order:
                test = ACTIVITY_ORDER_TEST
            elif options.publish_visibility:
                test = PUBLISH_VISIBILITY_TEST
            elif options.visibility:
                test = VISIBILITY_TEST
            else:
                test = BUILTIN_TEST if builtins_only else TEST
            subprocess.run(["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNative",
                            "-destination", "id=" + options.device, "-derivedDataPath", str(options.derived_data),
                            "-resultBundlePath", str(options.result_bundle), "-jobs", "3", "-parallel-testing-enabled", "NO",
                            "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                            "-only-testing:" + test],
                           env=environment, check=True)
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", options.result_bundle,
            ]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (1, 0, 0)
            final = state()
            if options.visibility:
                assert final["writes"] == final["attempts"] == 0 and final["preserved"] and final["peerUnchanged"] and final["raced"]
            elif options.publish_visibility:
                assert final["writes"] == final["attempts"] == 1 and final["preserved"] and final["peerUnchanged"]
                assert final["raced"] and final["lostReceipt"] and final["ownerOrder"] == ["favoriteseries", "genres", "favoritemovies"]
            elif options.activity_order:
                assert final["writes"] == final["attempts"] == 1 and final["preserved"] and final["peerUnchanged"] and final["raced"]
                assert final["ownerOrder"] == ["favoritemovies", "resume", "nextup"]
                assert final["ownedMode"] is True and final["resolvedMode"] is True
                assert final["visibility"]["resume"] is True and final["visibility"]["nextup"] is False
                assert final["activityShelves"] == ["NextUp", "Resume"] and final["activityMutations"] == 0
                assert final["movieBookmark"] == ACTIVITY_BOOKMARK
            elif options.adopt_order:
                assert final["writes"] == final["attempts"] == final["activityMutations"] == 0
                assert final["preserved"] and final["peerUnchanged"] and final["raced"]
                assert final["ownerOrder"] == ["favoriteseries", "genres", "favoritemovies"]
                assert final["activityShelves"] == ["NextUp", "Resume"] and final["movieBookmark"] == ACTIVITY_BOOKMARK
            else:
                wanted = ["genres", "favoriteseries", "favoritemovies"] if builtins_only else EXPECTED
                assert final["writes"] == final["attempts"] == 1 and final["ownerOrder"] == wanted and final["preserved"]
                assert final["raced"] and (builtins_only or final["cachedCustomRequests"] > 0)
        finally:
            relay.shutdown()
            thread.join()
            print("Mixed Favorites receipt " + canonical(state()), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("moonbase_archive", type=Path)
    parser.add_argument("device", nargs="?")
    parser.add_argument("--probe", action="store_true")
    order_mode = parser.add_mutually_exclusive_group()
    order_mode.add_argument("--builtins-only", action="store_true")
    order_mode.add_argument("--visibility", action="store_true")
    order_mode.add_argument("--publish-visibility", action="store_true")
    order_mode.add_argument("--activity-order", action="store_true")
    order_mode.add_argument("--adopt-order", action="store_true")
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    options = parser.parse_args()
    if not options.probe and not all((options.device, options.derived_data, options.result_bundle)):
        parser.error("For the signed case provide the dedicated device and build/result paths.")
    activity_fixtures = options.activity_order or options.adopt_order
    builtins_only = options.builtins_only or options.visibility or options.publish_visibility or activity_fixtures
    with jellyfin(options.moonbase_archive, builtins_only, activity_fixtures) as address:
        stock = bootstrap(address, builtins_only, visibility=options.visibility or options.publish_visibility,
                          activity_order=activity_fixtures, adopt_order=options.adopt_order)
        if not options.probe:
            signed_case(address, stock, options)


if __name__ == "__main__":
    main()
