#!/usr/bin/env python3
"""Exercise native Search and exact stock Jellyfin result navigation on Apple TV or iPad."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
from queue import Queue
import re
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
import time
from urllib.parse import parse_qs, urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
DVR = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-dvr.py"))
LibraryRelay = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))["LibraryRelay"]
ReceiverFixture = runpy.run_path(str(NATIVE / "Integration/run-remote-receiver-fixture.py"))["Fixture"]
IMAGE = "ghcr.io/jellyfin/jellyfin:12.4"
USERNAME = "search-categories-fixture-viewer"
TERM = "quartz"
MOVIE = "Quartz Aperture"
SERIES = "Quartz Station"
TV_QUICK_LOOK_EPISODE = "Quartz First Signal"
PERSON = "Robin Quartz"
SYNOPSIS = "An exact stock Jellyfin movie from the isolated Apple TV Search fixture."
HOST_TEST = "MoonfinNativeTVTests/JellyfinTVSearchFixtureTests/testSeedStockJellyfinSearchCategoriesViewer"
UI_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
           "testStockJellyfinAppleTVSearchFiltersByCategoryAndRestoresExactResultFocus")
KEYBOARD_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                 "testStockJellyfinAppleTVKeyboardBackPreservesNewerRemoteSearch")
IPAD_QUICK_LOOK_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
                        "testStockJellyfinIPadSearchMovieQuickLookAdaptsAcrossRotation")
IPAD_TV_QUICK_LOOK_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
                           "testStockJellyfinIPadSearchTVTitleQuickLookAdaptsAcrossRotation")
IPAD_APPEARANCE_TEST = ("MoonfinNativeUITests/SettingsSearchUITests/"
                        "testStockJellyfinIPadAppearancePreviewsKeepChoicesAcrossWidthsAndEntryPoints")
IPAD_SETTINGS_CATEGORIES_TEST = ("MoonfinNativeUITests/SettingsSearchUITests/"
                                "testStockJellyfinIPadSettingsCategoriesRetainSelectionAcrossWidthsAndBack")
KEYBOARD_DEVICE = "moonfin-stock-search-categories-tv"
KEYBOARD_INPUT = "fixture-keyboard-search"
KEYBOARD_TERMS = {"station", "aperture", "obsolete snapshot", "detached query"}


def write_media(root, tv_quick_look=False):
    clip = root / "fixture.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=navy:s=320x180:r=24:d=12",
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(clip),
    ], check=True)
    movie = root / "media" / "movies" / MOVIE
    movie.mkdir(parents=True)
    os.link(clip, movie / f"{MOVIE}.mp4")
    (movie / f"{MOVIE}.nfo").write_text(
        f"<movie><title>{MOVIE}</title><plot>{SYNOPSIS}</plot>"
        f"<actor><name>{PERSON}</name><role>Field operator</role></actor></movie>\n")
    series = root / "media" / "tv" / SERIES
    season = series / "Season 01"
    season.mkdir(parents=True)
    (series / "tvshow.nfo").write_text(f"<tvshow><title>{SERIES}</title></tvshow>\n")
    episode = season / f"{SERIES} S01E01"
    os.link(clip, episode.with_suffix(".mp4"))
    episode_title = TV_QUICK_LOOK_EPISODE if tv_quick_look else "First Signal"
    episode.with_suffix(".nfo").write_text(
        f"<episodedetails><title>{episode_title}</title><season>1</season><episode>1</episode></episodedetails>\n")


def prepare(address, tv_quick_look=False):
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
    admin.add_library("Search Movies", "movies", "/media/movies")
    admin.add_library("Search TV", "tvshows", "/media/tv")
    admin.request("/Library/Refresh", "POST")
    included_types = "Movie,Series,Episode" if tv_quick_look else "Movie,Series"
    expected_titles = {MOVIE, SERIES, TV_QUICK_LOOK_EPISODE} if tv_quick_look else {MOVIE, SERIES}
    title_query = urlencode({"Recursive": "true", "IncludeItemTypes": included_types, "SearchTerm": TERM})
    people_query = urlencode({"UserId": viewer_id, "SearchTerm": TERM, "Limit": 24, "EnableImageTypes": "Primary"})
    for _ in range(48):
        titles = {row["Name"]: row for row in viewer.request(f"/Users/{viewer_id}/Items?{title_query}")["Items"]}
        people = {row["Name"]: row for row in viewer.request(f"/Persons?{people_query}")["Items"]}
        if set(titles) == expected_titles and PERSON in people:
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the exact fixture titles and credited actor for the viewer.")
    stock = {"version": version, "viewer": viewer_id, "term": TERM, "synopsis": SYNOPSIS,
             "movie": titles[MOVIE]["Id"], "series": titles[SERIES]["Id"], "person": people[PERSON]["Id"]}
    if tv_quick_look:
        leaf = titles[TV_QUICK_LOOK_EPISODE]["Id"]
        episode = viewer.request(f"/Users/{viewer_id}/Items/{leaf}")
        assert episode["Id"] == leaf and episode["Type"] == "Episode" and episode["SeriesId"] == stock["series"]
        season = viewer.request(f"/Users/{viewer_id}/Items/{episode['SeasonId']}")
        assert season["Type"] == "Season" and season["SeriesId"] == stock["series"]
        stock.update(episode=leaf, season=season["Id"], seriesTitle=SERIES, episodeTitle=TV_QUICK_LOOK_EPISODE)
    return stock, password


class SearchCategoriesRelay(LibraryRelay):
    detail_keys = ("movie", "series", "person")

    def catalog_rejection(self, path, query):
        if query.get("searchterm") != TERM or not (path == "/Persons" or path.endswith("/Items")):
            return None
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        viewer = self.server.viewer_id
        proper_scope = query.get("userid") == viewer if path == "/Persons" else path == f"/Users/{viewer}/Items"
        with self.server.lock:
            if not proper_scope or not token or token[1] not in self.server.tokens:
                self.server.receipt["invalid"].append(path)
                return 403
            hold = path == "/Persons" and not self.server.released.is_set()
            if hold:
                self.server.receipt["heldPeople"] += 1
        if hold and not self.server.released.wait(timeout=100):
            return 504
        return None

    def observe_response(self, path, query, body, status):
        with self.server.lock:
            receipt = self.server.receipt
            if self.command == "GET" and status == 200:
                if query.get("searchterm") == TERM:
                    if path == "/Persons":
                        receipt["peopleAnswers"] += 1
                    elif path == f"/Users/{self.server.viewer_id}/Items" and query.get("fields") != "Type,OfficialRating":
                        receipt["exactTitleAnswers"] += 1
                if match := re.fullmatch(r"/Users/([^/]+)/Items/([^/]+)", path):
                    if match[2] in {self.server.stock[key] for key in self.detail_keys}:
                        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
                        if match[1] != self.server.viewer_id or not token or token[1] not in self.server.tokens:
                            receipt["invalid"].append(path)
                        receipt["details"].append(match[2])
            if self.command == "POST" and (path.startswith("/Sessions/Playing") or "/UserData" in path
                                           or "/PlayedItems" in path or "/FavoriteItems" in path):
                receipt["unexpectedWrites"].append(path)


class IPadQuickLookRelay(SearchCategoriesRelay):
    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if path.startswith(("/Sessions/Playing", "/Videos/", "/Audio/")) or path.endswith("/PlaybackInfo"):
            with self.server.lock:
                self.server.receipt["playbackRequests"].append(path)


class IPadTVTitleQuickLookRelay(IPadQuickLookRelay):
    detail_keys = (*IPadQuickLookRelay.detail_keys, "episode", "season")


class IPadAppearanceRelay(IPadQuickLookRelay):
    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if self.command not in ("GET", "HEAD") and path not in (
            "/Users/AuthenticateByName", "/Sessions/Capabilities", "/Sessions/Capabilities/Full",
        ):
            with self.server.lock:
                self.server.receipt["settingsWrites"].append(path)

    do_PUT = LibraryRelay.exchange
    do_PATCH = LibraryRelay.exchange
    do_DELETE = LibraryRelay.exchange


class SearchKeyboardRelay(SearchCategoriesRelay):
    protocol_version = "HTTP/1.1"
    events = ReceiverFixture.events

    def respond(self, code):
        self.reply(code)

    def exchange(self):
        url = urlsplit(self.path)
        if self.command == "GET" and url.path == "/socket":
            query = parse_qs(url.query)
            with self.server.lock:
                authorized = (query.get("deviceId") == [KEYBOARD_DEVICE]
                              and any(value in self.server.tokens for value in query.get("ApiKey", [])))
                if authorized:
                    self.server.receipt["socketConnections"] += 1
            if authorized:
                return self.events()
            return self.reply(403)

        if self.command == "POST" and url.path.startswith("/fixture/keyboard/"):
            if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            name = url.path.rsplit("/", 1)[-1]
            events = {
                "begin": ("GoToSearch", {"MoonfinInputId": KEYBOARD_INPUT}),
                "fresh": ("SendString", {"String": "aperture", "MoonfinInputId": KEYBOARD_INPUT,
                                          "MoonfinRevision": "3"}),
                "stale": ("SendString", {"String": "obsolete snapshot", "MoonfinInputId": KEYBOARD_INPUT,
                                          "MoonfinRevision": "2"}),
                "home": ("GoHome", {}),
                "detached": ("SendString", {"String": "detached query", "MoonfinInputId": KEYBOARD_INPUT,
                                             "MoonfinRevision": "4"}),
                "checkpoint": ("DisplayMessage", {"Header": "Keyboard fixture checkpoint",
                                                   "Text": "The earlier receiver edits have been delivered."}),
            }
            if name not in events:
                return self.reply(404)
            method, args = events[name]
            self.server.pending.put({"MessageType": "GeneralCommand", "Data": {"Name": method, "Arguments": args}})
            with self.server.lock:
                self.server.receipt["remoteEvents"].append(name)
            return self.reply(204)
        return super().exchange()

    do_GET = exchange
    do_POST = exchange
    do_HEAD = exchange

    def catalog_rejection(self, path, query):
        term = query.get("searchterm")
        if term not in KEYBOARD_TERMS or not (path == "/Persons" or path.endswith("/Items")):
            return super().catalog_rejection(path, query)
        viewer = self.server.viewer_id
        if path == "/Persons":
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            authorized = query.get("userid") == viewer and token and token[1] in self.server.tokens
        else:
            authorized = self.is_viewer(path)
        if not authorized:
            with self.server.lock:
                self.server.receipt["invalid"].append("keyboard-search-scope")
            return 403
        return None

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        with self.server.lock:
            if path == "/Sessions/Capabilities/Full" and self.command == "POST" and status in {200, 204}:
                payload = json.loads(body)
                if "SendString" in payload.get("SupportedCommands", []):
                    self.server.receipt["keyboardRegistered"] = True
            elif (self.command == "GET" and status == 200 and path == f"/Users/{self.server.viewer_id}/Items"
                  and query.get("searchterm") in KEYBOARD_TERMS and query.get("fields") != "Type,OfficialRating"):
                self.server.receipt["keyboardQueries"].append(query["searchterm"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated Apple TV or iPad simulator ID.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--keyboard-back", action="store_true", help="Check native keyboard Back and newer remote input.")
    modes.add_argument("--ipad-quick-look", action="store_true", help="Check the exact iPad Movie preview across orientations.")
    modes.add_argument("--ipad-tv-quick-look", action="store_true",
                       help="Check exact iPad Series and Episode Quick Look across orientations.")
    modes.add_argument("--ipad-appearance-previews", action="store_true",
                       help="Check native iPad Appearance previews and their saved choices.")
    modes.add_argument("--ipad-settings-categories", action="store_true",
                       help="Check native iPad Settings category navigation and global Search.")
    args = parser.parse_args()
    ipad_settings = args.ipad_appearance_previews or args.ipad_settings_categories
    if args.ipad_settings_categories:
        handler = IPadAppearanceRelay
        scope = "stock-ipados-settings-categories"
        temporary_prefix = "moonfin-stock-ipad-settings-categories-"
        prefix = "TEST_RUNNER_MOONFIN_IPAD_SETTINGS_CATEGORIES_"
        scheme = "MoonfinNative"
        selectors = [IPAD_SETTINGS_CATEGORIES_TEST]
    elif args.ipad_appearance_previews:
        handler = IPadAppearanceRelay
        scope = "stock-ipados-appearance-previews"
        temporary_prefix = "moonfin-stock-ipad-appearance-previews-"
        prefix = "TEST_RUNNER_MOONFIN_IPAD_APPEARANCE_PREVIEWS_"
        scheme = "MoonfinNative"
        selectors = [IPAD_APPEARANCE_TEST]
    elif args.ipad_quick_look or args.ipad_tv_quick_look:
        handler = IPadTVTitleQuickLookRelay if args.ipad_tv_quick_look else IPadQuickLookRelay
        scope = "stock-ipados-search-quick-look"
        temporary_prefix = "moonfin-stock-ipad-search-quick-look-"
        prefix = "TEST_RUNNER_MOONFIN_IPAD_SEARCH_QUICK_LOOK_"
        scheme = "MoonfinNative"
        selectors = [IPAD_TV_QUICK_LOOK_TEST if args.ipad_tv_quick_look else IPAD_QUICK_LOOK_TEST]
    else:
        handler = SearchKeyboardRelay if args.keyboard_back else SearchCategoriesRelay
        scope = "stock-tvos-search-categories"
        temporary_prefix = "moonfin-stock-search-categories-"
        prefix = "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_"
        scheme = "MoonfinNativeTV"
        selectors = [HOST_TEST, KEYBOARD_TEST if args.keyboard_back else UI_TEST]
    with TemporaryDirectory(prefix=temporary_prefix) as temporary:
        root = Path(temporary)
        for part in ("media", "config", "cache"):
            (root / part).mkdir()
        write_media(root, tv_quick_look=args.ipad_tv_quick_look)
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=" + scope,
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache", IMAGE,
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = prepare(address, tv_quick_look=args.ipad_tv_quick_look)
            print(json.dumps(stock), flush=True)
            with ThreadingHTTPServer(("127.0.0.1", 0), handler) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = stock["viewer"]
                relay.stock = stock
                relay.tokens = set()
                relay.lock = Lock()
                relay.released = Event()
                relay.receipt = {"heldPeople": 0, "peopleAnswers": 0, "exactTitleAnswers": 0,
                                 "details": [], "unexpectedWrites": [], "invalid": []}
                if args.ipad_quick_look or args.ipad_tv_quick_look or ipad_settings:
                    relay.released.set()
                    relay.receipt.update(playbackRequests=[], fixtureContainer=container,
                                         fixtureStockPort=urlsplit(address).port, fixtureRelayPort=relay.server_port)
                if ipad_settings:
                    relay.receipt["settingsWrites"] = []
                if args.keyboard_back:
                    relay.released.set()
                    relay.pending = Queue()
                    relay.receipt.update(socketConnections=0, keyboardRegistered=False, keyboardQueries=[], remoteEvents=[])
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                environment = dict(os.environ, **{
                    prefix + "URL": f"http://127.0.0.1:{relay.server_port}",
                    prefix + "USERNAME": USERNAME,
                    prefix + "PASSWORD": password,
                    prefix + "VIEWER": stock["viewer"],
                    prefix + "KEY": relay.fixture_key,
                    prefix + "STOCK": json.dumps(stock),
                })
                try:
                    result = subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                        "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data.resolve()),
                        "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                        "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                        *("-only-testing:" + selector for selector in selectors),
                    ], env=environment).returncode
                    if result == 0:
                        summary = json.loads(subprocess.check_output([
                            "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
                        ]))
                        assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(selectors), 0, 0)
                finally:
                    with relay.lock:
                        args.receipt.write_text(json.dumps({"stock": stock, **relay.receipt}, indent=2) + "\n")
                    relay.released.set()
                    relay.shutdown()
                    thread.join()
        finally:
            subprocess.check_output(["docker", "stop", container])
    return result


if __name__ == "__main__":
    raise SystemExit(main())
