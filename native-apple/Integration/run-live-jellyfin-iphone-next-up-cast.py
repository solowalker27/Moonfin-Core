#!/usr/bin/env python3
"""Verify current iPhone Cast credits after stock Jellyfin Next Up or a manual Episodes pick."""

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
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
EPISODE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-episode-cast.py"))
DVR = EPISODE["DVR"]
SERIES = EPISODE["SERIES"]
VIEWER = EPISODE["VIEWER"]
SUCCESSOR_GUEST = "Episode Cast Successor Guest"
SUCCESSOR_DIRECTOR = "Episode Cast Successor Director"
SUCCESSOR_EDL = "0 9 0\n"
NEXT_UP_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                "testStockIPhoneAutomaticNextUpHydratesOnlyTheActiveEpisodeCast")
MANUAL_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
               "testStockIPhoneManualEpisodesPreservesTheConfirmedSuccessorCast")


def create_media(root):
    EPISODE["create_media"](root)
    season = root / "media" / SERIES / "Season 01"
    second = season / f"{SERIES} S01E02"
    second.with_suffix(".nfo").write_text(
        "<episodedetails><title>Episode Cast Neighbor</title><season>1</season><episode>2</episode>"
        f"{EPISODE['actor'](EPISODE['SEASON_ACTOR'], 'Season Captain')}"
        f"{EPISODE['actor'](SUCCESSOR_GUEST, 'Successor Engineer')}"
        f"<director>{SUCCESSOR_DIRECTOR}</director></episodedetails>\n")
    (season / "edl" / f"{second.name}.edl").write_text(SUCCESSOR_EDL)


