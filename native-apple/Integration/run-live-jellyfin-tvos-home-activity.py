#!/usr/bin/env python3
"""Verify native Apple TV Home episode actions with stock Jellyfin and an exact EDL source."""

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
from threading import Lock, Thread
import time
from urllib.parse import parse_qs, urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
SCRIPTS = NATIVE / "Integration"
DVR = runpy.run_path(str(SCRIPTS / "run-live-jellyfin-dvr.py"))
LIBRARY = runpy.run_path(str(SCRIPTS / "run-live-jellyfin-library-browse-search.py"))
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinHomeActivityViewer"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinHomeActivityUsesTheExactEpisodeAndSourceClock"
PARENT_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinHomeEpisodeOpensOnlyItsExactSeries"
WATCHED_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinHomeNextUpMarksOnlyFocusedEpisodeWatched"
RESUME_WATCHED_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinHomeResumeMarksOnlyBookmarkedEpisodeWatched"
RESUME_NEIGHBOR = "The Bookmark Next Door"
RESUME_NEIGHBOR_TICKS = 430_000_000
DECOY_SERIES = "Other Activity Series"
PARENT_OVERVIEW = "Exact parent series for the selected Home Activity episode."
SUCCESSOR_OVERVIEW = "Exact successor of the marked episode."
USERNAME = "home-activity-viewer"
SERIES = "Home Activity Series"
SYNOPSIS = "Exact selected Home Activity episode synopsis."
BOOKMARK = 240_000_000


def make_media(root, cut_length, *, selected_title="Selected Lantern", synopsis=SYNOPSIS, go_to_series=False, mark_watched=False, resume_watched=False):
    clip = root / "episode.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
        "testsrc2=duration=96:size=320x180:rate=24", "-f", "lavfi", "-i",
        "anullsrc=channel_layout=stereo:sample_rate=48000", "-shortest", "-c:v",
        "libx264", "-preset", "ultrafast", "-g", "24", "-pix_fmt", "yuv420p", "-c:a", "aac",
        "-movflags", "+faststart", str(clip),
    ], check=True)
    series = root / "media" / f"{SERIES} (2025)"
    season = series / "Season 01"
    season.mkdir(parents=True)
    overview = f"<plot>{PARENT_OVERVIEW}</plot>" if go_to_series else ""
    (series / "tvshow.nfo").write_text(f"<tvshow><title>{SERIES}</title><year>2025</year>{overview}</tvshow>\n")
    for number, title in enumerate(("Previous Lantern", selected_title, "Next Lantern"), 1):
        stem = season / f"{SERIES} S01E{number:02d}"
        os.link(clip, stem.with_suffix(".mp4"))
        overview = synopsis if number == 2 else ""
        if number == 3 and mark_watched:
            overview = SUCCESSOR_OVERVIEW
        plot = f"<plot>{overview}</plot>" if overview else ""
        stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{title}</title><season>1</season><episode>{number}</episode>"
            f"<aired>2025-01-0{number}</aired>{plot}</episodedetails>\n"
        )
    sidecar = season / "edl"
    sidecar.mkdir()
    (sidecar / f"{SERIES} S01E02.edl").write_text(f"0 {cut_length} 0\n")
    if mark_watched:
        (sidecar / f"{SERIES} S01E03.edl").write_text("0 11 0\n")
    if go_to_series or mark_watched:
        decoy = root / "media" / f"{DECOY_SERIES} (2025)" / "Season 01"
        decoy.mkdir(parents=True)
        (decoy.parent / "tvshow.nfo").write_text(
            f"<tvshow><title>{DECOY_SERIES}</title><year>2025</year><plot>Independent stock series.</plot></tvshow>\n")
        stem = decoy / f"{DECOY_SERIES} S01E01"
        os.link(clip, stem.with_suffix(".mp4"))
        stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{selected_title}</title><season>1</season><episode>1</episode>"
            "<aired>2025-01-01</aired><plot>Same episode title in a different Series.</plot></episodedetails>\n")

    if resume_watched:
        movies = root / "movies"
        movies.mkdir()
        stem = movies / f"{RESUME_NEIGHBOR} (2025)"
        os.link(clip, stem.with_suffix(".mp4"))
        stem.with_suffix(".nfo").write_text(f"<movie><title>{RESUME_NEIGHBOR}</title><year>2025</year></movie>\n")


