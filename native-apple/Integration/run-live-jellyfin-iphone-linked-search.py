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
from threading import Event, Lock, Thread
from time import sleep
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
BROWSE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
DVR = BROWSE["DVR"]
UI = "MoonfinNativeUITests/FederatedSearchUITests/testStockIPhoneJellyfinSearchChoosesOneExactMergedMovieOrSeriesCopy"
TV_UI = "MoonfinNativeTVUITests/MoonfinUITests/testStockAppleTVJellyfinMergedSearchChoosesExactCopiesAndRestoresSiriFocus"
TV_SEED = "MoonfinNativeTVTests/JellyfinTVSearchFixtureTests/testSeedStockJellyfinMergedSearchViewers"
MODEL = "MoonfinNativeTests/NativeSearchSectionsTests/"
COPY_INFO_UI = "MoonfinNativeUITests/FederatedSearchUITests/testStockIPhoneJellyfinSearchCopyPickerShowsExactAuthorizedMetadata"
COPY_INFO_TEST = MODEL + "testJellyfinSearchCopyMetadataUsesTheExactAuthorizedViewerAndFirstSource"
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


def create_copy_template(root, role):
    template = root / (role + "-copy.mp4")
    width, height, channels, audio = (320, 180, "mono", "aac") if role == "origin" else (640, 360, "stereo", "ac3")
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", f"color=c=navy:s={width}x{height}:r=24:d=8",
        "-f", "lavfi", "-i", f"anullsrc=channel_layout={channels}:sample_rate=48000", "-shortest",
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", audio, str(template),
    ], check=True)
    return template


def seed_copy_facts(viewer, user, items, role):
    is_origin = role == "origin"
    suffix = "Here" if is_origin else "There"
    movie, series = (items[f"Orbit {kind} {suffix}"] for kind in ("Movie", "Series"))
    viewer.request(f"/UserItems/{movie}/UserData", "POST", {
        "Played": is_origin, "PlayCount": 1, "PlaybackPositionTicks": 0 if is_origin else 20_000_000,
    })
    if not is_origin:
        child, = viewer.request(f"/Shows/{series}/Episodes?UserId={user}")["Items"]
        assert child["SeriesId"] == series
        viewer.request(f"/UserPlayedItems/{child['Id']}", "POST")

    facts = {}
    for kind, item in [("Movie", movie), ("Series", series)]:
        data = viewer.request(f"/Users/{user}/Items/{item}?Fields=MediaSources")
        assert data["Id"] == item and data["Type"] == kind
        raw = data["UserData"]
        facts[kind] = dict(item=item, watched=raw["Played"], percentage=raw.get("PlayedPercentage"))
        sources = data.get("MediaSources") or []
        if kind == "Movie":
            first = sources[0]
            tracks = {entry["Type"]: entry["DisplayTitle"] for entry in first["MediaStreams"]}
            facts[kind].update(video=tracks["Video"], audio=tracks["Audio"], size=first["Size"])
            assert first["Size"] > 0 and tracks["Video"] and tracks["Audio"]
            assert raw["Played"] is is_origin and raw.get("PlayedPercentage") == (None if is_origin else 25)
        else:
            assert not sources and raw["Played"] is not is_origin
    return facts


def setup_viewer(address, role, copy_info=False):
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
    facts = seed_copy_facts(viewer, user, items, role) if copy_info else None

    def revoke_movies():
        administrator.request(f"/Users/{user}/Policy", "POST", policy | {"EnabledFolders": [roots["Orbit Shows"]]})
        assert {row["Id"] for row in viewer.request(f"/Users/{user}/Views")["Items"]} == {roots["Orbit Shows"]}

    return user, password, items, denied[0]["Id"], facts, revoke_movies


