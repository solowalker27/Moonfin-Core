#!/usr/bin/env python3
"""Verify iPhone and Apple TV exact merged Search copies against two ordinary stock Jellyfin viewers."""

import argparse
from contextlib import ExitStack, contextmanager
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

NATIVE = Path(__file__).resolve().parents[1]
BROWSE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
DVR = BROWSE["DVR"]
UI = "MoonfinNativeUITests/FederatedSearchUITests/testStockIPhoneJellyfinSearchChoosesOneExactMergedMovieOrSeriesCopy"
TV_UI = "MoonfinNativeTVUITests/MoonfinUITests/testStockAppleTVJellyfinMergedSearchChoosesExactCopiesAndRestoresSiriFocus"
TV_SEED = "MoonfinNativeTVTests/JellyfinTVSearchFixtureTests/testSeedStockJellyfinMergedSearchViewers"
MODEL = "MoonfinNativeTests/NativeSearchSectionsTests/"
TESTS = (UI, MODEL + "testJellyfinMergedSearchRequiresSameTypeProviderIdentityAndDistinctSources",
         MODEL + "testJellyfinMergedSearchRequestsProviderIDsOnlyWhenOptedIn")
TERM = "Orbit"
MATCH = "891101"


def arrange_media(root, template, role):
    suffix = "Here" if role == "origin" else "There"
    sources = (
        ("movies", "Shared Movie", f"Orbit Movie {suffix}", MATCH),
        ("series", "Shared Series", f"Orbit Series {suffix}", MATCH),
        ("movies", "Same Name", "Orbit Same Name", "891201" if role == "origin" else "891202"),
        ("movies", "Moonfin Fixture G71 No Catalogue Match", "Orbit No Catalog Match G71", None),
        ("private", "Denied", "Orbit Denied", MATCH),
    )
    for library, path, title, provider in sources:
        folder = root / "media" / library / path
        item_type = "tvshow" if library == "series" else "movie"
        file_folder = folder / "Season 01" if library == "series" else folder
        file_folder.mkdir(parents=True)
        file_stem = f"{path} S01E01" if library == "series" else path
        os.link(template, file_folder / (file_stem + ".mp4"))
        nfo = folder / ("tvshow.nfo" if library == "series" else path + ".nfo")
        provider_id = f'<uniqueid type="tmdb" default="true">{provider}</uniqueid><tmdbid>{provider}</tmdbid>' if provider else ""
        nfo.write_text(f"<{item_type}><title>{title}</title><year>2024</year><lockdata>true</lockdata>{provider_id}</{item_type}>\n")