def prepare(address, scenario, cut_length, *, username=USERNAME, server_name=None, synopsis=SYNOPSIS,
            bookmark_ticks=BOOKMARK, go_to_series=None, mark_watched=None):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    if not version.startswith("12.4"):
        raise RuntimeError(f"Expected stock Jellyfin 12.4, got {version}.")
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": username, "Password": password})
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": username, "Pw": password})
    if login["User"]["Policy"]["IsAdministrator"]:
        raise RuntimeError("The fixture app must use an ordinary viewer.")
    viewer_id = login["User"]["Id"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    config = admin.request("/System/Configuration")
    config["MinResumeDurationSeconds"] = 0
    if server_name:
        config["ServerName"] = server_name
    admin.request("/System/Configuration", "POST", config)
    if server_name and viewer.request("/System/Info/Public")["ServerName"] != server_name:
        raise RuntimeError("The fixture server did not adopt its exact authored display name.")
    resume_watched = bool(mark_watched and scenario == "resume")
    admin.add_library("Home Activity Television", "tvshows", "/media")
    if resume_watched:
        admin.add_library("Home Activity Movies", "movies", "/movies")
    admin.request("/Library/Refresh", "POST")
    for _ in range(45):
        indexed = viewer.request(
            f"/Users/{viewer_id}/Items?Recursive=true&IncludeItemTypes=Episode&Fields=MediaSources,Overview"
        )["Items"]
        episodes = {episode["IndexNumber"]: episode for episode in indexed
                    if episode.get("SeriesName") == SERIES and episode.get("ParentIndexNumber") == 1}
        decoys = [episode for episode in indexed if episode.get("SeriesName") == DECOY_SERIES]
        has_decoy = len(decoys) == 1 and decoys[0].get("Name") == episodes.get(2, {}).get("Name")
        has_successor = episodes.get(3, {}).get("Overview") == SUCCESSOR_OVERVIEW and episodes[3].get("MediaSources")
        neighbors = []
        if resume_watched:
            movies = viewer.request(f"/Users/{viewer_id}/Items?Recursive=true&IncludeItemTypes=Movie")["Items"]
            neighbors = [movie for movie in movies if movie["Name"] == RESUME_NEIGHBOR]
        if set(episodes) == {1, 2, 3} and episodes[2].get("Overview") == synopsis and episodes[2].get("MediaSources") \
                and (not (go_to_series or mark_watched) or has_decoy) and (not mark_watched or has_successor) \
                and (not resume_watched or len(neighbors) == 1):
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the exact titled episodes, synopsis and media sources.")

    item = episodes[2]["Id"]
    source, = episodes[2]["MediaSources"]
    export = viewer.request(f"/Plugins/Edl/ByItem/{item}?" + urlencode({"mediaSourceId": source["Id"]}))
    if export.decode().splitlines() != [f"0 {cut_length} 0"]:
        raise RuntimeError("The ordinary viewer did not receive the exact stock episode EDL.")
    viewer.request("/UserPlayedItems/" + episodes[1]["Id"], "POST")
    if go_to_series or mark_watched:
        decoy, = decoys
        assert decoy["Name"] == episodes[2]["Name"] and decoy["SeriesId"] != episodes[2]["SeriesId"]
        viewer.request("/UserPlayedItems/" + decoy["Id"], "POST")
    neighbor_id = None
    if resume_watched:
        neighbor, = neighbors
        neighbor_id = neighbor["Id"]
        viewer.request(f"/UserItems/{neighbor_id}/UserData", "POST", {"PlaybackPositionTicks": RESUME_NEIGHBOR_TICKS})
        viewer.request(f"/UserFavoriteItems/{neighbor_id}", "POST")
    next_up = scenario == "next-up"
    user_data = f"/UserItems/{item}/UserData"
    if not next_up:
        viewer.request(user_data, "POST", {"PlaybackPositionTicks": bookmark_ticks})
        path = "/UserItems/Resume?MediaTypes=Video"
    else:
        path = f"/Shows/NextUp?UserId={viewer_id}&EnableResumable=false"
    bookmark = 0 if next_up else bookmark_ticks
    if viewer.request(user_data)["PlaybackPositionTicks"] != bookmark:
        raise RuntimeError("The fixture's exact ordinary viewer bookmark was not retained.")
    initial_ids = [entry["Id"] for entry in viewer.request(path)["Items"]]
    expected_ids = {item, neighbor_id} if neighbor_id else {item}
    if len(initial_ids) != len(expected_ids) or set(initial_ids) != expected_ids:
        raise RuntimeError("The ordinary viewer's Jellyfin Home shelf did not contain the exact episode.")
    episode = {"id": item, "source": source["Id"], "title": episodes[2]["Name"], "synopsis": synopsis,
               "action": "Play" if next_up else "Resume",
               "startTicks": cut_length * 10_000_000 if next_up else bookmark_ticks}
    if go_to_series:
        if next_up:
            assert not viewer.request("/UserItems/Resume?MediaTypes=Video")["Items"]
        parent_id = episodes[2]["SeriesId"]
        parent = viewer.request(f"/Users/{viewer_id}/Items/{parent_id}?Fields=Overview")
        seasons = viewer.request(f"/Shows/{parent_id}/Seasons?" + urlencode({"UserId": viewer_id}))["Items"]
        season, = seasons
        assert parent["Id"] == parent_id and parent["Type"] == "Series" and parent["Overview"] == PARENT_OVERVIEW
        episode["parent"] = {
            "id": parent_id, "overview": PARENT_OVERVIEW, "season": season["Id"], "denied": go_to_series == "denied",
            "decoyID": decoy["SeriesId"],
        }
    if mark_watched:
        episode["watched"] = seed_watched_fixture(admin, viewer, viewer_id, episodes, decoy, mark_watched, bookmark, neighbor_id)
        if neighbor_id:
            episode["watched"]["resumeIDs"] = initial_ids
    return {"version": version, "viewer": viewer_id, "episode": episode, "edlCutSeconds": cut_length,
            "bookmarkedTicks": bookmark, "case": scenario}, password


def seed_watched_fixture(admin, viewer, viewer_id, episodes, decoy, disposition, bookmark, neighbor):
    # A distinct ordinary viewer owns a different bookmark on the exact same Episode ID.
    password = secrets.token_urlsafe(18)
    username = "home-activity-watched-peer"
    admin.request("/Users/New", "POST", {"Name": username, "Password": password})
    peer = DVR["Jellyfin"](viewer.address)
    login = peer.request("/Users/AuthenticateByName", "POST", {"Username": username, "Pw": password})
    assert not login["User"]["Policy"]["IsAdministrator"] and login["User"]["Id"] != viewer_id
    peer.authorization += ', Token="' + login["AccessToken"] + '"'
    item, previous, successor = episodes[2], episodes[1], episodes[3]
    peer.request(f"/UserItems/{item['Id']}/UserData", "POST", {"PlaybackPositionTicks": 310_000_000})
    peer.request(f"/UserItems/{successor['Id']}/UserData", "POST", {"PlaybackPositionTicks": 170_000_000})
    for client, ids in ((viewer, (item["Id"], previous["Id"], decoy["Id"])), (peer, (item["Id"],))):
        for item_id in ids:
            client.request("/UserFavoriteItems/" + item_id, "POST")
    source, = successor["MediaSources"]
    exported = viewer.request(f"/Plugins/Edl/ByItem/{successor['Id']}?" + urlencode({"mediaSourceId": source["Id"]}))
    assert exported.decode().splitlines() == ["0 11 0"]
    initial, readback = watched_readback(viewer, peer, item["Id"], previous["Id"], successor["Id"], decoy["Id"], neighbor)
    assert initial["actorSelected"] == {"Played": False, "PlaybackPositionTicks": bookmark, "IsFavorite": True}
    if neighbor:
        assert initial["actorNeighbor"] == {"Played": False, "PlaybackPositionTicks": RESUME_NEIGHBOR_TICKS, "IsFavorite": True}
    assert initial["peerSelected"] == {"Played": False, "PlaybackPositionTicks": 310_000_000, "IsFavorite": True}
    return {"denied": disposition == "denied", "id": successor["Id"], "source": source["Id"],
            "synopsis": successor["Overview"], "startTicks": 110_000_000, "initial": initial,
            "peer": login["User"]["Id"], "readback": readback, "neighbor": neighbor}


def watched_readback(viewer, peer, selected, previous, successor, decoy, neighbor):
    def capture():
        states = {
            "actorSelected": (viewer, selected), "actorPrevious": (viewer, previous),
            "actorSuccessor": (viewer, successor), "actorDecoy": (viewer, decoy),
            "peerSelected": (peer, selected), "peerSuccessor": (peer, successor),
        }
        if neighbor:
            states["actorNeighbor"] = (viewer, neighbor)
        result = {}
        for name, (client, item_id) in states.items():
            data = client.request(f"/UserItems/{item_id}/UserData")
            result[name] = {key: data[key] for key in ("Played", "PlaybackPositionTicks", "IsFavorite")}
        return result

    return capture(), capture


class ActivityRelay(LIBRARY["TVLibraryCardPlaybackRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def request_rejection(self, path, query, body):
        parent = getattr(self.server, "go_to_series", None)
        if parent and parent["denied"] and self.command == "GET" \
                and path == f"/Users/{self.server.viewer_id}/Items/{parent['id']}":
            return 403
        watched = getattr(self.server, "mark_watched", None)
        if watched and watched["denied"] and (self.command, path) == ("POST", "/UserPlayedItems/" + self.server.selected):
            return 403
        return super().request_rejection(path, query, body)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        parent = getattr(self.server, "go_to_series", None)
        if parent:
            route = urlsplit(self.path)
            query = {name.lower(): values[0] for name, values in parse_qs(route.query).items()}
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            authorized = bool(token and token[1] in self.server.tokens)
            with self.server.lock:
                match = re.fullmatch(r"/Users/([^/]+)/Items/([^/]+)", route.path)
                if self.command == "GET" and match and match[2] in {parent["id"], parent["decoyID"]}:
                    self.server.receipt["parents"].append(dict(
                        event="series", item=match[2], status=status, authorized=authorized and match[1] == self.server.viewer_id,
                    ))
                hierarchy = re.fullmatch(r"/Shows/([^/]+)/(Seasons|Episodes)", route.path)
                if self.command == "GET" and hierarchy:
                    ids = [item["Id"] for item in json.loads(body)["Items"]] if status == 200 else []
                    self.server.receipt["hierarchy"].append(dict(
                        event=hierarchy[2], item=hierarchy[1], status=status, ids=ids,
                        authorized=authorized and query.get("userid") == self.server.viewer_id,
                    ))
                if self.command in {"POST", "DELETE"} and (
                    route.path.startswith(("/UserFavoriteItems/", "/UserPlayedItems/")) or route.path.endswith("/UserData")
                ):
                    item = route.path.split("/")[-2 if route.path.endswith("/UserData") else -1]
                    self.server.receipt["writes"].append(dict(event=self.command, item=item, status=status, authorized=authorized))
        watched = getattr(self.server, "mark_watched", None)
        if watched:
            route = urlsplit(self.path)
            query = {name.lower(): values[0] for name, values in parse_qs(route.query).items()}
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            authorized = bool(token and token[1] in self.server.tokens)
            item_route = re.fullmatch(r"/Users/([^/]+)/Items/([^/]+)", route.path)
            with self.server.lock:
                if self.command == "GET" and item_route and item_route[2] == self.server.selected:
                    user_data = json.loads(body).get("UserData", {}) if status == 200 else {}
                    self.server.receipt["watched"].append(dict(
                        event="read", item=item_route[2], status=status, played=user_data.get("Played"),
                        position=user_data.get("PlaybackPositionTicks"),
                        authorized=authorized and item_route[1] == self.server.viewer_id,
                    ))
                if self.command in {"POST", "DELETE"} and (
                    route.path.startswith(("/UserFavoriteItems/", "/UserPlayedItems/")) or route.path.endswith("/UserData")
                ):
                    item = route.path.split("/")[-2 if route.path.endswith("/UserData") else -1]
                    event = "mark" if self.command == "POST" and route.path.startswith("/UserPlayedItems/") else "other"
                    self.server.receipt["watched"].append(dict(event=event, item=item, status=status, authorized=authorized))
                if self.command == "GET" and route.path == "/Shows/NextUp" and status == 200:
                    items = [item["Id"] for item in json.loads(body)["Items"]]
                    self.server.receipt["nextUp"].append(dict(items=items, authorized=authorized and query.get("userid") == self.server.viewer_id))
                if self.command == "GET" and route.path == "/UserItems/Resume" and status == 200:
                    items = [item["Id"] for item in json.loads(body)["Items"]]
                    self.server.receipt["resume"].append(dict(items=items, authorized=authorized))
        return super().reply(status, body, content_type, headers)

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if self.command != "GET":
            return
        if match := re.fullmatch(r"/Plugins/Edl/ByItem/([^/]+)", path):
            event, source = "edl", query.get("mediasourceid")
        elif match := re.fullmatch(r"/(?:Users/[^/]+/)?Items/([^/]+)", path):
            event, source = "details", None
        else:
            return
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            self.server.receipt[event].append(dict(
                event=event, item=match[1], source=source, status=status,
                authorized=bool(token and token[1] in self.server.tokens),
            ))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated Apple TV simulator ID.")
    parser.add_argument("--case", choices=("resume", "next-up", "play-on-select"), required=True)
    parser.add_argument("--go-to-series", choices=("accept", "denied"), help="Verify the locally authorized parent-Series context action.")
    parser.add_argument("--mark-watched", choices=("accept", "denied"), help="Verify the ordinary local Next Up or Continue Watching Mark Watched action.")
    parser.add_argument("--plugin-build", type=Path, required=True, help="Compiled compatible Jellyfin EDL plugin directory.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.mark_watched and (args.case == "play-on-select" or args.go_to_series):
        parser.error("--mark-watched requires Next Up or Resume without the Go to Series fixture.")
    resume_watched = args.case == "resume" and bool(args.mark_watched)
    test = RESUME_WATCHED_UI if resume_watched else WATCHED_UI if args.mark_watched else PARENT_UI if args.go_to_series else UI
    with TemporaryDirectory(prefix="moonfin-stock-tv-home-activity-") as temporary:
        root = Path(temporary)
        for name in ("media", "config", "cache"):
            (root / name).mkdir()
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        cut_seconds = 9 if args.case == "next-up" else 7
        make_media(root, cut_seconds, go_to_series=bool(args.go_to_series), mark_watched=bool(args.mark_watched),
                   resume_watched=resume_watched)
        movie_mount = ["--mount", f"type=bind,source={root / 'movies'},target=/movies,readonly"] if resume_watched else []
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-tv-home-activity",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache", *movie_mount,
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            upstream = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = prepare(upstream, args.case, cut_seconds, go_to_series=args.go_to_series, mark_watched=args.mark_watched)
            with ThreadingHTTPServer(("127.0.0.1", 0), ActivityRelay) as relay:
                relay.upstream = urlsplit(upstream)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = stock["viewer"]
                relay.tokens = set()
                relay.lock = Lock()
                relay.go_to_series = stock["episode"].get("parent")
                relay.mark_watched = stock["episode"].get("watched")
                relay.selected = stock["episode"]["id"]
                readback = relay.mark_watched.pop("readback") if relay.mark_watched else None
                relay.receipt = {key: [] for key in ("transport", "edl", "details", "parents", "hierarchy", "writes", "watched", "nextUp", "resume")}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                environment = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_TV_HOME_ACTIVITY_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_TV_HOME_ACTIVITY_USERNAME": USERNAME,
                    "TEST_RUNNER_MOONFIN_TV_HOME_ACTIVITY_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_TV_HOME_ACTIVITY_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_HOME_ACTIVITY_CASE": args.case,
                    "TEST_RUNNER_MOONFIN_TV_HOME_ACTIVITY_VIEWER": stock["viewer"],
                    "TEST_RUNNER_MOONFIN_TV_HOME_ACTIVITY_EPISODE": json.dumps(stock["episode"]),
                })
                try:
                    status = subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                        "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath",
                        str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                        "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", "-only-testing:" + HOST,
                        "-only-testing:" + test,
                    ], env=environment).returncode
                    if status == 0:
                        summary = json.loads(subprocess.check_output([
                            "xcrun", "xcresulttool", "get", "test-results", "summary",
                            "--path", str(args.result_bundle.resolve()),
                        ]))
                        assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
                        if readback:
                            final = readback()
                            initial = relay.mark_watched["initial"]
                            for key in ("actorPrevious", "actorDecoy", "peerSelected", "peerSuccessor"):
                                assert final[key] == initial[key], (key, final[key])
                            accepted = args.mark_watched == "accept"
                            expected = initial["actorSelected"]
                            if accepted:
                                expected = {**expected, "Played": True, "PlaybackPositionTicks": 0}
                            assert final["actorSelected"] == expected, final["actorSelected"]
                            if resume_watched:
                                assert final["actorNeighbor"] == initial["actorNeighbor"]
                                assert final["actorSuccessor"] == initial["actorSuccessor"]
                            elif accepted:
                                assert final["actorSuccessor"]["PlaybackPositionTicks"] > relay.mark_watched["startTicks"]
                            else:
                                assert final["actorSuccessor"] == initial["actorSuccessor"]
                            relay.receipt["readback"] = final
                finally:
                    with relay.lock:
                        args.receipt.write_text(json.dumps({"stock": stock, **relay.receipt}, indent=2) + "\n")
                    relay.shutdown()
                    thread.join()
        finally:
            subprocess.check_output(["docker", "stop", container])
    return status


if __name__ == "__main__":
    raise SystemExit(main())
