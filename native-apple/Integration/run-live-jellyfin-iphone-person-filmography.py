#!/usr/bin/env python3
"""Probe stock Jellyfin's ordinary, authenticated Person filmography."""

import argparse
from contextlib import contextmanager
import json
from http.server import ThreadingHTTPServer
import os
from pathlib import Path
import runpy
import secrets
import shutil
import subprocess
import tempfile
import time
from threading import Event, Lock, Thread
from urllib.parse import urlencode, urlsplit
from zipfile import ZipFile

NATIVE = Path(__file__).resolve().parents[1]
DVR = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-dvr.py"))
BROWSE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
        "testStockJellyfinPersonFilmographyGroupsAndSortsExactAuthorizedCredits")
TV_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
           "testStockAppleTVJellyfinCastShowsExactPersonFilmographyAndRestoresCreditFocus")
PREFERENCE_TEST = ("MoonfinNativeTVTests/LibraryBrowsingPreferencesTests/"
                   "testPersonSortPersistsByExactJellyfinAccountAndDefaultsWithoutWritingPeers")
TV_SEED = ("MoonfinNativeTVTests/LiveTVChannelPickerTests/"
           "testSeedAppleTVJellyfinLibraryCardPlaybackViewer")
PERSON = "Morgan Reference"
OTHER = "Avery Decoy"
USERNAME = "filmography-viewer"
LIBRARIES = {
    "films": ("Filmography Movies", "movies"),
    "television": ("Filmography TV Shows", "tvshows"),
    "videos": ("Filmography Music Videos", "musicvideos"),
    "private": ("Private Filmography Movies", "movies"),
}
KINDS = "Movie,Series,MusicVideo,Episode"
FIELDS = "Overview,Genres,People,SeriesId"
TITLES = {
    "Amber Credits": ("films", "2019-01-02", "Archive Guide"),
    "Brisk Credits": ("films", "2024-02-03", "Station Captain"),
    "Cinder Credits": ("films", "2021-03-04", "Lantern Keeper"),
    "Forbidden Credits": ("private", "2026-04-05", "Private Role"),
    "Echo Music Video": ("videos", "2020-05-06", "Lead Performer"),
}


def credit(name, role):
    return f"<actor><name>{name}</name><role>{role}</role></actor>"


def make_media(root):
    clip = root / "sample.mp4"
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
                    "color=blue:size=128x96:rate=12:duration=2", "-c:v", "libx264",
                    "-pix_fmt", "yuv420p", str(clip)], check=True)
    for key in LIBRARIES:
        (root / "media" / key).mkdir()
    for title, (library, premiered, role) in TITLES.items():
        directory = root / "media" / library / f"{title} ({premiered[:4]})"
        directory.mkdir()
        stem = directory / directory.name
        kind = "musicvideo" if library == "videos" else "movie"
        artist = "<artist>Fixture Music Artist</artist>" if kind == "musicvideo" else ""
        shutil.copyfile(clip, stem.with_suffix(".mp4"))
        stem.with_suffix(".nfo").write_text(
            f"<{kind}><title>{title}</title><year>{premiered[:4]}</year><premiered>{premiered}</premiered>"
            f"<plot>The exact catalog details for {title}.</plot>{artist}"
            f"{credit(OTHER, 'Other Role')}{credit(PERSON, role)}</{kind}>\n")
    for show, episode, is_regular in [
        ("Beacon Series", "Regular Episode", True), ("Guest Container", "Guest Visit Episode", False),
    ]:
        folder = root / "media" / "television" / f"{show} (2022)"
        season = folder / "Season 01"
        season.mkdir(parents=True)
        parent_credit = credit(PERSON, "Series Lead") if is_regular else credit(OTHER, "Other Series Lead")
        (folder / "tvshow.nfo").write_text(
            f"<tvshow><title>{show}</title><year>2022</year><premiered>2022-01-01</premiered>{parent_credit}</tvshow>\n")
        stem = season / f"{show} S01E01"
        shutil.copyfile(clip, stem.with_suffix(".mp4"))
        stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{episode}</title><plot>The exact episode {episode}.</plot><season>1</season>"
            f"<episode>1</episode><aired>2022-02-03</aired>{credit(PERSON, 'Episode Guest')}</episodedetails>\n")


def person_items(client, user, person):
    query = urlencode(dict(PersonIds=person, IncludeItemTypes=KINDS, Recursive="true", SortBy="PremiereDate",
                           SortOrder="Descending", Limit=100, Fields=FIELDS))
    return client.request(f"/Users/{user}/Items?{query}")["Items"]


