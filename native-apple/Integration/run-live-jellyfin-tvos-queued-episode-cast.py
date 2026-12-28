#!/usr/bin/env python3
"""Verify exact cast ownership after a native Apple TV Jellyfin episode transition."""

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
CAST = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-episode-cast.py"))
DVR = CAST["DVR"]
DIAGNOSTICS = CAST["DIAGNOSTICS"]
LIBRARY = "Queued Cast Stock Library"
SERIES = "Queued Cast Stock Series"
VIEWER = "Queued Cast Stock Viewer"
PARENT_ACTOR = "Queued Cast Season Actor"
ORIGINAL_ACTOR = "Queued Cast Original Actor"
SUCCESSOR_ACTOR = "Queued Cast Successor Actor"
ORIGINAL_CREW = "Queued Cast Original Director"
SUCCESSOR_CREW = "Queued Cast Successor Director"
EPISODES = (
    ("Queued Cast Original", ORIGINAL_ACTOR, "Old Analyst", ORIGINAL_CREW, 30, 4),
    ("Queued Cast Successor", SUCCESSOR_ACTOR, "New Engineer", SUCCESSOR_CREW, 100, 9),
)
SEED = CAST["SEED"]
TEST = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockAppleTVQueueShowsTheExactSuccessorEpisodeCast"


def create_media(root):
    series = root / "media" / SERIES
    season = series / "Season 01"
    (season / "edl").mkdir(parents=True)
    actor = CAST["actor"]
    (series / "tvshow.nfo").write_text(f"<tvshow><title>{SERIES}</title>{actor(PARENT_ACTOR, 'Season Captain')}</tvshow>\n")
    (season / "season.nfo").write_text("<season><seasonnumber>1</seasonnumber></season>\n")
    for index, (title, name, role, director, runtime, cut) in enumerate(EPISODES, 1):
        stem = season / f"{SERIES} S01E{index:02}"
        DIAGNOSTICS["write_movie"](stem.with_suffix(".mp4"), "libx264", "640x360", duration=runtime,
                                  color="navy" if index == 1 else "green")
        stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{title}</title><season>1</season><episode>{index}</episode>"
            f"{actor(name, role)}<director>{director}</director></episodedetails>\n")
        (season / "edl" / (stem.name + ".edl")).write_text(f"0 {cut} 0\n")
        (season / (stem.name + ".en.srt")).write_text("1\n00:00:10,000 --> 00:00:20,000\nAuthorized episode caption\n")


def prepare(address):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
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
    search = urlencode({"Recursive": "true", "IncludeItemTypes": "Series", "SearchTerm": SERIES})
    for _ in range(45):
        series = viewer.request(f"/Users/{owner}/Items?{search}")["Items"]
        if len(series) == 1:
            series_id = series[0]["Id"]
            episodes = viewer.request(f"/Shows/{series_id}/Episodes?UserId={owner}&Fields=Overview,Genres")["Items"]
            if len(episodes) == 2 and {row.get("IndexNumber") for row in episodes} == {1, 2}:
                break
        sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index both authorized episodes.")
    assert not any(row.get("People") for row in episodes), "The native lightweight episode-list query must omit cast."
    first, second = sorted(episodes, key=lambda row: row["IndexNumber"])
    season_id = first["SeasonId"]
    assert first["SeriesId"] == second["SeriesId"] == series_id and second["SeasonId"] == season_id

    def detail(item):
        return viewer.request(f"/Users/{owner}/Items/{item}?Fields=People,MediaSources")

    series = detail(series_id)
    parent, = [person for person in series["People"] if person["Name"] == PARENT_ACTOR]
    seed_season = admin.request(f"/Items/{season_id}")
    seed_season["People"] = [parent]
    admin.request(f"/Items/{season_id}", "POST", seed_season)
    actual_season = detail(season_id)
    assert actual_season["Type"] == "Season" and actual_season["SeriesId"] == series_id
    assert [(row["Id"], row["Role"]) for row in actual_season["People"]] == [(parent["Id"], "Season Captain")]
    stock = {"owner": owner, "series": series_id, "season": season_id, "parent": parent["Id"]}
    for key, row, (_, name, role, director, runtime, cut) in zip(("first", "second"), (first, second), EPISODES):
        item_id = row["Id"]
        episode = detail(item_id)
        guest, = [person for person in episode["People"] if person["Name"] == name]
        crew, = [person for person in episode["People"] if person["Name"] == director]
        update = admin.request(f"/Items/{item_id}")
        update["People"] = [dict(person, Type="GuestStar") if person["Id"] == guest["Id"] else person
                            for person in episode["People"]]
        admin.request(f"/Items/{item_id}", "POST", update)
        actual = detail(item_id)
        source, = actual["MediaSources"]
        assert actual["Type"] == "Episode" and source["Container"] == "mp4"
        assert actual["RunTimeTicks"] == runtime * 10_000_000
        assert [(person["Type"], person["Role"]) for person in actual["People"] if person["Id"] == guest["Id"]] == [
            ("GuestStar", role)
        ]
        assert viewer.request(f"/Plugins/Edl/ByItem/{item_id}?mediaSourceId={source['Id']}").decode().splitlines() == [f"0 {cut} 0"]
        for person in [guest, crew]:
            record = detail(person["Id"])
            assert (record["Id"], record["Name"], record["Type"]) == (person["Id"], person["Name"], "Person")
        stock[key] = {"id": item_id, "source": source["Id"], "actor": guest["Id"], "crew": crew["Id"],
                      "runtime": runtime * 10_000_000, "opening": cut * 10_000_000}
    assert detail(parent["Id"])["Type"] == "Person"
    stock["library"], = [row["Id"] for row in viewer.request(f"/Users/{owner}/Views")["Items"] if row["Name"] == LIBRARY]
    return stock, password


