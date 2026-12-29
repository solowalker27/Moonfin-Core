#!/usr/bin/env python3
"""Run Series and Episode Search playback or quick actions against disposable Jellyfin."""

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
import time
from urllib.parse import urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
BROWSE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
DVR = BROWSE["DVR"]
UI = ("MoonfinNativeUITests/PlaybackInformationUITests/"
      "testStockJellyfinIPhoneSearchSeriesAndEpisodesPlayTheExactAuthorizedChild")
ACTIONS_UI = ("MoonfinNativeUITests/PlaybackInformationUITests/"
              "testStockJellyfinIPhoneSearchEpisodeActionsUseOnlyTheExactEpisodeAndParent")
SERIES_ACTIONS_UI = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                     "testStockJellyfinIPhoneSearchSeriesActionsUseOneContainerMutationAndFreshEpisodes")
SCOPE = ("MoonfinNativeTests/NativeSearchSectionsTests/"
         "testIPhoneSearchTVTitleContextUsesExactProfileAndSupportedResultType")
TV_UI = ("MoonfinNativeTVUITests/MoonfinUITests/"
         "testStockJellyfinAppleTVSearchSeriesAndEpisodeContextPlaysTheFocusedTitle")
TV_ACTIONS_UI = ("MoonfinNativeTVUITests/MoonfinUITests/"
                 "testStockJellyfinAppleTVSearchEpisodeActionsUseOnlyTheFocusedEpisodeAndParent")
TV_SERIES_ACTIONS_UI = ("MoonfinNativeTVUITests/MoonfinUITests/"
                        "testStockJellyfinAppleTVSearchSeriesActionsKeepFocusAndUseExactContainerReadback")
TV_LIBRARY_SERIES_ACTIONS_UI = ("MoonfinNativeTVUITests/MoonfinUITests/"
                                "testStockJellyfinAppleTVLibrarySeriesContextActionsInGridListAndGroups")
TV_SEED = ("MoonfinNativeTVTests/JellyfinTVSearchFixtureTests/"
           "testSeedStockJellyfinSearchCategoriesViewer")
TERM = "Cobalt"
SERIES = {
    "NEW": ("Cobalt Launch", ("Opening Coil", "Following Wire")),
    "NEXT": ("Cobalt Relay", ("Earlier Dispatch", "Pending Dispatch", "Later Dispatch")),
    "LEAF": ("Distant Watch", ("Sibling Clock", "Cobalt Playhead", "Cobalt Cold")),
}


def sign_in(address, administrator, name, device):
    password = secrets.token_urlsafe(18)
    administrator.request("/Users/New", "POST", {"Name": name, "Password": password})
    client = DVR["Jellyfin"](address)
    client.authorization = client.authorization.replace('DeviceId="moonfin-fixture"', f'DeviceId="{device}"')
    reply = client.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
    assert not reply["User"]["Policy"]["IsAdministrator"]
    client.authorization += ', Token="' + reply["AccessToken"] + '"'
    return client, reply["User"]["Id"], password


def create_series_library(root, administrator, *, grouping_genres=False):
    asset = BROWSE["create_playback_template"](root)
    for title, episode_titles in SERIES.values():
        show = root / "media" / "series" / title
        season = show / "Season 01"
        season.mkdir(parents=True)
        genres = {"Cobalt Launch": ("Drama", "Family"), "Cobalt Relay": ("Action", "Drama"), "Distant Watch": ("Mystery",)}
        labels = "".join(f"<genre>{genre}</genre>" for genre in genres[title]) if grouping_genres else ""
        (show / "tvshow.nfo").write_text(f"<tvshow><title>{title}</title>{labels}</tvshow>\n")
        for number, episode_title in enumerate(episode_titles, start=1):
            file = season / f"{title} S01E{number:02}"
            os.link(asset, file.with_suffix(".mp4"))
            file.with_suffix(".nfo").write_text(
                f"<episodedetails><title>{episode_title}</title><season>1</season><episode>{number}</episode></episodedetails>\n")
    administrator.add_library("Search TV Titles", "tvshows", "/media/series")
    administrator.request("/Library/Refresh", "POST")


