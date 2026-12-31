#!/usr/bin/env python3
"""Run signed Home shelf failure and recovery against a disposable stock Jellyfin."""

import argparse
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import shutil
from socket import SHUT_RDWR
import subprocess
import tempfile
from threading import Event, Lock, Thread
import time
from urllib.parse import parse_qs, urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
DVR = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-dvr.py"))
TEST = ("MoonfinNativeUITests/HomeVisibilityUITests/"
        "testStockJellyfinHomeRetainsFailedResumeShelfUntilAnAuthorizedRefresh")
HOSTED_TEST = ("MoonfinNativeTests/HomeResumeShelfLiveTests/"
               "testStockJellyfinDistinguishesATransientShelfFailureFromAnEmptyOrDeniedRead")
AUTOMATIC_TEST = ("MoonfinNativeUITests/HomeVisibilityUITests/"
                  "testStockJellyfinHomeAutomaticallyReloadsOnRealTransportRecovery")
NEXT_UP_TEST = ("MoonfinNativeUITests/HomeVisibilityUITests/"
                "testStockJellyfinHomeRetainsNextUpThroughAnIsolatedTemporaryFailure")
NEXT_UP_HOSTED_TEST = ("MoonfinNativeTests/HomeNextUpShelfLiveTests/"
                       "testStockJellyfinRetainedNextUpKeepsItsCutoffAndDoesNotCrossWindowChanges")
ACTIVITY_ACTION_TEST = ("MoonfinNativeUITests/HomeVisibilityUITests/"
                        "testStockJellyfinHomeContextResumesAndPlaysThroughExactDetails")
HOME_PRESENTATION_TEST = ("MoonfinNativeUITests/HomeVisibilityUITests/"
                          "testStockJellyfinHomeDescriptionAndProgressStayIndependentAndViewerScoped")
HOME_UNWATCHED_TEST = ("MoonfinNativeUITests/HomeVisibilityUITests/"
                       "testStockJellyfinLibraryAndHomePostersUseIndependentViewerVisibility")
TV_HOME_VISIBILITY_TEST = ("MoonfinNativeTVUITests/HomeVisibilityUITests/"
                           "testAppleTVStockJellyfinHomeCardVisibilityIsIndependentAndViewerScoped")
TV_HOME_CAROUSEL_TEST = ("MoonfinNativeTVUITests/HomeVisibilityUITests/"
                         "testAppleTVStockJellyfinCarouselMovesBetweenExactHomeRows")
TV_HOME_VISIBILITY_SEED = "MoonfinNativeTVTests/LiveTVChannelPickerTests/testSeedAppleTVStockHomeVisibilityViewers"
LIBRARY_POSTER_CONTRACT = ("MoonfinNativeTests/LibraryBrowsingPreferencesTests/"
                           "testJellyfinLibraryPosterPreferencesAndExactViewerWatchData")
HOME_PRESENTATION_PLOT = "The lighthouse lamp paints one stripe across the water."
USERNAME = "home-viewer"
SERIES = "Home Next Up Series"
TITLES = ("Home Original Bookmark", "Home Replacement Bookmark", "Home Unaffected Movie")


def arrange_movies(root, administrator, viewer, viewer_id, *, separate_library=False, home_presentation=False):
    template = root / "template.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
        "testsrc2=duration=60:size=320x180:rate=24", "-c:v", "libx264", "-preset", "ultrafast",
        "-pix_fmt", "yuv420p", str(template),
    ], check=True)
    media = root / "media"
    if separate_library:
        media /= "movies"
        media.mkdir()
    for title in TITLES:
        directory = media / (title + " (2025)")
        directory.mkdir()
        stem = directory / directory.name
        shutil.copyfile(template, stem.with_suffix(".mp4"))
        plot = f"<plot>{HOME_PRESENTATION_PLOT}</plot>" if home_presentation and title == TITLES[0] else ""
        stem.with_suffix(".nfo").write_text(f"<movie><title>{title}</title><year>2025</year>{plot}</movie>\n")

    options = administrator.request("/System/Configuration")
    options["MinResumeDurationSeconds"] = 0
    administrator.request("/System/Configuration", "POST", options)
    administrator.add_library("Home Recovery Movies", "movies", "/media/movies" if separate_library else "/media")
    administrator.request("/Library/Refresh", "POST")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "Fields": "MediaSources"})
    for _ in range(45):
        items = viewer.request(f"/Users/{viewer_id}/Items?{query}")["Items"]
        by_name = {item["Name"]: item for item in items}
        if all(title in by_name for title in TITLES):
            return [by_name[title] for title in TITLES]
        time.sleep(1)
    raise RuntimeError("Stock Jellyfin did not index the ordinary viewer’s exact fixture titles.")