class SearchRelay(BROWSE["LibraryRelay"]):
    def catalog_rejection(self, path, query):
        search = path.endswith("/Items") and query.get("searchterm") == TERM
        detail = "/Items/" in path and path.rsplit("/", 1)[-1] in self.server.titles
        owned_path = path.rsplit("/", 1)[0] if detail else path
        if (search or detail) and not self.is_viewer(owned_path):
            with self.server.lock:
                self.server.receipt["wrongViewer"] += 1
            return 403
        if self.server.copy_facts is not None and self.is_copy_info(path, query):
            server = self.server
            item = path.rsplit("/", 1)[-1]
            if item not in {facts["item"] for facts in server.copy_facts.values()}:
                with server.lock:
                    server.receipt["wrongViewer"] += 1
                return 403
            with server.lock:
                server.preview_requests[item] = server.preview_requests.get(item, 0) + 1
                release = server.preview_releases.get(server.preview_requests[item]) if (
                    server.role == "owner" and item == server.copy_facts["Movie"]["item"]
                ) else None
                if release is not None:
                    server.receipt["heldPreviews"] += 1
            if release is not None and not release.wait(timeout=server.preview_hold_timeout):
                return 504
        return None

    def is_copy_info(self, path, query):
        return self.command == "GET" and "/Items/" in path and query.get("fields") == "MediaSources"

    def request_rejection(self, path, query, body):
        if path not in {"/fixture/release-preview", "/fixture/revoke-movies"}:
            return None
        server = self.server
        if (server.copy_facts is None or server.role != "owner" or self.command != "POST"
                or self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key):
            return 404
        if path == "/fixture/release-preview":
            index = query.get("request", "2")
            if not index.isdigit() or int(index) not in server.preview_releases:
                return 404
            server.preview_releases[int(index)].set()
        else:
            server.revoke_movies()
        return 204

    def observe_response(self, path, query, body, status):
        server = self.server
        item = path.rsplit("/", 1)[-1]
        with server.lock:
            if self.command == "GET" and status == 200 and path.endswith("/Items") and query.get("searchterm") == TERM:
                server.receipt["searches"].append(dict(term=TERM, parent=query.get("parentid"),
                                                       fields=query.get("fields", "").split(",")))
            if self.is_copy_info(path, query):
                if server.copy_facts is not None:
                    server.receipt["previews"].append(dict(item=item, fields=query["fields"], status=status))
            elif self.command == "GET" and status == 200 and "/Items/" in path and item in server.titles:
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
def stock_server(root, template, role, key, copy_info=False, apple_tv=False):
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
        viewer, password, items, denied, facts, revoke_movies = setup_viewer(address, role, copy_info)
        with ThreadingHTTPServer(("127.0.0.1", 0), SearchRelay) as relay:
            relay.upstream = urlsplit(address)
            relay.viewer_id, relay.fixture_key, relay.lock, relay.tokens = viewer, key, Lock(), set()
            relay.titles = set(items.values()) | {denied}
            relay.receipt = dict(searches=[], details=[], wrongViewer=0, playback=0, writes=0)
            relay.role, relay.copy_facts, relay.revoke_movies = role, facts, revoke_movies
            if copy_info:
                relay.preview_requests = {}
                relay.preview_releases = {sequence: Event() for sequence in ((1, 2) if apple_tv else (2,))}
                relay.preview_hold_timeout = 35 if apple_tv else 12
                relay.receipt.update(previews=[], heldPreviews=0)
            thread = Thread(target=relay.serve_forever, daemon=True)
            thread.start()
            try:
                yield relay, password, items
            finally:
                if copy_info:
                    for release in relay.preview_releases.values():
                        release.set()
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
    parser.add_argument("--copy-info", action="store_true", help="Check the exact stock Copy Picker metadata.")
    args = parser.parse_args()
    if not args.probe_only and not all((args.device, args.derived_data, args.result_bundle)):
        parser.error("Use a dedicated simulator, derived data and fresh result bundle.")
    apple_tv = args.platform == "tvos"
    if apple_tv:
        if args.ui_only:
            parser.error("The Apple TV workflow needs its signed two-viewer seed.")
        scheme, tests = "MoonfinNativeTV", (TV_SEED, TV_UI)
    else:
        selected_ui = COPY_INFO_UI if args.copy_info else UI
        selected_tests = (COPY_INFO_UI, COPY_INFO_TEST) if args.copy_info else TESTS
        scheme, tests = "MoonfinNative", (selected_ui,) if args.ui_only else selected_tests
    with TemporaryDirectory(prefix=f"stock-{args.platform}-linked-search-") as temporary, ExitStack() as stack:
        root = Path(temporary)
        role_names = ("origin", "owner")
        if args.copy_info:
            templates = {role: create_copy_template(root, role) for role in role_names}
        else:
            template = BROWSE["create_template"](root)
            templates = dict.fromkeys(role_names, template)
        key = secrets.token_urlsafe(24)
        roles = {role: stack.enter_context(stock_server(root / role, templates[role], role, key, args.copy_info, apple_tv))
                 for role in role_names}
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
        if args.copy_info:
            proof["copyFacts"] = {role: relay.copy_facts for role, (relay, _, _) in roles.items()}
        if args.probe_only:
            args.receipt.write_text(json.dumps(proof, indent=2) + "\n")
            return

        env = dict(os.environ, TEST_RUNNER_MOONFIN_LINKED_SEARCH_KEY=key,
                   TEST_RUNNER_MOONFIN_LINKED_SEARCH_MOVIE=here_titles["Orbit Movie Here"],
                   TEST_RUNNER_MOONFIN_LINKED_SEARCH_SERIES=there_titles["Orbit Series There"])
        if args.copy_info:
            env["TEST_RUNNER_MOONFIN_LINKED_SEARCH_COPY_FACTS"] = json.dumps(proof["copyFacts"])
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
        expected_owner_details = set() if args.copy_info and not apple_tv else {there_titles["Orbit Series There"]}
        assert set(there.receipt["details"]) == expected_owner_details
        if args.copy_info:
            assert there.receipt["heldPreviews"] == (2 if apple_tv else 1)
            assert any(row["status"] == 404 and row["item"] == there_titles["Orbit Movie There"]
                       for row in there.receipt["previews"])
            for relay in (here, there):
                successful = {row["item"] for row in relay.receipt["previews"] if row["status"] == 200}
                assert successful == {facts["item"] for facts in relay.copy_facts.values()}
                assert all(row["fields"] == "MediaSources" for row in relay.receipt["previews"])
        for relay in (here, there):
            assert all(relay.receipt[key] == 0 for key in ("wrongViewer", "playback", "writes"))
            assert any(row["parent"] is None and "ProviderIds" in row["fields"] for row in relay.receipt["searches"])


if __name__ == "__main__":
    main()