def prepare(root, address, *, episode_actions, series_actions=False, series_library_actions=False):
    administrator = DVR["Jellyfin"](address)
    DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
    current = administrator.request("/System/Configuration")
    current["MinResumeDurationSeconds"] = 0
    administrator.request("/System/Configuration", "POST", current)
    username = "cobalt-viewer-" + secrets.token_hex(4)
    owner, owner_id, password = sign_in(address, administrator, username, "moonfin-search-tv-title-stock-owner")
    peer, peer_id, _ = sign_in(address, administrator, "cobalt-peer-" + secrets.token_hex(4), "moonfin-search-tv-title-stock-peer")
    assert owner_id != peer_id
    create_series_library(root, administrator, grouping_genres=series_library_actions)

    def listed(kind, *, search=None):
        query = {"Recursive": "true", "IncludeItemTypes": kind,
                 "Fields": "Overview,Genres,RecursiveItemCount,UserData,MediaSources"}
        if search is not None:
            query["SearchTerm"] = search
        return {row["Name"]: row for row in owner.request(f"/Users/{owner_id}/Items?{urlencode(query)}")["Items"]}

    title_names = {title for title, _ in SERIES.values()}
    episode_names = {name for _, episodes in SERIES.values() for name in episodes}
    for _ in range(50):
        titles = listed("Series")
        episodes = listed("Episode")
        if set(titles) == title_names and set(episodes) == episode_names and all(row.get("MediaSources") for row in episodes.values()):
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the exact Series and Episode sources.")

    new_series, next_series, unrelated = (titles[SERIES[key][0]] for key in ("NEW", "NEXT", "LEAF"))
    fresh, watched, next_episode, later, sibling, bookmarked, cold = (episodes[title] for title in (
        "Opening Coil", "Earlier Dispatch", "Pending Dispatch", "Later Dispatch", "Sibling Clock", "Cobalt Playhead", "Cobalt Cold"
    ))
    owner.request(f"/UserPlayedItems/{watched['Id']}", "POST")
    for client, item, ticks in ((owner, next_episode, 180_000_000), (owner, sibling, 320_000_000),
                                (owner, bookmarked, 230_000_000), (peer, next_episode, 310_000_000),
                                (peer, bookmarked, 420_000_000)):
        path = f"/UserItems/{item['Id']}/UserData"
        client.request(path, "POST", {"PlaybackPositionTicks": ticks})
        assert client.request(path)["PlaybackPositionTicks"] == ticks

    visible_series = listed("Series", search=TERM)
    visible_episodes = listed("Episode", search=TERM)
    assert set(visible_series) == {new_series["Name"], next_series["Name"]}
    assert set(visible_episodes) == {bookmarked["Name"], cold["Name"]}
    fresh_search, next_search = (visible_series[item["Name"]] for item in (new_series, next_series))
    next_up = owner.request("/Shows/NextUp?" + urlencode({"UserId": owner_id, "SeriesId": next_series["Id"],
                                                         "Limit": 1, "EnableResumable": "true"}))["Items"]
    assert [item["Id"] for item in next_up] == [next_episode["Id"]]
    preflight = {"freshCounts": (fresh_search.get("RecursiveItemCount"), fresh_search["UserData"].get("UnplayedItemCount")),
                 "continuingCounts": (next_search.get("RecursiveItemCount"), next_search["UserData"].get("UnplayedItemCount"))}
    assert preflight == {"freshCounts": (2, 2), "continuingCounts": (3, 2)}, preflight
    assert visible_episodes[bookmarked["Name"]]["UserData"]["PlaybackPositionTicks"] == 230_000_000
    assert fresh["SeriesId"] == new_series["Id"] and next_episode["SeriesId"] == next_series["Id"]
    assert bookmarked["SeriesId"] == cold["SeriesId"] == unrelated["Id"]

    def peer_bookmarks():
        return [peer.request(f"/UserItems/{item['Id']}/UserData")["PlaybackPositionTicks"] for item in (next_episode, bookmarked)]

    stock = {"freshSeries": new_series["Id"], "nextSeries": next_series["Id"], "leafSeries": unrelated["Id"],
             "decoys": [watched["Id"], later["Id"], sibling["Id"]]}
    for name, item in (("fresh", fresh), ("next", next_episode), ("bookmarked", bookmarked), ("cold", cold)):
        stock[name] = {"item": item["Id"], "source": item["MediaSources"][0]["Id"], "title": item["Name"]}
    if series_library_actions:
        library, = [row for row in owner.request(f"/Users/{owner_id}/Views")["Items"] if row["Name"] == "Search TV Titles"]
        assert library["CollectionType"] == "tvshows"
        assert set(titles["Cobalt Launch"]["Genres"]) == {"Drama", "Family"}
        assert set(titles["Cobalt Relay"]["Genres"]) == {"Action", "Drama"}
        stock["library"] = library["Id"]
    if episode_actions:
        owner.request(f"/UserFavoriteItems/{bookmarked['Id']}", "POST")
        peer.request(f"/UserFavoriteItems/{cold['Id']}", "POST")
        peer.request(f"/UserItems/{cold['Id']}/UserData", "POST", {"PlaybackPositionTicks": 360_000_000})
    if series_actions:
        owner.request(f"/UserFavoriteItems/{new_series['Id']}", "POST")
        peer.request(f"/UserFavoriteItems/{next_series['Id']}", "POST")

    def user_data(client, item):
        value = client.request(f"/UserItems/{item['Id']}/UserData")
        return dict(favorite=value["IsFavorite"], watched=value["Played"], position=value["PlaybackPositionTicks"])

    def series_state(client, viewer, series):
        item_id = series["Id"]
        details = client.request(f"/Users/{viewer}/Items/{item_id}?Fields=RecursiveItemCount")
        children = client.request(f"/Shows/{item_id}/Episodes?" + urlencode({"UserId": viewer}))["Items"]
        assert details["Type"] == "Series" and all(row["Type"] == "Episode" and row["SeriesId"] == item_id for row in children)
        return dict(favorite=details["UserData"]["IsFavorite"], watched=details["UserData"]["Played"],
                    unwatched=details["UserData"]["UnplayedItemCount"], count=details["RecursiveItemCount"],
                    children=[dict(item=row["Id"], favorite=row["UserData"]["IsFavorite"],
                                   watched=row["UserData"]["Played"], position=row["UserData"]["PlaybackPositionTicks"])
                              for row in children])

    def mutation_snapshot():
        if series_actions:
            return dict(target=series_state(owner, owner_id, next_series), adjacent=series_state(owner, owner_id, new_series),
                        outside=series_state(owner, owner_id, unrelated), peerTarget=series_state(peer, peer_id, next_series))
        return dict(target=user_data(owner, cold), adjacent=user_data(owner, bookmarked),
                    hiddenSibling=user_data(owner, sibling), peerTarget=user_data(peer, cold))

    return administrator, (owner_id, username, password), stock, preflight, peer_bookmarks, mutation_snapshot