class QueuedCastRelay(DIAGNOSTICS["DiagnosticRelay"]):
    def exchange(self):
        path = urlsplit(self.path).path
        if path in {"/fixture/cast-arm", "/fixture/release-original", "/fixture/release-successor", "/fixture/release-title"}:
            if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key or self.command != "POST":
                return self.reply(404)
            action = path.rsplit("/", 1)[-1]
            if action == "cast-arm":
                self.server.armed = True
            else:
                self.server.gates[action].set()
            return self.reply(200, b"{}")
        return super().exchange()

    do_GET = exchange
    do_POST = exchange

    def is_fixture_owner(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return bool(token and token[1] in self.server.tokens)

    def accepted(self, story):
        return any(event["event"] == "stop" and event["item"] == self.server.stock[story]["id"]
                   and event["status"] == 204 and event["authorized"] for event in self.server.receipt["events"])

    def request_rejection(self, path, query, body):
        if path == "/Sessions/Playing/Stopped" and self.is_fixture_owner():
            report = json.loads(body)
            for story, gate in [("first", "release-original"), ("second", "release-successor")]:
                episode = self.server.stock[story]
                if (report.get("ItemId"), report.get("MediaSourceId")) != (episode["id"], episode["source"]):
                    continue
                with self.server.lock:
                    if story in self.server.held_stops:
                        return None
                    self.server.held_stops.add(story)
                    self.server.receipt["heldStops"].append({
                        "episode": story, "session": report.get("PlaySessionId"), "ticks": report.get("PositionTicks"),
                    })
                if story == "first" and self.server.mode == "refused":
                    self.observe_response(path, query, body, 409)
                    return 409
                if not self.server.gates[gate].wait(timeout=32):
                    self.observe_response(path, query, body, 409)
                    return 409
                return None
        return super().request_rejection(path, query, body)

    def catalog_rejection(self, path, query):
        self.check = None
        fields = path.strip("/").split("/")
        if self.server.armed and self.command == "GET" and len(fields) == 4 and fields[0] == "Users" and fields[2] == "Items":
            stock = self.server.stock
            item = fields[-1]
            routes = {
                stock["first"]["id"]: "original", stock["second"]["id"]: "successor",
                stock["season"]: "season", stock["series"]: "series", stock["second"]["actor"]: "successorPerson",
                stock["second"]["crew"]: "successorCrewPerson", stock["parent"]: "seasonPerson",
                stock["first"]["actor"]: "originalPerson", stock["first"]["crew"]: "originalCrewPerson",
            }
            # Movie/episode startup separately requests chapters and streams.
            # Only the detailed People payload is part of the cast lookup ledger.
            is_episode = item in {stock["first"]["id"], stock["second"]["id"]}
            requested_fields = query.get("fields", "").lower().split(",")
            if item in routes and (not is_episode or "people" in requested_fields):
                with self.server.lock:
                    self.check = {"kind": routes[item], "authorized": self.is_fixture_owner() and fields[1] == stock["owner"],
                                  "afterOriginalStop": self.accepted("first"), "afterSuccessorStop": self.accepted("second")}
                if (self.server.mode == "stale" and routes[item] == "successor" and self.check["afterOriginalStop"]
                        and self.check["authorized"]):
                    with self.server.lock:
                        self.server.receipt["catalog"].append(dict(self.check, status=0))
                    self.server.gates["release-title"].wait(timeout=25)
                    with self.server.lock:
                        self.server.receipt["catalog"].append(dict(self.check, status=503))
                    return 503
        return super().catalog_rejection(path, query)

    def observe_response(self, path, query, body, status):
        if getattr(self, "check", None):
            with self.server.lock:
                self.server.receipt["catalog"].append(dict(self.check, status=status))
        super().observe_response(path, query, body, status)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--mode", choices=("manual", "next-up", "autoplay", "refused", "stale"), default="manual")
    parser.add_argument("--plugin-build", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("--result-bundle must be fresh")
    with TemporaryDirectory(prefix="moonfin-stock-queued-episode-cast-") as temp:
        root = Path(temp)
        create_media(root)
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        (root / "cache").mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache", "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = prepare(address)
            print("Stock Jellyfin verified both EDL editions, genuine Person/Season records and the lightweight list without People.", flush=True)
            with ThreadingHTTPServer(("127.0.0.1", 0), QueuedCastRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.stock, relay.mode = stock, args.mode
                relay.viewer_id, relay.fixture_item = stock["owner"], stock["first"]["id"]
                relay.armed = False
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.lock, relay.released = Lock(), Event()
                relay.gates = {gate: Event() for gate in ("release-original", "release-successor", "release-title")}
                relay.tokens, relay.held_stops = set(), set()
                relay.receipt = {"events": [], "catalog": [], "heldStops": []}
                relay.quality_stop = relay.inline_scrub = relay.inline_capture = None
                relay.recognizes_subtitle_reads = True
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                env = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": VIEWER,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED": stock["library"],
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_QUEUED_CAST_STOCK": json.dumps(stock),
                    "TEST_RUNNER_MOONFIN_TV_QUEUED_CAST_MODE": args.mode,
                })
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", "MoonfinNativeTV", "-destination", f"id={args.device}",
                        "-derivedDataPath", str(args.derived_data), "-resultBundlePath", str(args.result_bundle),
                        "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", f"-only-testing:{SEED}", f"-only-testing:{TEST}",
                    ], env=env, check=True)
                    result = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle),
                    ]))
                    assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (2, 0, 0)
                finally:
                    for gate in relay.gates.values():
                        gate.set()
                    relay.shutdown()
                    thread.join()
                    print(json.dumps(relay.receipt, sort_keys=True), flush=True)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