def arrange_episodes(root, administrator, viewer, viewer_id, *, name=SERIES, existing_library=False):
    series = root / "media" / "series" / (name + " (2025)")
    season = series / "Season 01"
    season.mkdir(parents=True)
    (series / "tvshow.nfo").write_text(f"<tvshow><title>{name}</title><year>2025</year></tvshow>\n")
    for number in (1, 2, 3):
        stem = season / f"{name} S01E{number:02d}"
        shutil.copyfile(root / "template.mp4", stem.with_suffix(".mp4"))
        stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>Journey {number}</title><season>1</season>"
            f"<episode>{number}</episode><aired>2025-01-0{number}</aired></episodedetails>\n"
        )

    if not existing_library:
        administrator.add_library("Home Next Up Television", "tvshows", "/media/series")
    administrator.request("/Library/Refresh", "POST")
    show_query = urlencode({"Recursive": "true", "IncludeItemTypes": "Series"})
    for _ in range(45):
        shows = viewer.request(f"/Users/{viewer_id}/Items?{show_query}")["Items"]
        show = next((item for item in shows if item["Name"] == name), None)
        if show is not None:
            episodes = viewer.request(f"/Shows/{show['Id']}/Episodes?UserId={viewer_id}")["Items"]
            by_number = {item.get("IndexNumber"): item for item in episodes
                         if item["Type"] == "Episode" and item.get("ParentIndexNumber") == 1}
            if set(by_number) == {1, 2, 3}:
                return [by_number[number] for number in (1, 2, 3)]
        time.sleep(1)
    raise RuntimeError("Stock Jellyfin did not index all three exact Next Up episodes.")