class SeriesSearchRelay(BROWSE["SearchMoviePlaybackRelay"]):
    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        parts = path.strip("/").split("/")
        if self.command != "GET":
            return
        if path == "/Shows/NextUp" and query.get("seriesid"):
            event, series = "nextUp", query["seriesid"]
        elif len(parts) == 3 and parts[0] == "Shows" and parts[2] == "Episodes":
            event, series = "episodes", parts[1]
        else:
            return
        authorized = self.authorized() and query.get("userid") == self.server.viewer_id
        with self.server.lock:
            self.server.receipt["seriesReads"].append(dict(event=event, series=series, authorized=authorized, status=status))


class SearchActionsRelay(SeriesSearchRelay):
    do_DELETE = BROWSE["LibraryRelay"].exchange

    def do_POST(self):
        server = self.server
        if self.path != server.hold_detail_control:
            return self.exchange()
        if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
            return self.reply(404)
        with server.lock:
            server.released.clear()
            body = json.dumps(server.receipt).encode()
        return self.reply(200, body)

    def catalog_rejection(self, path, query):
        status = super().catalog_rejection(path, query)
        if status is not None:
            return status
        server = self.server
        if self.command == "GET" and path == server.held_detail_path and not server.released.is_set():
            with server.lock:
                server.receipt[server.held_detail_counter] += 1
            if not server.released.wait(timeout=24):
                return 504
        return None

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        endpoint, _, item = path.rpartition("/")
        if endpoint not in {"/UserFavoriteItems", "/UserPlayedItems"} or self.command not in {"POST", "DELETE"}:
            return
        authorized = self.authorized() and "userid" not in query
        with self.server.lock:
            self.server.receipt["writes"].append(dict(item=item, endpoint=endpoint, method=self.command, status=status,
                                                       authorized=authorized, snapshot=self.server.mutation_snapshot()))