def credited_rows(items, person):
    return [{
        "id": row["Id"], "name": row["Name"], "type": row["Type"], "series": row.get("SeriesId"),
        "premiere": row.get("PremiereDate"), "roles": [credit["Role"] for credit in row.get("People", [])
                                                   if credit.get("Id") == person and credit.get("Role")],
    } for row in items]


def prepare(address, *, checks_sort_preference=False, enables_moonbase=False, signed_in_peer=False):
    administrator = DVR["Jellyfin"](address)
    admin_id = DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
    if enables_moonbase:
        plugin = "/Plugins/8c5d0e91-4f2a-4b6d-9e3f-1a7c8d9e0f2b/Configuration"
        config = administrator.request(plugin)
        key = next((key for key in config if key.casefold() == "enablesettingssync"), "EnableSettingsSync")
        administrator.request(plugin, "POST", config | {key: True})
    viewer_password = secrets.token_urlsafe(18)
    administrator.request("/Users/New", "POST", {"Name": USERNAME, "Password": viewer_password})
    viewer_client = DVR["Jellyfin"](address)
    viewer_auth = viewer_client.request("/Users/AuthenticateByName", "POST", {"Username": USERNAME, "Pw": viewer_password})
    viewer, policy = viewer_auth["User"]["Id"], viewer_auth["User"]["Policy"]
    assert not policy["IsAdministrator"]
    viewer_client.authorization += ', Token="' + viewer_auth["AccessToken"] + '"'

    for key, (name, kind) in LIBRARIES.items():
        administrator.add_library(name, kind, "/media/" + key)
    administrator.request("/Library/Refresh", "POST")
    all_query = urlencode(dict(Recursive="true", IncludeItemTypes=KINDS, Limit=100, Fields=FIELDS))
    for _ in range(55):
        data = administrator.request(f"/Users/{admin_id}/Items?{all_query}")["Items"]
        by_name = {row["Name"]: row for row in data}
        if set(TITLES).union({"Beacon Series", "Guest Container", "Regular Episode", "Guest Visit Episode"}) <= by_name.keys():
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the exact synthetic movies, television, and music video.")
    folders = administrator.request(f"/Users/{admin_id}/Views")["Items"]
    visible = {entry["Id"] for entry in folders if entry["Name"] in {LIBRARIES[key][0] for key in ("films", "television", "videos")}}
    assert len(visible) == 3
    policy.update(EnableAllFolders=False, EnabledFolders=sorted(visible))
    administrator.request(f"/Users/{viewer}/Policy", "POST", policy)
    assert {row["Id"] for row in viewer_client.request(f"/Users/{viewer}/Views")["Items"]} == visible

    origin = by_name["Amber Credits"]
    person, = [row["Id"] for row in origin["People"] if row["Name"] == PERSON]
    other, = [row["Id"] for row in origin["People"] if row["Name"] == OTHER]
    assert person != other
    for _ in range(30):
        found = credited_rows(person_items(viewer_client, viewer, person), person)
        if {"Amber Credits", "Brisk Credits", "Cinder Credits"} <= {row["name"] for row in found}:
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not publish the credited Person's three authorized films.")
    privileged = credited_rows(person_items(administrator, admin_id, person), person)
    assert "Forbidden Credits" in {row["name"] for row in privileged}
    assert "Forbidden Credits" not in {row["name"] for row in found}
    exact_person = viewer_client.request(f"/Users/{viewer}/Items/{person}")
    assert exact_person["Type"] == "Person" and exact_person["Id"] == person and exact_person["Name"] == PERSON
    expected = {
        "Amber Credits": ("Movie", "Archive Guide"), "Brisk Credits": ("Movie", "Station Captain"),
        "Cinder Credits": ("Movie", "Lantern Keeper"), "Beacon Series": ("Series", "Series Lead"),
        "Regular Episode": ("Episode", "Episode Guest"), "Guest Visit Episode": ("Episode", "Episode Guest"),
        "Echo Music Video": ("MusicVideo", "Lead Performer"),
    }
    assert {row["name"]: (row["type"], row["roles"][0]) for row in found} == expected
    credits = {row["name"]: row for row in found}
    assert credits["Regular Episode"]["series"] == credits["Beacon Series"]["id"]
    assert credits["Guest Visit Episode"]["series"] not in {None, credits["Beacon Series"]["id"]}
    assert [row["name"] for row in found if row["type"] == "Movie"] == ["Brisk Credits", "Cinder Credits", "Amber Credits"]
    if checks_sort_preference:
        other_movies = [row for row in credited_rows(person_items(viewer_client, viewer, other), other)
                        if row["type"] == "Movie"]
        assert [(row["name"], row["roles"]) for row in other_movies] == [
            ("Brisk Credits", ["Other Role"]), ("Cinder Credits", ["Other Role"]), ("Amber Credits", ["Other Role"]),
        ]
    movie_library, = [row["Id"] for row in folders if row["Name"] == LIBRARIES["films"][0]]
    peer = {}
    if signed_in_peer:
        name, password = "Independent People Viewer", secrets.token_urlsafe(18)
        administrator.request("/Users/New", "POST", {"Name": name, "Password": password})
        client = DVR["Jellyfin"](address)
        login = client.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
        peer_id, peer_policy = login["User"]["Id"], login["User"]["Policy"]
        assert peer_id != viewer and not peer_policy["IsAdministrator"]
        client.authorization += ', Token="' + login["AccessToken"] + '"'
        administrator.request(f"/Users/{peer_id}/Policy", "POST",
                              peer_policy | dict(EnableAllFolders=False, EnabledFolders=sorted(visible)))
        assert {row["Id"] for row in client.request(f"/Users/{peer_id}/Views")["Items"]} == visible
        peer = dict(peer=client, peerID=peer_id, peerName=name, peerPassword=password)
    elif enables_moonbase:
        peer = {"peer": BROWSE["ordinary_peer"](address, administrator, viewer)[0]}
    return {
        "version": administrator.request("/System/Info/Public")["Version"], "viewer": viewer,
        "password": viewer_password, "person": person, "other": other, "origin": origin["Id"],
        "library": movie_library, "authorized": found, "denied": True,
        **peer,
    }