def setup_viewer(address, role):
    administrator = DVR["Jellyfin"](address)
    admin = DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
    configuration = administrator.request("/System/Configuration")
    configuration["ServerName"] = role.title() + " Search"
    administrator.request("/System/Configuration", "POST", configuration)
    libraries = {"Orbit Movies": ("movies", "movies"), "Orbit Shows": ("tvshows", "series"),
                 "Private Archive": ("movies", "private")}
    for name, (kind, folder) in libraries.items():
        administrator.add_library(name, kind, "/media/" + folder)
    roots = {item["Name"]: item["Id"] for item in administrator.request(f"/Users/{admin}/Views")["Items"]}
    owned = {roots["Orbit Movies"], roots["Orbit Shows"]}
    password = secrets.token_urlsafe(18)
    ordinary = administrator.request("/Users/New", "POST", {"Name": "fixture-viewer", "Password": password})
    policy = ordinary["Policy"]
    policy.update(EnableAllFolders=False, EnabledFolders=sorted(owned))
    administrator.request(f"/Users/{ordinary['Id']}/Policy", "POST", policy)
    viewer = DVR["Jellyfin"](address)
    viewer.authorization = viewer.authorization.replace('DeviceId="moonfin-fixture"', f'DeviceId="search-{role}-preflight"')
    signed_in = viewer.request("/Users/AuthenticateByName", "POST", {"Username": "fixture-viewer", "Pw": password})
    user = signed_in["User"]["Id"]
    assert ordinary["Id"] == user and not signed_in["User"]["Policy"]["IsAdministrator"]
    viewer.authorization += ', Token="' + signed_in["AccessToken"] + '"'
    administrator.request("/Library/Refresh", "POST")
    assert {item["Id"] for item in viewer.request(f"/Users/{user}/Views")["Items"]} == owned
    query = urlencode(dict(SearchTerm=TERM, Recursive="true", Fields="ProviderIds",
                           IncludeItemTypes="Movie,Series", Limit=240))
    suffix = "Here" if role == "origin" else "There"
    pair = {f"Orbit Movie {suffix}": "Movie", f"Orbit Series {suffix}": "Series"}
    names = set(pair) | {"Orbit Same Name", "Orbit No Catalog Match G71"}
    for _ in range(50):
        response = viewer.request(f"/Users/{user}/Items?{query}")["Items"]
        denied = administrator.request(f"/Users/{admin}/Items?" + urlencode(
            dict(ParentId=roots["Private Archive"], SearchTerm=TERM, Recursive="true",
                 Fields="ProviderIds", IncludeItemTypes="Movie", Limit=10)))["Items"]
        if {row["Name"] for row in response} == names and len(response) == len(names) and len(denied) == 1:
            break
        sleep(1)
    else:
        raise RuntimeError(f"Stock {role} Search failed to supply exact ordinary matches and the private control.")
    exact = {row["Name"]: row for row in response}
    assert all(exact[name]["Type"] == kind and exact[name]["ProviderIds"]["Tmdb"] == MATCH for name, kind in pair.items())
    assert exact["Orbit Same Name"]["ProviderIds"]["Tmdb"] == ("891201" if role == "origin" else "891202")
    unresolved = exact["Orbit No Catalog Match G71"].get("ProviderIds") or {}
    for provider, raw in unresolved.items():
        value = raw.strip().lower()
        if provider.lower() == "imdb" and value.startswith("tt"):
            value = value.removeprefix("tt")
        if provider.lower() in {"tmdb", "tvdb", "imdb"}:
            assert not value.isdecimal() or int(value) < 1, unresolved
    assert denied[0]["Name"] == "Orbit Denied" and denied[0]["ProviderIds"]["Tmdb"] == MATCH
    try:
        viewer.request(f"/Users/{user}/Items/{denied[0]['Id']}")
    except RuntimeError as error:
        assert str(error).endswith("returned HTTP 404")
    else:
        raise RuntimeError("The ordinary viewer can read the denied item.")
    assert administrator.request("/System/Info/Public")["Version"].startswith("12.4")
    items = {row["Name"]: row["Id"] for row in response}
    return user, password, items, denied[0]["Id"]


class SearchRelay(BROWSE["LibraryRelay"]):
    def catalog_rejection(self, path, query):
        search = path.endswith("/Items") and query.get("searchterm") == TERM
        detail = "/Items/" in path and path.rsplit("/", 1)[-1] in self.server.titles
        owned_path = path.rsplit("/", 1)[0] if detail else path
        if (search or detail) and not self.is_viewer(owned_path):
            with self.server.lock:
                self.server.receipt["wrongViewer"] += 1
            return 403
        return None

    def observe_response(self, path, query, body, status):
        server = self.server
        item = path.rsplit("/", 1)[-1]
        with server.lock:
            if self.command == "GET" and status == 200 and path.endswith("/Items") and query.get("searchterm") == TERM:
                server.receipt["searches"].append(dict(term=TERM, parent=query.get("parentid"),
                                                       fields=query.get("fields", "").split(",")))
            if self.command == "GET" and status == 200 and "/Items/" in path and item in server.titles:
                server.receipt["details"].append(item)
            if path.startswith(("/Sessions/Playing", "/Videos/")) or path.endswith("/PlaybackInfo"):
                server.receipt["playback"] += 1
            if self.command in {"DELETE", "POST", "PUT"} and (
                path.startswith(("/UserFavoriteItems/", "/UserPlayedItems/", "/Playlists/")) or path.endswith("/UserData")
            ):
                server.receipt["writes"] += 1

    do_DELETE = BROWSE["LibraryRelay"].exchange
    do_PUT = BROWSE["LibraryRelay"].exchange