class SeriesLibraryActionsRelay(SearchActionsRelay):
    def request_rejection(self, path, query, body):
        endpoint, _, item = path.rpartition("/")
        if self.command in {"POST", "DELETE"} and (endpoint in {"/UserFavoriteItems", "/UserPlayedItems"} or path.startswith("/Playlists")):
            if (endpoint not in {"/UserFavoriteItems", "/UserPlayedItems"} or item != self.server.target
                    or "userid" in query or not self.authorized()):
                with self.server.lock:
                    self.server.receipt["deniedWrites"].append(path)
                return 403
        return super().request_rejection(path, query, body)

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if (self.command == "GET" and path == f"/Users/{self.server.viewer_id}/Items"
                and query.get("parentid") == self.server.owned):
            page = dict(types=query.get("includeitemtypes"), fields=query.get("fields", "").split(","),
                        authorized=self.authorized(), status=status)
            with self.server.lock:
                self.server.receipt["libraryPages"].append(page)


def verify_action_requests(receipt, target, held_detail_counter):
    assert receipt[held_detail_counter] == 1 and not receipt["transport"] and receipt["wrongViewer"] == 0
    writes = receipt["writes"]
    assert [(write["endpoint"], write["method"]) for write in writes] == [
        ("/UserFavoriteItems", "POST"), ("/UserPlayedItems", "POST"),
        ("/UserFavoriteItems", "DELETE"), ("/UserPlayedItems", "DELETE"),
    ]
    assert all(write["item"] == target and write["authorized"] and 200 <= write["status"] < 300 for write in writes)
    return writes


def verify_episode_actions(receipt, stock):
    writes = verify_action_requests(receipt, stock["cold"]["item"], "heldEpisodeDetails")
    initial = receipt["initialMutationState"]
    assert initial["target"] == dict(favorite=False, watched=False, position=0)
    assert initial["adjacent"] == dict(favorite=True, watched=False, position=230_000_000)
    assert initial["hiddenSibling"] == dict(favorite=False, watched=False, position=320_000_000)
    assert initial["peerTarget"] == dict(favorite=True, watched=False, position=360_000_000)
    assert receipt["finalMutationState"] == initial
    for write, (favorite, watched) in zip(writes, ((True, False), (True, True), (False, True), (False, False))):
        assert write["snapshot"] == {**initial, "target": dict(favorite=favorite, watched=watched, position=0)}


def verify_series_actions(receipt, stock):
    writes = verify_action_requests(receipt, stock["nextSeries"], "heldSeriesDetails")
    initial = receipt["initialMutationState"]
    target = initial["target"]
    assert not target["favorite"] and not target["watched"] and (target["count"], target["unwatched"]) == (3, 2)
    assert sorted((episode["watched"], episode["position"]) for episode in target["children"]) == [
        (False, 0), (False, 180_000_000), (True, 0),
    ]
    assert initial["adjacent"]["favorite"] and initial["peerTarget"]["favorite"]
    assert any(episode["position"] == 310_000_000 for episode in initial["peerTarget"]["children"])
    favorited = {**target, "favorite": True}
    watched = {**favorited, "watched": True, "unwatched": 0, "children": [
        {**episode, "watched": True, "position": 0} for episode in target["children"]
    ]}
    unfavorited = {**watched, "favorite": False}
    unwatched = {**unfavorited, "watched": False, "unwatched": 3, "children": [
        {**episode, "watched": False, "position": 0} for episode in target["children"]
    ]}
    for write, expected in zip(writes, (favorited, watched, unfavorited, unwatched)):
        assert write["snapshot"] == {**initial, "target": expected}
    assert receipt["finalMutationState"] == {**initial, "target": unwatched}