@contextmanager
def stock_server(moonbase_archive=None):
    with tempfile.TemporaryDirectory(prefix="moonfin-stock-person-filmography-") as folder:
        root = Path(folder)
        for name in ("media", "config", "cache"):
            (root / name).mkdir()
        make_media(root)
        if moonbase_archive:
            plugin = root / "config" / "plugins" / "Moonfin_3.2.0.0"
            plugin.mkdir(parents=True)
            with ZipFile(moonbase_archive) as package:
                if "Moonfin.Server.dll" not in package.namelist():
                    raise RuntimeError("An official Jellyfin Moonbase archive is required.")
                package.extractall(plugin)
        docker = ["docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096"]
        for name in ("media", "config", "cache"):
            mount = f"type=bind,source={root / name},target=/{name}"
            docker += ["--mount", mount + (",readonly" if name == "media" else "")]
        container = subprocess.check_output(docker + ["ghcr.io/jellyfin/jellyfin:12.4"], text=True).strip()
        print("Dedicated stock Person filmography container " + container, flush=True)
        try:
            port = subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            yield "http://" + port
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


class PersonFilmographyRelay(BROWSE["LibraryRelay"]):
    def catalog_rejection(self, path, query):
        if self.server.requires_person_approval and self.command == "GET":
            items_path = f"/Users/{self.server.viewer_id}/Items"
            if path == f"{items_path}/{self.server.person}" and not self.server.released.is_set():
                with self.server.lock:
                    if self.is_viewer(items_path):
                        self.server.receipt["refusedPersonReads"] += 1
                    else:
                        self.server.receipt["wrongScope"] += 1
                return 403
        if "personids" not in query:
            return None
        with self.server.lock:
            authorized = bool(self.is_viewer(path) and query["personids"] in self.server.allowed_people)
            if not authorized:
                self.server.receipt["wrongScope"] += 1
                return 403
        return None

    def observe_response(self, path, query, body, status):
        with self.server.lock:
            if path.startswith("/Sessions/Playing") or path.endswith("/PlaybackInfo"):
                self.server.receipt["playback"].append(path)
            if self.command in {"POST", "DELETE", "PUT"} and (
                    path.startswith(("/UserItems/", "/UserFavoriteItems/", "/UserPlayedItems/", "/Items/"))):
                self.server.receipt["writes"].append(path)
            if "personids" in query:
                self.server.receipt["filmography"].append({
                    "query": query, "status": status, "authorized": bool(self.is_viewer(path))
                })
                if status == 200 and self.is_viewer(path):
                    self.server.receipt["scopeReads"].append("filmography")
            items_path = f"/Users/{self.server.viewer_id}/Items"
            if self.command == "GET" and status == 200 and path.startswith(items_path + "/") and self.is_viewer(items_path):
                detail_id = path[len(items_path) + 1:]
                if len(detail_id) == 32 and all(digit in "0123456789abcdef" for digit in detail_id):
                    self.server.receipt["detailIDs"].append(detail_id)
                    if detail_id == self.server.person:
                        self.server.receipt["scopeReads"].append("person")
                    elif detail_id in self.server.allowed_people:
                        self.server.receipt["scopeReads"].append("other person")

    do_DELETE = BROWSE["LibraryRelay"].exchange
    do_PUT = BROWSE["LibraryRelay"].exchange


