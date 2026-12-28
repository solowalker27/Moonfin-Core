#!/usr/bin/env python3
"""Verify native Episode Cast and exact parent ownership on disposable stock Jellyfin."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import shutil
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
from time import sleep
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
DIAGNOSTICS = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-playback-info.py"))
DVR = DIAGNOSTICS["DVR"]
IMAGE = "ghcr.io/jellyfin/jellyfin:12.4"
LIBRARY = "Episode Cast Stock Library"
SERIES = "Episode Cast Stock Series"
VIEWER = "Episode Cast Stock Viewer"
GUEST = "Episode Cast Local Actor"
SEASON_ACTOR = "Episode Cast Season Actor"
SERIES_ACTOR = "Episode Cast Series Actor"
DIRECTOR = "Episode Cast Local Director"
EDL = "0 4 0\n34 38 0\n"
SEED = DIAGNOSTICS["LIBRARY"]["TV_LIBRARY_CARD_PLAY_SEED"]
TEST = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockAppleTVEpisodeCastKeepsTheOwnedEpisodeAndOpensTheExactInheritedPerson"


IPHONE_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
               "testStockIPhoneEpisodeCastPausesForTheExactInheritedPerson")

def actor(name, role):
    return f"<actor><name>{name}</name><role>{role}</role></actor>"


def create_media(root):
    show = root / "media" / SERIES
    season = show / "Season 01"
    (season / "edl").mkdir(parents=True)
    (show / "tvshow.nfo").write_text(f"<tvshow><title>{SERIES}</title>{actor(SERIES_ACTOR, 'Series Investigator')}</tvshow>\n")
    (season / "season.nfo").write_text("<season><seasonnumber>1</seasonnumber></season>\n")
    first = season / f"{SERIES} S01E01"
    second = season / f"{SERIES} S01E02"
    DIAGNOSTICS["write_movie"](first.with_suffix(".mp4"), "libx264", "640x360", duration=100, color="navy")
    DIAGNOSTICS["add_embedded_chapters"](first.with_suffix(".mp4"), (0, 24, 58), 100)
    os.link(first.with_suffix(".mp4"), second.with_suffix(".mp4"))
    first.with_suffix(".nfo").write_text(
        f"<episodedetails><title>Episode Cast Original</title><season>1</season><episode>1</episode>"
        f"{actor(GUEST, 'Visiting Analyst')}<director>{DIRECTOR}</director></episodedetails>\n")
    second.with_suffix(".nfo").write_text(
        f"<episodedetails><title>Episode Cast Neighbor</title><season>1</season><episode>2</episode>"
        f"{actor(SEASON_ACTOR, 'Season Captain')}</episodedetails>\n")
    (season / "edl" / f"{first.name}.edl").write_text(EDL)
    (season / f"{first.name}.en.srt").write_text("1\n00:00:08,000 --> 00:00:30,000\nOriginal episode caption\n")


def prepare(address, retain_admin=None):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    if retain_admin is not None:
        retain_admin["admin"] = admin
    assert admin.request("/System/Info/Public")["Version"].startswith("12.4")
    admin.add_library(LIBRARY, "tvshows", "/media")
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    assert not login["User"]["Policy"]["IsAdministrator"]
    owner = login["User"]["Id"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    admin.request("/Library/Refresh", "POST")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Series", "SearchTerm": SERIES})
    for _ in range(45):
        series = viewer.request(f"/Users/{owner}/Items?{query}")["Items"]
        if len(series) == 1:
            series_id = series[0]["Id"]
            episodes = viewer.request(f"/Shows/{series_id}/Episodes?UserId={owner}")["Items"]
            if {row.get("IndexNumber") for row in episodes} == {1, 2}:
                break
        sleep(1)
    else:
        raise RuntimeError("The owned stock series and both exact episodes did not index.")

    first, second = sorted(episodes, key=lambda row: row["IndexNumber"])
    season_id = first["SeasonId"]
    assert first["SeriesId"] == second["SeriesId"] == series_id and second["SeasonId"] == season_id
    def detail(item_id):
        return viewer.request(f"/Users/{owner}/Items/{item_id}?Fields=MediaSources,People,Chapters")

    episode, neighbor, series_item = detail(first["Id"]), detail(second["Id"]), detail(series_id)
    guest, = [person for person in episode["People"] if person["Name"] == GUEST]
    director, = [person for person in episode["People"] if person["Name"] == DIRECTOR]
    season_actor, = [person for person in neighbor["People"] if person["Name"] == SEASON_ACTOR]
    series_actor, = [person for person in series_item["People"] if person["Name"] == SERIES_ACTOR]
    season = admin.request(f"/Items/{season_id}")
    # Both credits are genuine stock Person records. The fixture edits only the
    # disposable Season to exercise role priority and parent crew exclusion.
    season["People"] = [
        dict(guest, Role="Parent role must not replace the episode role"),
        season_actor,
        dict(series_actor, Type="Director", Role="Parent crew must stay out of the episode cast"),
    ]
    admin.request(f"/Items/{season_id}", "POST", season)
    actual_season = detail(season_id)
    assert actual_season["Type"] == "Season" and actual_season["SeriesId"] == series_id, actual_season.get("SeriesId")
    actual_credits = {row["Id"]: (row["Type"], row["Role"]) for row in actual_season["People"]}
    assert actual_credits == {
        guest["Id"]: ("Actor", "Parent role must not replace the episode role"),
        season_actor["Id"]: ("Actor", "Season Captain"),
        series_actor["Id"]: ("Director", "Parent crew must stay out of the episode cast"),
    }
    episode_update = admin.request(f"/Items/{first['Id']}")
    episode_update["People"] = [dict(person, Type="GuestStar") if person["Id"] == guest["Id"] else person
                                for person in episode["People"]]
    admin.request(f"/Items/{first['Id']}", "POST", episode_update)
    episode = detail(first["Id"])
    assert [(row["Type"], row["Role"]) for row in episode["People"] if row["Id"] == guest["Id"]] == [
        ("GuestStar", "Visiting Analyst")
    ]
    for person in [guest, director, season_actor, series_actor]:
        record = detail(person["Id"])
        assert record["Id"] == person["Id"] and record["Type"] == "Person"
    source, = episode["MediaSources"]
    chapters = source.get("Chapters") or episode.get("Chapters") or []
    assert source["Container"] == "mp4" and [row["StartPositionTicks"] for row in chapters] == [0, 240_000_000, 580_000_000]
    assert viewer.request(f"/Plugins/Edl/ByItem/{first['Id']}?mediaSourceId={source['Id']}").decode().splitlines() == EDL.splitlines()
    library, = [row["Id"] for row in viewer.request(f"/Users/{owner}/Views")["Items"] if row["Name"] == LIBRARY]
    stock = {"viewer": owner, "library": library, "series": series_id, "season": season_id,
             "episode": first["Id"], "source": source["Id"], "neighbor": second["Id"],
             "guest": guest["Id"], "director": director["Id"], "seasonActor": season_actor["Id"],
             "seriesActor": series_actor["Id"]}
    return stock, password


class EpisodeCastRelay(DIAGNOSTICS["DiagnosticRelay"]):
    def exchange(self):
        path = urlsplit(self.path).path
        if path in {"/fixture/episode-cast-arm", "/fixture/episode-cast-parent-release"}:
            if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            if path.endswith("-arm"):
                self.server.cast_armed = True
            else:
                self.server.parent_released.set()
            return self.reply(200, b"{}")
        return super().exchange()

    do_GET = exchange
    do_POST = exchange

    def catalog_rejection(self, path, query):
        self.parent_check = None
        if self.server.cast_armed and self.command == "GET":
            fields = path.strip("/").split("/")
            stock = self.server.stock
            if len(fields) == 4 and fields[0] == "Users" and fields[2] == "Items" and fields[-1] in {stock["season"], stock["series"]}:
                token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
                owner = bool(token and token[1] in self.server.tokens and fields[1] == stock["viewer"])
                parent = "season" if fields[-1] == stock["season"] else "series"
                self.parent_check = {"parent": parent, "authorized": owner}
                rejection = None
                if not owner:
                    rejection = 403
                elif parent == "season" and self.server.mode == "fallback":
                    rejection = 503
                elif parent == "season" and self.server.mode == "stale":
                    with self.server.lock:
                        self.server.receipt["parentEvents"].append(dict(self.parent_check, status=0))
                    self.server.parent_released.wait(timeout=22)
                    rejection = 503
                if rejection is not None:
                    with self.server.lock:
                        self.server.receipt["parentEvents"].append(dict(self.parent_check, status=rejection))
                    return rejection
        return super().catalog_rejection(path, query)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        # Deliberately mislabel only the otherwise genuine authorized Season
        # response. It must fall through to the exact Series, never adopt this cast.
        if (status == 200 and self.server.mode == "wrong-parent"
                and getattr(self, "parent_check", None) == {"parent": "season", "authorized": True}):
            season = json.loads(body)
            season["SeriesId"] = self.server.stock["neighbor"]
            body = json.dumps(season).encode()
        return super().reply(status, body, content_type, headers)

    def observe_response(self, path, query, body, status):
        if getattr(self, "parent_check", None):
            with self.server.lock:
                self.server.receipt["parentEvents"].append(dict(self.parent_check, status=status))
        super().observe_response(path, query, body, status)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--platform", choices=("tv", "iphone"), default="tv")
    parser.add_argument("--mode", choices=("season", "fallback", "wrong-parent", "refused", "stale"), default="season")
    parser.add_argument("--plugin-build", required=True, type=Path)
    parser.add_argument("--derived-data", required=True, type=Path)
    parser.add_argument("--result-bundle", required=True, type=Path)
    args = parser.parse_args()
    assert not args.result_bundle.exists()
    iphone = args.platform == "iphone"
    if iphone and args.mode == "refused":
        parser.error("The iPhone Person route keeps playback and does not request an early Stop.")
    with TemporaryDirectory(prefix="moonfin-stock-episode-cast-") as temp:
        root = Path(temp)
        create_media(root)
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        (root / "cache").mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache", IMAGE,
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = prepare(address)
            print("Stock Jellyfin 12.4 verified both exact parents, Episode and People.", flush=True)
            with ThreadingHTTPServer(("127.0.0.1", 0), EpisodeCastRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.stock, relay.mode = stock, args.mode
                relay.viewer_id, relay.fixture_item = stock["viewer"], stock["episode"]
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.cast_ids = {stock["seasonActor"], stock["seriesActor"]}
                relay.player_cast = None if iphone else {"stale": "cancel", "refused": "refused"}.get(args.mode, "select")
                relay.iphone_player_cast = "episode" if iphone else None
                if iphone:
                    relay.cast_ids.update((stock["guest"], stock["director"]))
                relay.cast_intercepted, relay.cast_armed = False, False
                relay.lock, relay.released, relay.parent_released = Lock(), Event(), Event()
                relay.receipt = {"events": [], "castEvents": [], "parentEvents": []}
                if iphone:
                    relay.receipt.update(castTitleReads=[], castAppearanceReads=[])
                relay.tokens = set()
                relay.quality_stop = None
                relay.inline_scrub = None
                relay.inline_capture = None
                relay.recognizes_subtitle_reads = True
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                env = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": VIEWER,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED": stock["library"],
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_EPISODE_CAST_STOCK": json.dumps(stock) if not iphone else "",
                    "TEST_RUNNER_MOONFIN_TV_EPISODE_CAST_MODE": args.mode if not iphone else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_EPISODE_CAST_STOCK": json.dumps(stock) if iphone else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_EPISODE_CAST_MODE": args.mode if iphone else "",
                })
                tests = [IPHONE_TEST] if iphone else [SEED, TEST]
                scheme = "MoonfinNative" if iphone else "MoonfinNativeTV"
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", scheme, "-destination", f"id={args.device}",
                        "-derivedDataPath", str(args.derived_data), "-resultBundlePath", str(args.result_bundle),
                        "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", *("-only-testing:" + test for test in tests),
                    ], env=env, check=True)
                    result = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle),
                    ]))
                    assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (len(tests), 0, 0)
                finally:
                    relay.released.set()
                    relay.parent_released.set()
                    relay.shutdown()
                    thread.join()
                    print(json.dumps(relay.receipt, sort_keys=True), flush=True)
                    codecs = DIAGNOSTICS["video_processing"](root / "config")
                    print(json.dumps({"stockHLSVideoProcessing": codecs}), flush=True)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