def verify_series_library_actions(receipt, stock):
    assert receipt["wrongViewer"] == receipt["outsidePages"] == receipt["serverSearches"] == 0
    assert not receipt["deniedWrites"] and receipt["heldSeriesDetails"] == 0
    pages = receipt["libraryPages"]
    assert pages and all(page["authorized"] and page["status"] == 200 and page["types"] == "Series"
                         and "RecursiveItemCount" in page["fields"] for page in pages)
    starts = [event for event in receipt["transport"] if event["event"] == "start"]
    stops = [event for event in receipt["transport"] if event["event"] == "stop"]
    assert [(event["item"], event["source"], event["position"]) for event in starts] == [
        (stock["next"]["item"], stock["next"]["source"], 180_000_000), (stock["fresh"]["item"], stock["fresh"]["source"], 0)]
    assert len(stops) == 2 and [event["session"] for event in starts] == [event["session"] for event in stops]
    assert len({event["session"] for event in starts}) == 2
    assert all(event["authorized"] and event["status"] == 204 and event["method"] == "DirectPlay" for event in starts + stops)
    initial = receipt["initialMutationState"]
    writes = receipt["writes"]
    assert [(write["endpoint"], write["method"]) for write in writes] == [
        ("/UserFavoriteItems", "POST"), ("/UserPlayedItems", "POST"),
        ("/UserFavoriteItems", "DELETE"), ("/UserPlayedItems", "DELETE")]
    assert all(write["item"] == stock["nextSeries"] and write["authorized"] and 200 <= write["status"] < 300 for write in writes)
    targets = [write["snapshot"]["target"] for write in writes]
    assert [(target["favorite"], target["watched"], target["unwatched"]) for target in targets] == [
        (True, False, 2), (True, True, 0), (False, True, 0), (False, False, 3)]
    assert all(child["watched"] and child["position"] == 0 for child in targets[1]["children"])
    assert all(not child["watched"] and child["position"] == 0 for child in targets[-1]["children"])
    assert all(write["snapshot"][key] == initial[key] for key in ("outside", "peerTarget", "adjacent") for write in writes)
    assert receipt["finalMutationState"]["target"] == targets[-1]
    assert all(receipt["finalMutationState"][key] == initial[key] for key in ("outside", "peerTarget"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Dedicated simulator identifier.")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--episode-actions", action="store_true", help="Only verify Episode quick actions.")
    modes.add_argument("--series-actions", action="store_true", help="Only verify Series quick actions.")
    modes.add_argument("--series-library-actions", action="store_true", help="Verify Series Library actions on Apple TV.")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a fresh result bundle.")
    if args.series_library_actions and args.platform != "tvos":
        parser.error("--series-library-actions requires --platform tvos.")
    series_actions = args.series_actions or args.series_library_actions
    uses_action_fixture = args.episode_actions or series_actions
    fixture = "series-library-actions" if args.series_library_actions else "search-tv-titles"
    with TemporaryDirectory(prefix=f"moonfin-live-{args.platform}-{fixture}-",
                            dir=args.receipt.resolve().parent if uses_action_fixture else None) as temporary:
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
            administrator, (owner_id, username, password), stock, preflight, peer_bookmarks, mutation_snapshot = prepare(
                root, address, episode_actions=args.episode_actions, series_actions=series_actions,
                series_library_actions=args.series_library_actions)
            print("Stock Jellyfin " + administrator.request("/System/Info/Public")["Version"], flush=True)
            print(json.dumps(preflight), flush=True)
            if args.series_library_actions:
                handler = SeriesLibraryActionsRelay
            else:
                handler = SearchActionsRelay if uses_action_fixture else SeriesSearchRelay
            with ThreadingHTTPServer(("127.0.0.1", 0), handler) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = owner_id
                relay.owned = stock.get("library", "")
                relay.other = ""
                relay.lock = Lock()
                relay.released = Event()
                relay.released.set()
                relay.tokens = set()
                relay.movie_ids = {stock[key] for key in ("freshSeries", "nextSeries", "leafSeries")} | set(stock["decoys"]) | {
                    stock[key]["item"] for key in ("fresh", "next", "bookmarked", "cold")}
                relay.receipt = dict(pages=[], heldPages=0, outsidePages=0, serverSearches=0, wrongViewer=0, details=[], transport=[],
                                     seriesReads=[], peerBefore=peer_bookmarks(), preflight=preflight)
                if uses_action_fixture:
                    held_item = stock["freshSeries"] if series_actions else stock["bookmarked"]["item"]
                    relay.held_detail_counter = "heldSeriesDetails" if series_actions else "heldEpisodeDetails"
                    relay.hold_detail_control = "/fixture/hold-series-detail" if series_actions else "/fixture/hold-episode-detail"
                    relay.held_detail_path = f"/Users/{owner_id}/Items/{held_item}"
                    relay.mutation_snapshot = mutation_snapshot
                    relay.receipt.update(writes=[], initialMutationState=mutation_snapshot(), **{relay.held_detail_counter: 0})
                if args.series_library_actions:
                    relay.target = stock["nextSeries"]
                    relay.receipt.update(deniedWrites=[], libraryPages=[])
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                env = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_SEARCH_TV_TITLE_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_SEARCH_TV_TITLE_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_SEARCH_TV_TITLE_USER": username,
                    "TEST_RUNNER_MOONFIN_SEARCH_TV_TITLE_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_SEARCH_TV_TITLE_STOCK": json.dumps(stock),
                })
                if args.episode_actions:
                    env.update({
                        "TEST_RUNNER_MOONFIN_SEARCH_TV_TITLE_MODE": "episode-actions",
                        "TEST_RUNNER_MOONFIN_SEARCH_EPISODE_TARGET": stock["cold"]["item"],
                        "TEST_RUNNER_MOONFIN_SEARCH_EPISODE_SIBLING": stock["bookmarked"]["item"],
                        "TEST_RUNNER_MOONFIN_SEARCH_EPISODE_PARENT": stock["leafSeries"],
                        "TEST_RUNNER_MOONFIN_SEARCH_EPISODE_UNRELATED_SERIES": stock["freshSeries"],
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_EPISODE_NEIGHBORING_SERIES": stock["nextSeries"],
                    })
                if args.series_actions:
                    env.update({
                        "TEST_RUNNER_MOONFIN_SEARCH_TV_TITLE_MODE": "series-actions",
                        "TEST_RUNNER_MOONFIN_SEARCH_SERIES_TARGET": stock["nextSeries"],
                        "TEST_RUNNER_MOONFIN_SEARCH_SERIES_ADJACENT": stock["freshSeries"],
                    })
                if args.platform == "tvos":
                    if args.series_library_actions:
                        tv_selector = TV_LIBRARY_SERIES_ACTIONS_UI
                        env["TEST_RUNNER_MOONFIN_TV_LIBRARY_SERIES_ACTIONS"] = "1"
                    else:
                        tv_selector = TV_SERIES_ACTIONS_UI if args.series_actions else (TV_ACTIONS_UI if args.episode_actions else TV_UI)
                    scheme, tests = "MoonfinNativeTV", (TV_SEED, tv_selector)
                    env.update({
                        "TEST_RUNNER_MOONFIN_SEARCH_TV_TITLE_PLATFORM": "tvos",
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_URL": env["TEST_RUNNER_MOONFIN_SEARCH_TV_TITLE_URL"],
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_USERNAME": username,
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_PASSWORD": password,
                        "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_VIEWER": owner_id,
                    })
                elif args.series_actions:
                    scheme, tests = "MoonfinNative", (SERIES_ACTIONS_UI,)
                else:
                    scheme, tests = "MoonfinNative", (ACTIONS_UI,) if args.episode_actions else (UI, SCOPE)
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
                    relay.receipt["peerAfter"] = peer_bookmarks()
                    if uses_action_fixture:
                        relay.receipt["finalMutationState"] = mutation_snapshot()
                    args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
                    assert relay.receipt["peerBefore"] == relay.receipt["peerAfter"] == [310_000_000, 420_000_000]
                if args.episode_actions:
                    verify_episode_actions(relay.receipt, stock)
                if args.series_actions:
                    verify_series_actions(relay.receipt, stock)
                if args.series_library_actions:
                    verify_series_library_actions(relay.receipt, stock)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
