#!/usr/bin/env python3
"""Verify native linked Movie and Series grouping across two disposable stock Jellyfin servers."""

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
UI = "MoonfinNativeUITests/FederatedSearchUITests/testStockIPhoneLinkedJellyfinGroupsMoviesAndSeriesByTheOwningProfile"
MODEL = "MoonfinNativeTests/FederatedLibraryTests/"
TESTS = [UI, MODEL + "testGroupingKeepsEqualItemIDsScopedToTheirOwningProfiles",
         MODEL + "testGroupingMetadataUsesTheExactLinkedJellyfinViewerAndParent"]
TV_TESTS = [
    "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinLinkedLibraryViewers",
    "MoonfinNativeTVUITests/FederatedSearchUITests/testStockAppleTVLinkedJellyfinGroupsMoviesAndSeriesByTheOwningProfile",
]
TV_DETAILS_BACK_TESTS = [
    TV_TESTS[0],
    "MoonfinNativeTVUITests/FederatedSearchUITests/testStockAppleTVLinkedJellyfinDetailsReturnsToOwnerLibrariesImmediately",
    "MoonfinNativeTVUITests/FederatedSearchUITests/testStockAppleTVLinkedJellyfinDetailsReturnsToOwnerLibrariesAfterSettling",
]


class GroupingRelay(BROWSE["LibraryRelay"]):
    def catalog_rejection(self, path, query):
        server = self.server
        parent = query.get("parentid")
        if path.endswith("/Items") and parent in server.parents:
            authorized = bool(self.is_viewer(path)) and parent in server.allowed
            with server.lock:
                if not authorized:
                    server.receipt["disallowed"] += 1
                elif "ProviderIds" in query.get("fields", "").split(","):
                    server.receipt["pages"].append(dict(
                        kind=server.parents[parent], offset=int(query.get("startindex", "0")),
                        authorized=authorized, fields=query.get("fields", ""), recursive=query.get("recursive", ""),
                        type=query.get("includeitemtypes", ""),
                    ))
            if not authorized:
                return 403
        return None

    def observe_response(self, path, query, body, status):
        item = path.rsplit("/", 1)[-1]
        if self.command == "GET" and "/Items/" in path and item in self.server.leads:
            with self.server.lock:
                self.server.receipt["details"].append(dict(
                    item=item, authorized=bool(self.is_viewer(path.rsplit("/", 1)[0])), status=status,
                ))
        if path.startswith(("/Sessions/Playing", "/Videos/")) or path.endswith("/PlaybackInfo"):
            with self.server.lock:
                self.server.receipt["transport"] += 1
        if self.command in {"DELETE", "POST"} and (
            path.startswith(("/UserFavoriteItems/", "/UserPlayedItems/")) or path.endswith("/UserData")
        ):
            with self.server.lock:
                self.server.receipt["writes"] += 1

    do_DELETE = BROWSE["LibraryRelay"].exchange


def prepare_media(root, role, template):
    display_role = role.title()
    types = (("movies", "Movie", "G" if role == "origin" else "R", "PG"),
             ("tvshows", "Series", "TV-G" if role == "origin" else "TV-MA", "TV-14"))
    for collection, kind, lead_rating, filler_rating in types:
        records = [
            ("AA Shared", f"AA {display_role} {kind}", 2018, lead_rating, ("Action", "Comedy"), ("A24", "Warner Bros.")),
            ("B Uncatalogued", f"B {display_role} Uncatalogued {kind}", None, None, (), ()),
            *[(f"C Entry {index:02}", f"C {display_role} {kind} {index:02}", 2004, filler_rating, ("Action",), ("A24",))
              for index in range(58)],
            ("Y Archive", f"Y {display_role} {kind}", 1998, filler_rating, ("Comedy",), ("Warner Bros.",)),
            ("Z Archive", f"Z {display_role} {kind}", 1994, filler_rating, ("Comedy",), ("Warner Bros.",)),
        ]
        for file_name, title, year, rating, genres, studios in records:
            folder = root / "media" / collection / f"{file_name} {kind}"
            fields = f"<year>{year}</year>" if year else ""
            fields += f"<mpaa>{rating}</mpaa>" if rating else ""
            fields += "".join(f"<genre>{value}</genre>" for value in genres)
            fields += "".join(f"<studio>{value}</studio>" for value in studios)
            if kind == "Movie":
                folder.mkdir(parents=True)
                os.link(template, folder / f"{folder.name}.mp4")
                (folder / f"{folder.name}.nfo").write_text(f"<movie><title>{title}</title>{fields}</movie>\n")
            else:
                season = folder / "Season 01"
                season.mkdir(parents=True)
                os.link(template, season / f"{folder.name} S01E01.mp4")
                (folder / "tvshow.nfo").write_text(f"<tvshow><title>{title}</title>{fields}</tvshow>\n")
    private = root / "media" / "private" / "Hidden Decoy"
    private.mkdir(parents=True)
    os.link(template, private / "Hidden Decoy.mp4")