class Fixture:
    def __init__(self, upstream, viewer, viewer_id, movies, episodes=None):
        self.upstream = upstream
        self.viewer = viewer
        self.viewer_id = viewer_id
        self.old, self.new, self.healthy = movies
        self.episodes = episodes
        self.next_up_status = None
        self.key = secrets.token_urlsafe(24)
        self.lock = Lock()
        self.app_tokens = {}
        self.presentation_peer = None
        self.favorite_shows = None
        self.favorite_reads = []
        self.presentation_writes = []
        self.presentation_playback = []
        self.playing = None
        self.mode = "live"
        self.transport_down = False
        self.ping_status = None
        self.resume_gate = Event()
        self.resume_gate.set()
        self.counts = dict(resumeFailures=0, resumeSuccesses=0, latestReads=0, wrongViewer=0,
                           pingSuccesses=0, pingDrops=0, pingUnavailable=0, pingDenied=0, fixtureDrops=0, heldResumeReads=0,
                           nextUpSuccesses=0, nextUpFailures=0, nextUpDenials=0)
        viewer.seed_resume_bookmark(self.old, viewer_id)
        self.require_resume([self.old["Id"]])
        if self.episodes:
            self.viewer.request("/UserPlayedItems/" + self.episodes[0]["Id"], "POST")
            self.require_next_up([self.episodes[1]["Id"]])

    def presentation_receipt(self):
        peer, peer_id = self.presentation_peer
        bookmark_path = f"/UserItems/{self.old['Id']}/UserData"

        def status(client):
            data = client.request(bookmark_path)
            return {"bookmark": data["PlaybackPositionTicks"], "played": data["Played"]}

        users = {self.viewer_id: "viewer", peer_id: "peer"}
        with self.lock:
            return {"viewer": status(self.viewer), "peer": status(peer),
                    "signedIn": sorted({users[user] for user in self.app_tokens.values()}),
                    "writes": list(self.presentation_writes), "playback": list(self.presentation_playback)}

    def favorite_counts(self, client, user_id):
        query = urlencode({"IncludeItemTypes": "Series", "Recursive": "true", "Filters": "IsFavorite",
                           "SortBy": "SortName", "Limit": 18, "Fields": "Overview,Genres"})
        items = client.request(f"/Users/{user_id}/Items?{query}")["Items"]
        by_id = {row["Id"]: row for row in items}
        if set(by_id) != set(self.favorite_shows.values()):
            raise RuntimeError("The exact stock Favorite Shows query returned unexpected titles.")
        states = {}
        for key, item_id in self.favorite_shows.items():
            row = by_id[item_id]
            is_finished = key == "finished"
            if row["Type"] != "Series" or not row["UserData"]["IsFavorite"] or row["UserData"]["Played"] != is_finished:
                raise RuntimeError("Stock Favorite Shows returned inconsistent typed viewer UserData.")
            states[key] = row["UserData"]["UnplayedItemCount"]
        return states

    def unwatched_receipt(self):
        peer, peer_id = self.presentation_peer
        with self.lock:
            return {"viewer": self.favorite_counts(self.viewer, self.viewer_id),
                    "peer": self.favorite_counts(peer, peer_id),
                    "favoriteReads": sorted(set(self.favorite_reads)),
                    "signedIn": sorted({"viewer" if user == self.viewer_id else "peer"
                                        for user in self.app_tokens.values()}),
                    "writes": list(self.presentation_writes), "playback": list(self.presentation_playback)}

    def require_next_up(self, expected):
        query = urlencode({"UserId": self.viewer_id, "Limit": "18"})
        rows = self.viewer.request(f"/Shows/NextUp?{query}")["Items"]
        if [row["Id"] for row in rows] != expected:
            raise RuntimeError("Stock Jellyfin did not return the exact expected Next Up episodes.")

    def requires_latest(self):
        latest = self.viewer.request(f"/Users/{self.viewer_id}/Items/Latest?Limit=18")
        if not latest:
            raise RuntimeError("The unrelated stock Recently Added service must remain populated.")

    def require_resume(self, expected):
        scope = urlencode({"MediaTypes": "Video"})
        rows = self.viewer.request(f"/UserItems/Resume?{scope}")["Items"]
        if [row["Id"] for row in rows] != expected:
            raise RuntimeError("Stock Jellyfin did not return the exact expected bookmarks.")

    def control(self, action):
        with self.lock:
            if action == "fail":
                self.mode = "offline"
            elif action == "deny":
                self.mode = "denied"
            elif action == "restore":
                self.mode = "live"
            elif action == "transport-down":
                self.transport_down = True
            elif action == "probe-503":
                self.transport_down = False
                self.ping_status = 503
                self.replace_bookmark()
            elif action == "probe-403":
                self.ping_status = 403
            elif action == "probe-healthy":
                self.ping_status = None
            elif action == "recover":
                self.replace_bookmark()
                self.mode = "live"
            elif action == "hold-resume":
                self.resume_gate.clear()
            elif action == "release-resume":
                self.resume_gate.set()
            elif action == "next-fail":
                self.next_up_status = 503
            elif action == "next-deny":
                self.next_up_status = 403
            elif action == "next-restore":
                self.next_up_status = None
            elif action == "next-recover":
                self.viewer.request("/UserPlayedItems/" + self.episodes[1]["Id"], "POST")
                self.require_next_up([self.episodes[2]["Id"]])
                self.next_up_status = None
            elif action == "next-empty":
                self.viewer.request("/UserPlayedItems/" + self.episodes[2]["Id"], "POST")
                self.require_next_up([])
                self.requires_latest()
            elif action == "empty":
                self.viewer.request("/UserPlayedItems/" + self.new["Id"], "POST")
                self.require_resume([])
            return self.counts.copy()

    def replace_bookmark(self):
        self.viewer.request("/UserPlayedItems/" + self.old["Id"], "POST")
        self.viewer.seed_resume_bookmark(self.new, self.viewer_id)
        self.require_resume([self.new["Id"]])