def signed_case(upstream, stock, options):
    with ThreadingHTTPServer(("127.0.0.1", 0), PersonFilmographyRelay) as relay:
        relay.upstream = urlsplit(upstream)
        relay.viewer_id = stock["viewer"]
        relay.person = stock["person"]
        relay.tokens = set()
        relay.lock = Lock()
        relay.fixture_key = secrets.token_urlsafe(20)
        relay.allowed_people = {stock["person"], stock["other"]} if options.tv_sort_preference else {stock["person"]}
        relay.requires_person_approval = options.tv and not options.tv_sort_preference
        relay.released = Event()
        relay.receipt = {"filmography": [], "scopeReads": [], "detailIDs": [], "wrongScope": 0, "writes": [], "playback": []}
        if options.tv:
            relay.receipt["refusedPersonReads"] = 0
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        try:
            environment = dict(os.environ, **{
                "TEST_RUNNER_MOONFIN_PERSON_FILMOGRAPHY_URL": f"http://127.0.0.1:{relay.server_port}",
                "TEST_RUNNER_MOONFIN_PERSON_FILMOGRAPHY_KEY": relay.fixture_key,
                "TEST_RUNNER_MOONFIN_PERSON_FILMOGRAPHY_USERNAME": USERNAME,
                "TEST_RUNNER_MOONFIN_PERSON_FILMOGRAPHY_PASSWORD": stock["password"],
                "TEST_RUNNER_MOONFIN_PERSON_FILMOGRAPHY_STOCK": json.dumps({
                    key: stock[key] for key in ("person", "other", "origin", "library", "authorized")
                }),
            })
            tests = [TEST]
            scheme = "MoonfinNative"
            if options.tv:
                scheme = "MoonfinNativeTV"
                tests = [TV_SEED, TV_TEST]
                if options.tv_sort_preference:
                    tests.insert(0, PREFERENCE_TEST)
                    environment["TEST_RUNNER_MOONFIN_TV_PERSON_SORT_PREFERENCE"] = "1"
                environment.update(
                    TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL=environment["TEST_RUNNER_MOONFIN_PERSON_FILMOGRAPHY_URL"],
                    TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER=USERNAME,
                    TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD=stock["password"],
                    TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED=stock["library"],
                )
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                "-destination", "id=" + options.device, "-derivedDataPath", str(options.derived_data),
                "-resultBundlePath", str(options.result_bundle), "-jobs", "3", "-parallel-testing-enabled", "NO",
                "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *("-only-testing:" + test for test in tests),
            ], env=environment, check=True)
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(options.result_bundle),
            ]))
            if (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) != (len(tests), 0, 0):
                raise RuntimeError("The focused signed stock Jellyfin Person filmography case did not pass.")
        finally:
            relay.shutdown()
            thread.join()
            if options.receipt:
                options.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
            print("Signed Person filmography receipt " + json.dumps(relay.receipt, sort_keys=True), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", nargs="?")
    parser.add_argument("--probe", action="store_true")
    parser.add_argument("--tv", action="store_true", help="Exercise the Apple TV Siri Cast and Person workflow.")
    parser.add_argument("--tv-sort-preference", action="store_true",
                        help="Exercise the shared Person sort preference across Apple TV visits.")
    parser.add_argument("--receipt", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    parser.add_argument("--derived-data", type=Path)
    options = parser.parse_args()
    options.tv = options.tv or options.tv_sort_preference
    if not options.probe and not all((options.device, options.result_bundle, options.derived_data)):
        parser.error("Specify a dedicated device and fresh --result-bundle and --derived-data paths.")
    if options.result_bundle and options.result_bundle.exists():
        parser.error("--result-bundle must point to a new .xcresult path.")
    with stock_server() as address:
        result = prepare(address, checks_sort_preference=options.tv_sort_preference)
        print("Stock Jellyfin " + result["version"], flush=True)
        print("Stock Person probe " + json.dumps({"authorized": result["authorized"], "denied": result["denied"]}), flush=True)
        if not options.probe:
            signed_case(address, result, options)


if __name__ == "__main__":
    main()