def prepare(address):
    stock, password = EPISODE["prepare"](address)
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    assert login["User"]["Id"] == stock["viewer"] and not login["User"]["Policy"]["IsAdministrator"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    path = f"/Users/{stock['viewer']}/Items"
    fields = urlencode({"Fields": "People,MediaSources,ParentId"})
    first = viewer.request(f"{path}/{stock['episode']}?{fields}")
    neighbor = viewer.request(f"{path}/{stock['neighbor']}?{fields}")
    source, = neighbor["MediaSources"]
    assert (neighbor["Type"], neighbor["SeriesId"], neighbor["SeasonId"]) == ("Episode", stock["series"], stock["season"])
    assert (neighbor["Id"], source["Id"]) != (stock["episode"], stock["source"]) and source["Container"] == "mp4"
    guest, = [person for person in neighbor["People"] if person["Name"] == SUCCESSOR_GUEST]
    director, = [person for person in neighbor["People"] if person["Name"] == SUCCESSOR_DIRECTOR]
    assert (guest["Type"], guest["Role"], director["Type"]) == ("Actor", "Successor Engineer", "Director")
    assert {guest["Id"], director["Id"]}.isdisjoint({person["Id"] for person in first["People"]})
    for person in (guest, director):
        item = viewer.request(f"{path}/{person['Id']}")
        assert (item["Id"], item["Name"], item["Type"]) == (person["Id"], person["Name"], "Person")
    query = urlencode({"UserId": stock["viewer"], "SeasonId": stock["season"], "Fields": "Overview,Genres"})
    page = viewer.request(f"/Shows/{stock['series']}/Episodes?{query}")
    compact, = [row for row in page["Items"] if row["Id"] == neighbor["Id"]]
    assert not compact.get("People"), "This test needs the genuine lightweight Next Up response."
    assert viewer.request(f"/Plugins/Edl/ByItem/{neighbor['Id']}?mediaSourceId={source['Id']}").decode().splitlines() == (
        SUCCESSOR_EDL.splitlines())
    stock.update(neighborSource=source["Id"], neighborGuest=guest["Id"], neighborDirector=director["Id"],
                 originalRuntime=first["RunTimeTicks"])
    return stock, password


class NextUpCastRelay(EPISODE["EpisodeCastRelay"]):
    def authorized(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return bool(token and token[1] in self.server.tokens)

    def request_rejection(self, path, query, body):
        server = self.server
        if (server.mode == "denied-credits" and self.command == "GET"
                and path == f"/Users/{server.viewer_id}/Items/{server.stock['neighbor']}"
                and "people" in query.get("fields", "").lower().split(",")):
            self.observe_response(path, query, body, 403)
            return 403
        if self.command != "POST" or path != "/Sessions/Playing/Stopped" or not body or not self.authorized():
            return None
        report = json.loads(body)
        with server.lock:
            original = next((row for row in server.receipt["events"]
                             if row["event"] == "start" and row["item"] == server.stock["episode"]), None)
            if (server.cast_intercepted or original is None
                    or (report.get("ItemId"), report.get("MediaSourceId"), report.get("PlaySessionId"))
                    != (original["item"], original["source"], original["session"])):
                return None
            server.cast_intercepted = True
            server.receipt["events"].append(dict(original, event="stopPending", ticks=report.get("PositionTicks")))
        if server.released.wait(timeout=27) and server.mode != "refused":
            return None
        self.observe_response(path, query, body, 409)
        return 409

    def observe_response(self, path, query, body, status):
        server = self.server
        stock = server.stock
        parts = path.strip("/").split("/")
        if (self.command == "GET" and len(parts) == 4 and parts[0] == "Users" and parts[2] == "Items"
                and parts[3] in (stock["episode"], stock["neighbor"])):
            with server.lock:
                server.receipt["episodeReads"].append({
                    "item": parts[3], "status": status,
                    "authorized": self.authorized() and parts[1] == stock["viewer"],
                    "peopleRequested": "people" in query.get("fields", "").lower().split(","),
                    "oldStopAccepted": any(row["event"] == "stop" and row["item"] == stock["episode"]
                                           and row["status"] == 204 for row in server.receipt["events"]),
                })
        super().observe_response(path, query, body, status)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        path = urlsplit(self.path)
        stock = self.server.stock
        if (status == 200 and self.command == "GET" and path.path == f"/Shows/{stock['series']}/Episodes"):
            response = json.loads(body)
            successor = next((row for row in response["Items"] if row["Id"] == stock["neighbor"]), None)
            if successor is not None:
                with self.server.lock:
                    self.server.receipt["compactLists"].append({
                        "authorized": self.authorized(),
                        "hasPeople": bool(successor.get("People")),
                    })
        return super().reply(status, body, content_type, headers)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--mode", choices=("automatic", "play-next", "refused", "denied-credits", "manual"), default="automatic")
    parser.add_argument("--plugin-build", required=True, type=Path)
    parser.add_argument("--derived-data", required=True, type=Path)
    parser.add_argument("--result-bundle", required=True, type=Path)
    args = parser.parse_args()
    assert not args.result_bundle.exists()
    with TemporaryDirectory(prefix="moonfin-stock-iphone-next-up-cast-") as temp:
        root = Path(temp)
        create_media(root)
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        (root / "cache").mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache", EPISODE["IMAGE"],
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = prepare(address)
            print("Stock verified two exact playable Episodes and a lightweight successor without People.", flush=True)
            with ThreadingHTTPServer(("127.0.0.1", 0), NextUpCastRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.stock, relay.mode = stock, args.mode
                relay.viewer_id, relay.fixture_item = stock["viewer"], stock["episode"]
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.cast_ids = {stock[label] for label in ("guest", "director", "seasonActor", "seriesActor",
                                                             "neighborGuest", "neighborDirector")}
                relay.player_cast = None
                relay.iphone_player_cast = "next-up"
                relay.cast_intercepted, relay.cast_armed = False, False
                relay.lock, relay.released, relay.parent_released = Lock(), Event(), Event()
                relay.receipt = {"events": [], "castEvents": [], "parentEvents": [], "castTitleReads": [],
                                 "castAppearanceReads": [], "compactLists": [], "episodeReads": []}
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
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_IPHONE_NEXT_UP_CAST_STOCK": json.dumps(stock),
                    "TEST_RUNNER_MOONFIN_IPHONE_NEXT_UP_CAST_MODE": args.mode,
                })
                test = MANUAL_TEST if args.mode == "manual" else NEXT_UP_TEST
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", "MoonfinNative", "-destination", f"id={args.device}",
                        "-derivedDataPath", str(args.derived_data), "-resultBundlePath", str(args.result_bundle),
                        "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", f"-only-testing:{test}",
                    ], env=env, check=True)
                    result = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle),
                    ]))
                    assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (1, 0, 0)
                finally:
                    relay.released.set()
                    relay.parent_released.set()
                    relay.shutdown()
                    thread.join()
                    print(json.dumps(relay.receipt, sort_keys=True), flush=True)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