def authorized_catalog(address, role):
    administrator = DVR["Jellyfin"](address)
    admin_id = DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
    config = administrator.request("/System/Configuration")
    config["ServerName"] = role.title() + " Group"
    administrator.request("/System/Configuration", "POST", config)
    titles = {"Owned Movies": "movies", "Owned Series": "tvshows", "Hidden Decoy Archive": "private"}
    for name, directory in titles.items():
        administrator.add_library(name, "movies" if directory == "private" else directory, "/media/" + directory)
    sources = administrator.request(f"/Users/{admin_id}/Views")["Items"]
    parents = {item["Id"]: titles[item["Name"]] for item in sources if item["Name"] in titles}
    assert set(parents.values()) == set(titles.values())
    allowed = {item_id for item_id, kind in parents.items() if kind != "private"}
    password = secrets.token_urlsafe(18)
    ordinary = administrator.request("/Users/New", "POST", {"Name": "fixture-viewer", "Password": password})
    policy = ordinary["Policy"]
    policy.update(EnableAllFolders=False, EnabledFolders=sorted(allowed))
    administrator.request(f"/Users/{ordinary['Id']}/Policy", "POST", policy)
    viewer = DVR["Jellyfin"](address)
    viewer.authorization = viewer.authorization.replace('DeviceId="moonfin-fixture"', f'DeviceId="grouping-{role}-preflight"')
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": "fixture-viewer", "Pw": password})
    viewer_id = login["User"]["Id"]
    assert viewer_id == ordinary["Id"] and not login["User"]["Policy"]["IsAdministrator"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    administrator.request("/Library/Refresh", "POST")
    assert {item["Id"] for item in viewer.request(f"/Users/{viewer_id}/Views")["Items"]} == allowed
    identities = {}
    for parent in sorted(allowed):
        collection = parents[parent]
        kind = "Movie" if collection == "movies" else "Series"
        query = {"ParentId": parent, "Recursive": "true", "IncludeItemTypes": kind,
                 "Fields": "Genres,Studios", "SortBy": "SortName", "SortOrder": "Ascending", "Limit": 60}
        for _ in range(55):
            pages = [viewer.request(f"/Users/{viewer_id}/Items?" + urlencode(query | {"StartIndex": offset}))
                     for offset in (0, 60)]
            first, second = (page["Items"] for page in pages)
            lead_name = f"AA {role.title()} {kind}"
            tail_name = f"Z {role.title()} {kind}"
            if (len(first) == 60 and len(second) == 2 and first[0]["Name"] == lead_name
                    and any(item["Name"] == tail_name for item in first + second)):
                lead = first[0]
                assert lead["ProductionYear"] == 2018
                assert lead["OfficialRating"] == (
                    ("G" if role == "origin" else "R") if kind == "Movie" else ("TV-G" if role == "origin" else "TV-MA"))
                assert set(lead["Genres"]) == {"Action", "Comedy"}
                assert {item["Name"] for item in lead["Studios"]} == {"A24", "Warner Bros."}
                detail = viewer.request(f"/Users/{viewer_id}/Items/{lead['Id']}")
                assert detail["Id"] == lead["Id"] and detail["Name"] == lead["Name"]
                identities[kind] = lead["Id"]
                break
            sleep(1)
        else:
            raise RuntimeError(f"Stock {role} Jellyfin could not supply the two exact {kind} pages. "
                               f"Observed edge titles: {[item['Name'] for item in first[:2] + second]}")
    return viewer_id, password, parents, allowed, identities


@contextmanager
def stock_server(root, role, template, key):
    for part in ("media", "config", "cache"):
        (root / part).mkdir(parents=True)
    prepare_media(root, role, template)
    container = subprocess.check_output([
        "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
        "--label", "org.moonfin.fixture=iphone-linked-library-grouping",
        "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
        "--mount", f"type=bind,source={root / 'config'},target=/config",
        "--mount", f"type=bind,source={root / 'cache'},target=/cache",
        "ghcr.io/jellyfin/jellyfin:12.4",
    ], text=True).strip()
    try:
        address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
        viewer, password, parents, allowed, ids = authorized_catalog(address, role)
        with ThreadingHTTPServer(("127.0.0.1", 0), GroupingRelay) as relay:
            relay.upstream = urlsplit(address)
            relay.viewer_id = viewer
            relay.parents = parents
            relay.allowed = allowed
            relay.fixture_key = key
            relay.lock = Lock()
            relay.released = Event()
            relay.tokens = set()
            relay.leads = set(ids.values())
            relay.receipt = dict(pages=[], details=[], disallowed=0, transport=0, writes=0)
            thread = Thread(target=relay.serve_forever, daemon=True)
            thread.start()
            try:
                yield relay, password, ids, viewer
            finally:
                relay.shutdown()
                thread.join()
    finally:
        subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--apple-tv", action="store_true")
    mode.add_argument("--apple-tv-details-back", action="store_true")
    parser.add_argument("--derived-data", required=True, type=Path)
    parser.add_argument("--result-bundle", required=True, type=Path)
    parser.add_argument("--receipt", required=True, type=Path)
    args = parser.parse_args()
    apple_tv = args.apple_tv or args.apple_tv_details_back
    scheme = "MoonfinNativeTV" if apple_tv else "MoonfinNative"
    if args.apple_tv_details_back:
        tests = TV_DETAILS_BACK_TESTS
    else:
        tests = TV_TESTS if args.apple_tv else TESTS
    with TemporaryDirectory(prefix="moonfin-stock-linked-library-") as temporary, ExitStack() as stack:
        root = Path(temporary)
        template = BROWSE["create_playback_template"](root)
        key = secrets.token_urlsafe(24)
        roles = {role: stack.enter_context(stock_server(root / role, role, template, key)) for role in ("origin", "owner")}
        assert roles["origin"][2] == roles["owner"][2] and roles["origin"][3] != roles["owner"][3]
        print("Two stock Jellyfin 12.4.0 servers verified equal Movie/Series IDs, distinct ordinary viewers, "
              "exact metadata, two authorized pages each, and an excluded library.", flush=True)
        environment = dict(os.environ, TEST_RUNNER_MOONFIN_LINKED_GROUPS_KEY=key)
        for role, (relay, password, ids, viewer) in roles.items():
            prefix = f"TEST_RUNNER_MOONFIN_LINKED_GROUPS_{role.upper()}_"
            environment[prefix + "URL"] = f"http://127.0.0.1:{relay.server_port}"
            environment[prefix + "PASSWORD"] = password
            if apple_tv:
                environment[prefix + "VIEWER"] = viewer
                environment[prefix + "MOVIE"] = ids["Movie"]
                environment[prefix + "SERIES"] = ids["Series"]
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", scheme, "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *("-only-testing:" + test for test in tests),
            ], env=environment, check=True)
            report = json.loads(subprocess.check_output(
                ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle)]))
            assert (report["passedTests"], report["failedTests"], report["skippedTests"]) == (len(tests), 0, 0)
            for relay, _, _, _ in roles.values():
                assert not (relay.receipt["disallowed"] or relay.receipt["transport"] or relay.receipt["writes"])
        finally:
            evidence = {role: relay.receipt for role, (relay, _, _, _) in roles.items()}
            args.receipt.write_text(json.dumps(evidence, indent=2) + "\n")


if __name__ == "__main__":
    main()