@contextmanager
def stock_server(root, template, role, key):
    for part in ("media", "config", "cache"):
        (root / part).mkdir(parents=True)
    arrange_media(root, template, role)
    command = ["docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096"]
    for part in ("media", "config", "cache"):
        mode = ",readonly" if part == "media" else ""
        command += ["--mount", f"type=bind,source={root / part},target=/{part}{mode}"]
    container = subprocess.check_output(command + ["ghcr.io/jellyfin/jellyfin:12.4"], text=True).strip()
    try:
        address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
        viewer, password, items, denied = setup_viewer(address, role)
        with ThreadingHTTPServer(("127.0.0.1", 0), SearchRelay) as relay:
            relay.upstream = urlsplit(address)
            relay.viewer_id, relay.fixture_key, relay.lock, relay.tokens = viewer, key, Lock(), set()
            relay.titles = set(items.values()) | {denied}
            relay.receipt = dict(searches=[], details=[], wrongViewer=0, playback=0, writes=0)
            thread = Thread(target=relay.serve_forever, daemon=True)
            thread.start()
            try:
                yield relay, password, items
            finally:
                relay.shutdown()
                thread.join()
    finally:
        subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", nargs="?")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--probe-only", action="store_true")
    parser.add_argument("--ui-only", action="store_true", help="Reuse passed hosted results for an isolated UI fixture retry.")
    args = parser.parse_args()
    if not args.probe_only and not all((args.device, args.derived_data, args.result_bundle)):
        parser.error("Use a dedicated simulator, derived data and fresh result bundle.")
    if args.platform == "tvos":
        if args.ui_only:
            parser.error("The Apple TV workflow needs its signed two-viewer seed.")
        scheme, tests = "MoonfinNativeTV", (TV_SEED, TV_UI)
    else:
        scheme, tests = "MoonfinNative", (UI,) if args.ui_only else TESTS
    with TemporaryDirectory(prefix=f"stock-{args.platform}-linked-search-") as temporary, ExitStack() as stack:
        root = Path(temporary)
        template = BROWSE["create_template"](root)
        key = secrets.token_urlsafe(24)
        roles = {role: stack.enter_context(stock_server(root / role, template, role, key))
                 for role in ("origin", "owner")}
        here, _, here_titles = roles["origin"]
        there, _, there_titles = roles["owner"]
        assert here.viewer_id != there.viewer_id
        assert here_titles["Orbit Same Name"] == there_titles["Orbit Same Name"]
        assert here_titles["Orbit No Catalog Match G71"] == there_titles["Orbit No Catalog Match G71"]
        assert here_titles["Orbit Movie Here"] == there_titles["Orbit Movie There"]
        assert here_titles["Orbit Series Here"] == there_titles["Orbit Series There"]
        proof = dict(stock="12.4", independentOrdinaryViewers=True,
                     sameTypeProviderPairs=["Movie", "Series"], sharedPositiveProviderAcrossTypes=True,
                     equalIDUnequalProviders=True, equalIDWithoutProvider=True, deniedMatchingProvider=True)
        if args.probe_only:
            args.receipt.write_text(json.dumps(proof, indent=2) + "\n")
            return

        env = dict(os.environ, TEST_RUNNER_MOONFIN_LINKED_SEARCH_KEY=key,
                   TEST_RUNNER_MOONFIN_LINKED_SEARCH_MOVIE=here_titles["Orbit Movie Here"],
                   TEST_RUNNER_MOONFIN_LINKED_SEARCH_SERIES=there_titles["Orbit Series There"])
        for role, (relay, password, _) in roles.items():
            prefix = "TEST_RUNNER_MOONFIN_LINKED_SEARCH_" + role.upper()
            env[prefix + "_URL"] = "http://127.0.0.1:" + str(relay.server_port)
            env[prefix + "_PASSWORD"] = password
            if args.platform == "tvos":
                env[prefix + "_VIEWER"] = relay.viewer_id
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", scheme, "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *("-only-testing:" + test for test in tests),
            ], env=env, check=True)
            report = json.loads(subprocess.check_output(
                ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve())]))
            assert (report["passedTests"], report["failedTests"], report["skippedTests"]) == (len(tests), 0, 0)
        finally:
            args.receipt.write_text(json.dumps(dict(probe=proof, origin=here.receipt, owner=there.receipt), indent=2) + "\n")
        assert set(here.receipt["details"]) == {here_titles["Orbit Movie Here"]}
        assert set(there.receipt["details"]) == {there_titles["Orbit Series There"]}
        for relay in (here, there):
            assert all(relay.receipt[key] == 0 for key in ("wrongViewer", "playback", "writes"))
            assert any(row["parent"] is None and "ProviderIds" in row["fields"] for row in relay.receipt["searches"])


if __name__ == "__main__":
    main()