class Relay(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    @property
    def fixture(self):
        return self.server.fixture

    def reply(self, status, body=b"", content_type="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def drop_transport(self):
        self.close_connection = True
        self.connection.shutdown(SHUT_RDWR)

    def exchange(self):
        route = urlsplit(self.path)
        if route.path.startswith("/fixture/"):
            action = route.path.removeprefix("/fixture/")
            method = "GET" if action in {"state", "transport-check", "playing", "home-presentation", "home-unwatched"} else "POST"
            actions = {"state", "fail", "recover", "deny", "restore", "empty",
                       "transport-down", "transport-check", "probe-503", "probe-403", "probe-healthy",
                       "hold-resume", "release-resume"}
            if self.fixture.episodes:
                actions.update({"next-fail", "next-deny", "next-restore", "next-recover", "next-empty"})
            if self.fixture.playing is not None:
                actions.add("playing")
            if self.fixture.presentation_peer is not None:
                actions.add("home-presentation")
            if self.fixture.favorite_shows is not None:
                actions.add("home-unwatched")
            if (self.headers.get("X-Moonfin-Fixture-Key") != self.fixture.key or self.command != method
                    or action not in actions):
                return self.reply(404)
            if action == "transport-check":
                with self.fixture.lock:
                    if self.fixture.transport_down:
                        self.fixture.counts["fixtureDrops"] += 1
                        return self.drop_transport()
                return self.reply(200)
            if action == "playing":
                receipt = self.fixture.playing()
            elif action == "home-presentation":
                receipt = self.fixture.presentation_receipt()
            elif action == "home-unwatched":
                receipt = self.fixture.unwatched_receipt()
            else:
                receipt = self.fixture.control(action)
            return self.reply(200, json.dumps(receipt).encode())

        query = {key.lower(): value for key, value in parse_qs(route.query).items()}
        resume = route.path == "/UserItems/Resume" and query.get("mediatypes") == ["Video"]
        latest = route.path.endswith("/Items/Latest")
        next_up = self.fixture.episodes is not None and route.path == "/Shows/NextUp"
        ping = route.path == "/System/Ping"
        favorite_series = (self.fixture.favorite_shows is not None and route.path.endswith("/Items")
                           and query.get("includeitemtypes") == ["Series"] and query.get("filters") == ["IsFavorite"])
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        wait_for_resume_release = False
        if resume or latest or ping or next_up or favorite_series:
            with self.fixture.lock:
                viewer_id = self.fixture.app_tokens.get(token[1]) if token else None
                requested_user = query.get("userid", [viewer_id])
                correct_user = viewer_id is not None and requested_user == [viewer_id]
                if next_up:
                    correct_user = correct_user and query.get("userid") == [viewer_id]
                if latest or favorite_series:
                    parts = route.path.split("/")
                    correct_user = correct_user and parts[1:3] == ["Users", viewer_id]
                if not correct_user:
                    self.fixture.counts["wrongViewer"] += 1
                    return self.reply(403)
                if self.fixture.transport_down:
                    if ping:
                        self.fixture.counts["pingDrops"] += 1
                    return self.drop_transport()
                if ping and self.fixture.ping_status is not None:
                    counter = "pingUnavailable" if self.fixture.ping_status == 503 else "pingDenied"
                    self.fixture.counts[counter] += 1
                    return self.reply(self.fixture.ping_status)
                if next_up and self.fixture.next_up_status is not None:
                    counter = "nextUpFailures" if self.fixture.next_up_status == 503 else "nextUpDenials"
                    self.fixture.counts[counter] += 1
                    return self.reply(self.fixture.next_up_status)
                if resume and self.fixture.mode != "live":
                    self.fixture.counts["resumeFailures"] += 1
                    return self.reply(503 if self.fixture.mode == "offline" else 403)
                if resume and not self.fixture.resume_gate.is_set():
                    self.fixture.counts["heldResumeReads"] += 1
                    wait_for_resume_release = True
        if wait_for_resume_release and not self.fixture.resume_gate.wait(timeout=12):
            return self.reply(504)

        if self.fixture.presentation_peer is not None and token:
            with self.fixture.lock:
                if token[1] in self.fixture.app_tokens:
                    if (route.path.startswith("/Sessions/Playing") or route.path.endswith("/PlaybackInfo")):
                        self.fixture.presentation_playback.append(route.path)
                    if self.command in {"POST", "DELETE", "PUT"} and (
                            route.path.startswith(("/UserItems/", "/UserPlayedItems/", "/UserFavoriteItems/",
                                                   "/Users/Configuration", "/DisplayPreferences", "/Moonfin/Settings"))):
                        self.fixture.presentation_writes.append(route.path)

        headers = {key: value for key, value in self.headers.items()
                   if key.lower() not in {"connection", "host", "accept-encoding", "x-moonfin-fixture-key"}}
        length = int(self.headers.get("Content-Length", "0"))
        connection = HTTPConnection(self.fixture.upstream.hostname, self.fixture.upstream.port, timeout=20)
        try:
            connection.request(self.command, self.path, self.rfile.read(length) if length else None, headers)
            response = connection.getresponse()
            body = response.read()
            if response.status == 200:
                with self.fixture.lock:
                    if route.path == "/Users/AuthenticateByName":
                        sign_in = json.loads(body)
                        permitted = {self.fixture.viewer_id}
                        if self.fixture.presentation_peer is not None:
                            permitted.add(self.fixture.presentation_peer[1])
                        user_id = sign_in["User"]["Id"]
                        if user_id in permitted and not sign_in["User"]["Policy"]["IsAdministrator"]:
                            self.fixture.app_tokens[sign_in["AccessToken"]] = user_id
                    if ping:
                        self.fixture.counts["pingSuccesses"] += 1
                    if resume:
                        self.fixture.counts["resumeSuccesses"] += 1
                    if latest:
                        self.fixture.counts["latestReads"] += 1
                    if next_up:
                        self.fixture.counts["nextUpSuccesses"] += 1
                    if favorite_series:
                        self.fixture.favorite_reads.append("viewer" if viewer_id == self.fixture.viewer_id else "peer")
            return self.reply(response.status, body, response.getheader("Content-Type", "application/octet-stream"))
        finally:
            connection.close()

    do_GET = exchange
    do_POST = exchange
    do_HEAD = exchange
    do_DELETE = exchange
    do_PUT = exchange


def current_viewer_playback(administrator, viewer_id):
    playing = []
    for session in administrator.request("/Sessions"):
        item = session.get("NowPlayingItem")
        state = session.get("PlayState")
        if session.get("UserId") == viewer_id and session.get("Client") == "Moonfin" and item and state:
            playing.append({
                "item": item["Id"],
                "source": state.get("MediaSourceId"),
                "positionTicks": state.get("PositionTicks"),
            })
    return playing


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="The dedicated booted iPhone or Apple TV simulator identifier.")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--resource-journal", type=Path, help="Write exact owned temporary fixture identities.")
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument("--hosted", dest="case", action="store_const", const=HOSTED_TEST,
                           help="Run the signed model case without UI gestures.")
    selection.add_argument("--automatic", dest="case", action="store_const", const=AUTOMATIC_TEST,
                           help="Run real transport loss and automatic Home recovery.")
    selection.add_argument("--next-up", dest="case", action="store_const", const=NEXT_UP_TEST,
                           help="Run the stock episodic Next Up Home regression.")
    selection.add_argument("--next-up-hosted", dest="case", action="store_const", const=NEXT_UP_HOSTED_TEST,
                           help="Verify retained Next Up cutoffs on the signed stock model.")
    selection.add_argument("--activity-actions", dest="case", action="store_const", const=ACTIVITY_ACTION_TEST,
                           help="Verify the signed Home Resume and Play context actions against stock media.")
    selection.add_argument("--home-presentation", dest="case", action="store_const", const=HOME_PRESENTATION_TEST,
                           help="Verify exact stock Home card description and watch-progress visibility on iPhone.")
    selection.add_argument("--favorite-shows-unwatched", dest="case", action="store_const", const=HOME_UNWATCHED_TEST,
                           help="Verify exact viewer-scoped progress and counts in iPhone Library and Home.")
    selection.add_argument("--tvos-home-visibility", dest="case", action="store_const", const=TV_HOME_VISIBILITY_TEST,
                           help="Verify independent exact Home card visibility and Siri focus on Apple TV.")
    selection.add_argument("--tvos-carousel-focus", dest="case", action="store_const", const=TV_HOME_CAROUSEL_TEST,
                           help="Verify Siri direction and exact Details return between native Carousel rows.")
    parser.set_defaults(case=TEST)
    options = parser.parse_args()
    result = options.result_bundle.resolve()
    tv_home = options.case in {TV_HOME_VISIBILITY_TEST, TV_HOME_CAROUSEL_TEST}
    home_presentation = options.case == HOME_PRESENTATION_TEST or tv_home
    home_unwatched = options.case == HOME_UNWATCHED_TEST or tv_home
    activity_actions = options.case == ACTIVITY_ACTION_TEST
    next_up = options.case in {NEXT_UP_TEST, NEXT_UP_HOSTED_TEST, ACTIVITY_ACTION_TEST}
    if result.exists():
        parser.error("--result-bundle must point to a new .xcresult path.")

    with tempfile.TemporaryDirectory(prefix="moonfin-live-home-recovery-") as temporary:
        root = Path(temporary)
        for folder in ("media", "config", "cache"):
            (root / folder).mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            resources = {"container": container, "temporary": temporary}
            if options.resource_journal:
                options.resource_journal.write_text(json.dumps(resources) + "\n")
            port = subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            address = "http://" + port
            resources["stockPort"] = urlsplit(address).port
            if options.resource_journal:
                options.resource_journal.write_text(json.dumps(resources) + "\n")
            administrator = DVR["Jellyfin"](address)
            DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
            password = secrets.token_urlsafe(18)
            administrator.request("/Users/New", "POST", {"Name": USERNAME, "Password": password})
            viewer = DVR["Jellyfin"](address)
            sign_in = viewer.request("/Users/AuthenticateByName", "POST", {"Username": USERNAME, "Pw": password})
            if sign_in["User"]["Policy"]["IsAdministrator"]:
                raise RuntimeError("The test must use an ordinary Jellyfin viewer.")
            viewer.authorization += ', Token="' + sign_in["AccessToken"] + '"'
            viewer_id = sign_in["User"]["Id"]
            if next_up:
                # Completion should empty Next Up while leaving the unrelated Latest data intact.
                profile = viewer.request(f"/Users/{viewer_id}")["Configuration"]
                profile["HidePlayedInLatest"] = False
                viewer.request("/Users/Configuration", "POST", profile)
                if viewer.request(f"/Users/{viewer_id}")["Configuration"]["HidePlayedInLatest"]:
                    raise RuntimeError("The disposable profile must keep completed media in Recently Added.")
            movies = arrange_movies(root, administrator, viewer, viewer_id, separate_library=next_up or home_unwatched,
                                    home_presentation=home_presentation)
            episodes = arrange_episodes(root, administrator, viewer, viewer_id) if next_up else None
            fixture = Fixture(urlsplit(address), viewer, viewer_id, movies, episodes)
            if activity_actions:
                fixture.playing = lambda: current_viewer_playback(administrator, viewer_id)
            if home_presentation or home_unwatched:
                print("Dedicated stock Home profile container " + container, flush=True)
                peer_name, peer_password = "home-peer", secrets.token_urlsafe(18)
                administrator.request("/Users/New", "POST", {"Name": peer_name, "Password": peer_password})
                peer = DVR["Jellyfin"](address)
                peer_auth = peer.request("/Users/AuthenticateByName", "POST", {"Username": peer_name, "Pw": peer_password})
                peer_id = peer_auth["User"]["Id"]
                if peer_auth["User"]["Policy"]["IsAdministrator"] or peer_id == viewer_id:
                    raise RuntimeError("The second Home profile must be a distinct ordinary stock viewer.")
                peer.authorization += ', Token="' + peer_auth["AccessToken"] + '"'
                fixture.presentation_peer = (peer, peer_id)
            if home_presentation:
                peer.request(f"/UserItems/{fixture.old['Id']}/UserData", "POST", {"PlaybackPositionTicks": 240_000_000})
                for profile, profile_id, expected in ((viewer, viewer_id, 180_000_000), (peer, peer_id, 240_000_000)):
                    item = profile.request(f"/Users/{profile_id}/Items/{fixture.old['Id']}?Fields=Overview,UserData")
                    if item["Overview"] != HOME_PRESENTATION_PLOT or item["UserData"]["PlaybackPositionTicks"] != expected:
                        raise RuntimeError("The exact stock title did not expose its NFO plot and distinct profile bookmark.")
                print("Stock returned the exact NFO plot and distinct bookmarks for two ordinary viewers.", flush=True)

            if home_unwatched:
                partial = arrange_episodes(root, administrator, viewer, viewer_id)
                finished = arrange_episodes(root, administrator, viewer, viewer_id, name="Home Watched Series",
                                            existing_library=True)
                for client, already_watched in ((viewer, partial[:1]), (peer, partial[:2])):
                    for episode in already_watched + finished:
                        client.request(f"/UserPlayedItems/{episode['Id']}", "POST")
                    for series_id in (partial[0]["SeriesId"], finished[0]["SeriesId"]):
                        client.request(f"/UserFavoriteItems/{series_id}", "POST")
                fixture.favorite_shows = {"target": partial[0]["SeriesId"], "finished": finished[0]["SeriesId"]}
                expected = {"viewer": {"target": 2, "finished": 0}, "peer": {"target": 1, "finished": 0}}
                actual = fixture.unwatched_receipt()
                if {key: actual[key] for key in expected} != expected:
                    raise RuntimeError("Stock viewer-scoped Favorite Shows counts did not match the seeded episodes.")
                views = {row["Name"]: row["Id"] for row in viewer.request(f"/Users/{viewer_id}/Views")["Items"]}
                movie_library, tv_library = views["Home Recovery Movies"], views["Home Next Up Television"]
                peer.request(f"/UserItems/{fixture.old['Id']}/UserData", "POST", {"PlaybackPositionTicks": 240_000_000})
                for profile, profile_id, role, ticks in (
                        (viewer, viewer_id, "viewer", 180_000_000), (peer, peer_id, "peer", 240_000_000)):
                    for parent, kind in ((movie_library, "Movie"), (tv_library, "Series")):
                        query = urlencode(dict(ParentId=parent, IncludeItemTypes=kind, Recursive="true",
                                               StartIndex=0, Limit=60))
                        rows = {row["Id"]: row for row in profile.request(f"/Users/{profile_id}/Items?{query}")["Items"]}
                        if kind == "Movie":
                            exact = rows[fixture.old["Id"]]
                            assert exact["UserData"]["PlaybackPositionTicks"] == ticks
                            assert exact["RunTimeTicks"] == 600_000_000
                        else:
                            assert all(rows[fixture.favorite_shows[key]]["UserData"]["UnplayedItemCount"] == count
                                       for key, count in expected[role].items())
                            partial_state = rows[fixture.favorite_shows["target"]]["UserData"]
                            assert abs(partial_state["PlayedPercentage"] - (3 - expected[role]["target"]) * 100 / 3) < 0.0001
                print("Exact authenticated stock Library progress and counts " + json.dumps(expected), flush=True)

            with ThreadingHTTPServer(("127.0.0.1", 0), Relay) as relay:
                relay.fixture = fixture
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                server_info = administrator.request("/System/Info/Public")
                print("Stock Jellyfin " + server_info["Version"], flush=True)
                control_url = f"http://127.0.0.1:{relay.server_port}"
                resources["relayPort"] = relay.server_port
                if options.resource_journal:
                    options.resource_journal.write_text(json.dumps(resources) + "\n")
                environment = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_HOME_RECOVERY_URL": address if activity_actions else control_url,
                    "TEST_RUNNER_MOONFIN_HOME_RECOVERY_USER": USERNAME,
                    "TEST_RUNNER_MOONFIN_HOME_RECOVERY_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_HOME_RECOVERY_KEY": fixture.key,
                    "TEST_RUNNER_MOONFIN_HOME_RECOVERY_OLD_ITEM": fixture.old["Id"],
                    "TEST_RUNNER_MOONFIN_HOME_RECOVERY_NEW_ITEM": fixture.new["Id"],
                    "TEST_RUNNER_MOONFIN_HOME_RECOVERY_HEALTHY_ITEM": fixture.healthy["Id"],
                })
                if home_presentation or home_unwatched:
                    environment.update({
                        "TEST_RUNNER_MOONFIN_HOME_PRESENTATION_SERVER": server_info["ServerName"],
                        "TEST_RUNNER_MOONFIN_HOME_PRESENTATION_PEER": peer_name,
                        "TEST_RUNNER_MOONFIN_HOME_PRESENTATION_PEER_PASSWORD": peer_password,
                    })
                if home_presentation:
                    environment["TEST_RUNNER_MOONFIN_HOME_PRESENTATION_PLOT"] = HOME_PRESENTATION_PLOT
                if home_unwatched:
                    environment.update({
                        "TEST_RUNNER_MOONFIN_HOME_UNWATCHED_SERIES": fixture.favorite_shows["target"],
                        "TEST_RUNNER_MOONFIN_HOME_UNWATCHED_FINISHED": fixture.favorite_shows["finished"],
                        "TEST_RUNNER_MOONFIN_HOME_UNWATCHED_LIBRARY": tv_library,
                        "TEST_RUNNER_MOONFIN_POSTER_MOVIE_LIBRARY": movie_library,
                    })
                if episodes:
                    print("Stock /Shows/NextUp returned exact season-one episode two for the signed-in viewer.", flush=True)
                    environment.update({
                        "TEST_RUNNER_MOONFIN_HOME_NEXT_UP_SECOND": episodes[1]["Id"],
                        "TEST_RUNNER_MOONFIN_HOME_NEXT_UP_THIRD": episodes[2]["Id"],
                    })
                if activity_actions:
                    episode = viewer.request(f"/Users/{viewer_id}/Items/{episodes[1]['Id']}?Fields=MediaSources")
                    environment.update({
                        "TEST_RUNNER_MOONFIN_HOME_PLAY_CONTROL_URL": control_url,
                        "TEST_RUNNER_MOONFIN_HOME_PLAY_RESUME_SOURCE": fixture.old["MediaSources"][0]["Id"],
                        "TEST_RUNNER_MOONFIN_HOME_PLAY_EPISODE_SOURCE": episode["MediaSources"][0]["Id"],
                    })
                selectors = [options.case]
                if tv_home:
                    selectors.insert(0, TV_HOME_VISIBILITY_SEED)
                    environment.update({
                        "TEST_RUNNER_MOONFIN_TV_HOME_ACCOUNT_URL": control_url,
                        "TEST_RUNNER_MOONFIN_TV_HOME_ACCOUNT_EAST_NAME": USERNAME,
                        "TEST_RUNNER_MOONFIN_TV_HOME_ACCOUNT_EAST_PASSWORD": password,
                        "TEST_RUNNER_MOONFIN_TV_HOME_ACCOUNT_WEST_NAME": peer_name,
                        "TEST_RUNNER_MOONFIN_TV_HOME_ACCOUNT_WEST_PASSWORD": peer_password,
                    })
                elif home_unwatched:
                    selectors.append(LIBRARY_POSTER_CONTRACT)
                scheme = "MoonfinNativeTV" if tv_home else "MoonfinNative"
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                        "-destination", "id=" + options.device, "-derivedDataPath", str(options.derived_data or root / "DerivedData"),
                        "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                        *["-only-testing:" + selector for selector in selectors], "-resultBundlePath", str(result),
                    ], env=environment, check=True)
                    summary = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result),
                    ]))
                    if (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) != (len(selectors), 0, 0):
                        raise RuntimeError("The signed stock Home recovery test did not execute and pass.")
                finally:
                    relay.shutdown()
                    thread.join()
                    print(json.dumps(fixture.counts, sort_keys=True), flush=True)
                    if home_presentation:
                        print("Home card presentation receipt " + json.dumps(fixture.presentation_receipt(), sort_keys=True),
                              flush=True)
                    if home_unwatched:
                        print("Home Favorite Shows count receipt " + json.dumps(fixture.unwatched_receipt(), sort_keys=True),
                              flush=True)
                        print("Library bookmark receipt " + json.dumps(fixture.presentation_receipt(), sort_keys=True),
                              flush=True)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)
            if home_unwatched:
                print("Retired owned Jellyfin fixture container " + container, flush=True)


if __name__ == "__main__":
    main()
