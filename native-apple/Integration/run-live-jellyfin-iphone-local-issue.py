#!/usr/bin/env python3
"""Check local Jellyfin Movie and Episode Details against an explicit authorized Seerr issue contract."""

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
from urllib.parse import parse_qs, urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
DETAIL = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-detail-sections.py"))
DVR, LIBRARY = DETAIL["DVR"], DETAIL["LIBRARY"]
IMAGE = "ghcr.io/jellyfin/jellyfin:12.4"
VIEWER, EPISODE = "local-issue-viewer", "Third Harbor Episode"
ROOT, CONTROL = "/Moonfin/Seerr/Api", "/fixture/local-issue/"
MOVIE_TMDB, SERIES_TMDB, PENDING_TMDB = DETAIL["MOVIE_TMDB"], DETAIL["SERIES_TMDB"], 841013
MEDIA_ID, REPORT_ID, SEERR_USER = 881012, 131, 31
MESSAGE = "Picture skips on this episode."
UNIT = "MoonfinNativeTests/SeerrIssueTests/testLocalJellyfinReportKeepsExactTypedTitlePartAndOwnedSeerrReceipt"
UI = ("MoonfinNativeUITests/JellyfinDetailSectionsUITests/"
      "testStockJellyfinLocalIssueUsesExactMovieAndEpisodeAuthorityWithOneOwnedReceipt")
WATCHLIST_UI = ("MoonfinNativeUITests/JellyfinDetailSectionsUITests/"
                "testStockJellyfinLocalWatchlistChangesOnlyExactTitlesAndVerifiesAnUncertainWrite")
SERIES_REQUEST_UI = ("MoonfinNativeUITests/JellyfinDetailSectionsUITests/"
                     "testStockJellyfinLocalSeriesRequestsOnlyTheChosenUncoveredSeasonAndVerifiesOnce")
CANCELLATION_UI = ("MoonfinNativeUITests/JellyfinDetailSectionsUITests/"
                   "testStockJellyfinLocalDetailsCancelsOnlyStillPendingOwnedSeerrRequests")


def media(root):
    DETAIL["media"](root)
    late = root / "media" / "shows" / DETAIL["SERIES"] / "Season 02"
    late.mkdir()
    shutil.copyfile(root / "sample.mp4", late / "Harbor Series S02E03.mp4")
    (late / "Harbor Series S02E03.nfo").write_text(
        f"<episodedetails><title>{EPISODE}</title><season>2</season><episode>3</episode></episodedetails>"
    )
    pending = root / "media" / "films" / DETAIL["SIMILAR"] / (DETAIL["SIMILAR"] + ".nfo")
    pending.write_text(pending.read_text().replace("</movie>", f"<tmdbid>{PENDING_TMDB}</tmdbid></movie>"))


def seed(origin):
    admin = DVR["Jellyfin"](origin)
    admin_id = DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    assert admin_id
    version = admin.request("/System/Info/Public")["Version"]
    assert version.startswith("12.4")
    for name, folder, kind, media_types in [
        (DETAIL["FILMS"], "films", "movies", ["Movie"]),
        (DETAIL["SHOWS"], "shows", "tvshows", ["Series", "Season", "Episode"]),
    ]:
        query = urlencode({"name": name, "collectionType": kind, "refreshLibrary": "false"})
        admin.request(f"/Library/VirtualFolders?{query}", "POST", {"LibraryOptions": {
            "PathInfos": [{"Path": f"/media/{folder}"}], "EnableInternetProviders": False,
            "EnableRealtimeMonitor": False, "ExtractChapterImagesDuringLibraryScan": False,
            "TypeOptions": [{"Type": kind, "MetadataFetchers": [], "ImageFetchers": []} for kind in media_types],
        }})
    views = {item["Name"]: item["Id"] for item in admin.request(f"/Users/{admin_id}/Views")["Items"]}
    password = secrets.token_urlsafe(18)
    account = admin.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    viewer_id = account["Id"]
    policy = account["Policy"]
    policy.update(EnableAllFolders=False, EnabledFolders=[views[DETAIL["FILMS"]], views[DETAIL["SHOWS"]]])
    admin.request(f"/Users/{viewer_id}/Policy", "POST", policy)
    viewer = DVR["Jellyfin"](origin)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    assert not login["User"]["Policy"]["IsAdministrator"]
    viewer.authorization += f', Token="{login["AccessToken"]}"'
    admin.request("/Library/Refresh", "POST")
    query = urlencode(dict(IncludeItemTypes="Movie,Series,Season,Episode", Recursive="true", Fields="ProviderIds"))
    identities = {DETAIL["MOVIE"]: MOVIE_TMDB, DETAIL["SIMILAR"]: PENDING_TMDB, DETAIL["SERIES"]: SERIES_TMDB}
    for _ in range(60):
        page = viewer.request(f"/Users/{viewer_id}/Items?{query}")
        titles = {item["Name"]: item for item in page["Items"]}
        if (EPISODE in titles and all(str(titles.get(name, {}).get("ProviderIds", {}).get("Tmdb")) == str(id)
                                     for name, id in identities.items())):
            break
        sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the exact typed title identities.")
    episode = viewer.request(f'/Users/{viewer_id}/Items/{titles[EPISODE]["Id"]}')
    season = viewer.request(f'/Users/{viewer_id}/Items/{episode["SeasonId"]}')
    series = viewer.request(f'/Users/{viewer_id}/Items/{episode["SeriesId"]}')
    assert series["Type"] == "Series" and series["Id"] == titles[DETAIL["SERIES"]]["Id"]
    assert season["Type"] == "Season" and season["SeriesId"] == series["Id"] and season["IndexNumber"] == 2
    assert episode["Type"] == "Episode" and episode["ParentIndexNumber"] == 2 and episode["IndexNumber"] == 3
    return dict(version=version, viewer=viewer_id, movies=views[DETAIL["FILMS"]], shows=views[DETAIL["SHOWS"]],
                movie=titles[DETAIL["MOVIE"]]["Id"], pending=titles[DETAIL["SIMILAR"]]["Id"],
                series=series["Id"], season=season["Id"], episode=episode["Id"],
                tmdb=dict(movie=MOVIE_TMDB, series=SERIES_TMDB), episodeLocation=[2, 3]), password


def expected_report():
    return dict(mediaId=MEDIA_ID, issueType=1, message=MESSAGE, problemSeason=2, problemEpisode=3)


class Relay(LIBRARY["LibraryRelay"]):
    def exchange(self):
        path = urlsplit(self.path).path
        if path.startswith(CONTROL):
            if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            action = path.removeprefix(CONTROL)
            with self.server.lock:
                if self.command == "POST" and action in ("revoke", "restore"):
                    self.server.can_report = action == "restore"
                elif self.command != "GET" or action != "state":
                    return self.reply(404)
                return self.reply(200, json.dumps(self.server.receipt).encode())
        if path == "/Moonfin/Seerr/Status" or path.startswith(ROOT + "/"):
            token = re.search(r'Token="([^"]+)"', self.headers.get("Authorization", ""))
            with self.server.lock:
                authorized = token is not None and token.group(1) in self.server.tokens
                if not authorized:
                    self.server.receipt["wrongViewer"] += 1
            if not authorized:
                return self.reply(403)
            return self.companion(path.removeprefix(ROOT))
        return super().exchange()

    do_GET = exchange
    do_POST = exchange
    do_DELETE = exchange
    do_PUT = exchange

    def companion(self, path):
        fixture = self.server
        stock = fixture.stock
        if self.command == "POST":
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
            with fixture.lock:
                if (path != "/issue" or not fixture.can_report or fixture.receipt["reports"]
                        or body != expected_report()):
                    fixture.receipt["writes"].append("Unexpected Seerr mutation " + path)
                    return self.reply(422)
                fixture.receipt["reports"].append({key: str(value) for key, value in body.items()})
            return self.reply(201, json.dumps({"id": REPORT_ID}).encode())
        if self.command != "GET":
            with fixture.lock:
                fixture.receipt["writes"].append("Unexpected Seerr mutation " + path)
            return self.reply(405)
        with fixture.lock:
            fixture.receipt["reads"].append(path)
            permissions = 4_194_304 if fixture.can_report else 32
            accepted = bool(fixture.receipt["reports"])
        if path == "/Moonfin/Seerr/Status":
            data = {"enabled": True, "authenticated": True, "seerrUserId": SEERR_USER}
        elif path == "/settings/discover":
            data = []
        elif path == "/auth/me":
            data = {"id": SEERR_USER, "displayName": "Harbor Viewer", "permissions": permissions}
        elif path == f"/movie/{MOVIE_TMDB}":
            data = {"id": MOVIE_TMDB, "title": DETAIL["MOVIE"], "mediaType": "movie",
                    "mediaInfo": {"id": 881011, "status": 4, "jellyfinMediaId": stock["movie"]}}
        elif path == f"/movie/{PENDING_TMDB}":
            data = {"id": PENDING_TMDB, "title": DETAIL["SIMILAR"], "mediaType": "movie",
                    "mediaInfo": {"id": 881013, "status": 2, "jellyfinMediaId": stock["pending"]}}
        elif path == f"/tv/{SERIES_TMDB}":
            data = {"id": SERIES_TMDB, "name": DETAIL["SERIES"], "mediaType": "tv",
                    "mediaInfo": {"id": MEDIA_ID, "status": 2, "status4k": 5, "jellyfinMediaId": stock["series"]},
                    "seasons": [{"seasonNumber": 1, "name": "Season 1", "episodeCount": 1},
                                {"seasonNumber": 2, "name": "Season 2", "episodeCount": 3}]}
        elif path == f"/issue/{REPORT_ID}" and accepted:
            data = {"id": REPORT_ID, "issueType": 1, "status": 1, "problemSeason": 2, "problemEpisode": 3,
                    "media": {"id": MEDIA_ID, "mediaType": "tv", "tmdbId": SERIES_TMDB},
                    "createdBy": {"id": SEERR_USER, "permissions": permissions},
                    "comments": [{"id": 71, "message": MESSAGE, "user": {"id": SEERR_USER}}]}
        else:
            return self.reply(404)
        return self.reply(200, json.dumps(data).encode())

    def catalog_rejection(self, path, query):
        return None

    def observe_response(self, path, query, body, status):
        with self.server.lock:
            if path.endswith("/PlaybackInfo") or path.startswith("/Sessions/Playing"):
                self.server.receipt["transport"].append(path)
            if self.command not in ("GET", "HEAD") and path not in (
                "/Users/AuthenticateByName", "/Sessions/Capabilities", "/Sessions/Capabilities/Full",
            ):
                self.server.receipt["writes"].append(path)


class WatchlistRelay(Relay):
    def companion(self, path):
        fixture = self.server
        stock = fixture.stock
        query = parse_qs(urlsplit(self.path).query)
        titles = {
            f"movie/{MOVIE_TMDB}": ("title", DETAIL["MOVIE"], stock["movie"]),
            f"movie/{PENDING_TMDB}": ("title", DETAIL["SIMILAR"], stock["series"]),
            f"tv/{SERIES_TMDB}": ("name", DETAIL["SERIES"], stock["series"]),
        }
        key = path.lstrip("/")
        with fixture.lock:
            if self.command == "GET" and key in titles:
                fixture.receipt["reads"].append(path)
                if fixture.fail_readback == key:
                    fixture.fail_readback = None
                    fixture.receipt["refusedReadbacks"] += 1
                    return self.reply(503)
                label, title, linked = titles[key]
                kind, raw_id = key.split("/")
                result = {"id": int(raw_id), label: title, "mediaType": kind,
                          "onUserWatchlist": key in fixture.membership,
                          "mediaInfo": {"status": 4, "jellyfinMediaId": linked}}
                return self.reply(200, json.dumps(result).encode())
            if self.command == "POST" and path == "/watchlist" and not query:
                document = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
                kind, item_id = document.get("mediaType"), document.get("tmdbId")
                key = f"{kind}/{item_id}"
                expected = {f"movie/{MOVIE_TMDB}": DETAIL["MOVIE"], f"tv/{SERIES_TMDB}": DETAIL["SERIES"]}
                step = f"POST {key}"
                if (key in expected and document == {"tmdbId": item_id, "mediaType": kind, "title": expected[key]}
                        and step not in fixture.receipt["watchlistMutations"]):
                    fixture.membership.add(key)
                    fixture.receipt["watchlistMembership"] = sorted(fixture.membership)
                    fixture.receipt["watchlistMutations"].append(step)
                    if kind == "tv":
                        fixture.fail_readback = key
                        return self.reply(503)
                    return self.reply(201, b"{}")
                fixture.receipt["writes"].append("Unexpected Seerr Watchlist POST " + key)
                return self.reply(422)
            if (self.command == "DELETE" and path == f"/watchlist/{MOVIE_TMDB}" and query == {"mediaType": ["movie"]}
                    and f"movie/{MOVIE_TMDB}" in fixture.membership):
                key = f"movie/{MOVIE_TMDB}"
                fixture.membership.remove(key)
                fixture.receipt["watchlistMembership"] = sorted(fixture.membership)
                fixture.receipt["watchlistMutations"].append(f"DELETE {key}")
                return self.reply(200, b"{}")
        return super().companion(path)


class SeriesRequestRelay(Relay):
    def exchange(self):
        route = urlsplit(self.path)
        if route.path in (CONTROL + "exhaust-series-quota", CONTROL + "restore-series-quota"):
            if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            with self.server.lock:
                self.server.remaining_quota = 0 if route.path.endswith("exhaust-series-quota") else 1
                return self.reply(200, json.dumps(self.server.receipt).encode())
        return super().exchange()

    do_GET = exchange
    do_POST = exchange
    do_DELETE = exchange

    def companion(self, path):
        fixture = self.server
        with fixture.lock:
            if self.command == "POST" and path == "/request":
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
                expected = {"mediaId": SERIES_TMDB, "mediaType": "tv", "is4k": False, "seasons": [3]}
                if body != expected or fixture.remaining_quota != 1 or fixture.receipt["seriesWrites"]:
                    fixture.receipt["writes"].append("Unexpected Seerr Series request")
                    return self.reply(409)
                fixture.receipt["seriesWrites"].append(body)
                fixture.remaining_quota = 0
                fixture.fail_series_readback = True
                return self.reply(503)
            if self.command == "GET" and path == "/auth/me":
                return self.reply(200, json.dumps({"id": SEERR_USER, "permissions": 1056}).encode())
            if self.command == "GET" and path == "/settings/public":
                return self.reply(200, b'{"series4kEnabled": true, "movie4kEnabled": false}')
            if self.command == "GET" and path == f"/user/{SEERR_USER}/quota":
                remaining = fixture.remaining_quota
                fixture.receipt["quotaReads"].append(remaining)
                return self.reply(200, json.dumps({"tv": {"limit": 5, "remaining": remaining,
                                                         "restricted": remaining == 0}}).encode())
            if self.command == "GET" and path == f"/tv/{SERIES_TMDB}":
                if fixture.fail_series_readback:
                    fixture.fail_series_readback = False
                    fixture.receipt["refusedSeriesReadbacks"] += 1
                    return self.reply(503)
                requests = [{"id": 75, "status": 1, "is4k": False, "requestedBy": {"id": 99},
                             "seasons": [{"seasonNumber": 2}]}]
                if fixture.receipt["seriesWrites"]:
                    requests.append({"id": 91, "status": 1, "is4k": False, "requestedBy": {"id": SEERR_USER},
                                     "seasons": [{"seasonNumber": 3}]})
                value = {"id": SERIES_TMDB, "name": DETAIL["SERIES"], "mediaType": "tv",
                         "status": "Returning Series", "onUserWatchlist": False,
                         "seasons": [{"seasonNumber": number, "name": f"Season {number}"} for number in range(1, 5)],
                         "mediaInfo": {"id": MEDIA_ID, "status": 4, "status4k": 4,
                                       "jellyfinMediaId": fixture.stock["series"], "requests": requests,
                                       "seasons": [{"seasonNumber": 1, "status": 5, "status4k": 5},
                                                   {"seasonNumber": 2, "status": 2, "status4k": 1},
                                                   {"seasonNumber": 3, "status": 1, "status4k": 1},
                                                   {"seasonNumber": 4, "status": 1, "status4k": 1}]}}
                return self.reply(200, json.dumps(value).encode())
            if self.command == "GET" and path == "/request/91" and fixture.receipt["seriesWrites"]:
                fixture.receipt["seriesReadbacks"].append(91)
                value = {"id": 91, "type": "tv", "status": 1, "is4k": False, "media": {"tmdbId": SERIES_TMDB},
                         "requestedBy": {"id": SEERR_USER}, "seasons": [{"seasonNumber": 3}]}
                return self.reply(200, json.dumps(value).encode())
        return super().companion(path)


class LocalCancellationRelay(Relay):
    def exchange(self):
        route = urlsplit(self.path)
        if route.path == CONTROL + "approve-local-request":
            if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            with self.server.lock:
                self.server.pending_requests[141]["status"] = 2
                self.server.stale_series_summary = True
                return self.reply(200, json.dumps(self.server.receipt).encode())
        return super().exchange()

    do_GET = exchange
    do_POST = exchange
    do_DELETE = exchange

    def companion(self, path):
        fixture = self.server
        stock = fixture.stock
        movie_path = f"/movie/{MOVIE_TMDB}"
        series_path = f"/tv/{SERIES_TMDB}"
        with fixture.lock:
            if self.command == "GET" and path == "/auth/me":
                return self.reply(200, json.dumps({"id": SEERR_USER, "permissions": 0}).encode())
            if self.command == "GET" and path in (movie_path, series_path):
                if fixture.fail_cancellation_readback == path:
                    fixture.fail_cancellation_readback = None
                    fixture.receipt["refusedCancellationReadbacks"] += 1
                    return self.reply(503)
                movie = path == movie_path
                library_id = stock["movie" if movie else "series"]
                requests = [dict(value) for value in fixture.pending_requests.values()
                            if value["type"] == ("movie" if movie else "tv")]
                if fixture.stale_series_summary:
                    for request in requests:
                        if request["id"] == 141:
                            request["status"] = 1
                payload = {"id": MOVIE_TMDB if movie else SERIES_TMDB, "mediaType": "movie" if movie else "tv",
                           "title" if movie else "name": DETAIL["MOVIE" if movie else "SERIES"],
                           "onUserWatchlist": False, "mediaInfo": {"id": MEDIA_ID, "status": 5 if movie else 4,
                           "status4k": 2, "jellyfinMediaId": library_id, "requests": requests}}
                return self.reply(200, json.dumps(payload).encode())
            if path.startswith("/request/"):
                request_id = path.rsplit("/", 1)[-1]
                if request_id.isdigit() and int(request_id) in fixture.pending_requests:
                    identifier = int(request_id)
                    record = fixture.pending_requests[identifier]
                    if self.command == "GET":
                        fixture.receipt["cancellationChecks"].append({"id": identifier, "status": record["status"]})
                        if identifier == 141 and record["status"] == 2:
                            fixture.stale_series_summary = False
                        return self.reply(200, json.dumps(record).encode())
                    if self.command == "DELETE" and identifier in (142, 143) and record["status"] == 1:
                        del fixture.pending_requests[identifier]
                        fixture.receipt["cancellationDeletes"].append(identifier)
                        fixture.receipt["remainingRequests"] = sorted(fixture.pending_requests)
                        if identifier == 142:
                            fixture.fail_cancellation_readback = movie_path
                            return self.reply(503)
                        return self.reply(200, b"{}")
                if self.command == "DELETE":
                    fixture.receipt["writes"].append("Unexpected cancellation " + request_id)
                    return self.reply(422)
        return super().companion(path)


def signed_run(args, origin, stock, password):
    handler = Relay
    if args.cancellation:
        handler = LocalCancellationRelay
    elif args.series_request:
        handler = SeriesRequestRelay
    elif args.watchlist:
        handler = WatchlistRelay
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as relay:
        relay.upstream = urlsplit(origin)
        relay.viewer_id = stock["viewer"]
        relay.stock = stock
        relay.lock = Lock()
        relay.released = Event()
        relay.tokens = set()
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.can_report = not (args.watchlist or args.series_request or args.cancellation)
        relay.receipt = dict(reads=[], reports=[], wrongViewer=0, transport=[], writes=[])
        if args.watchlist:
            relay.membership = set()
            relay.fail_readback = None
            relay.receipt.update(watchlistMutations=[], watchlistMembership=[], refusedReadbacks=0)
        if args.series_request:
            relay.remaining_quota = 1
            relay.fail_series_readback = False
            relay.receipt.update(seriesWrites=[], quotaReads=[], seriesReadbacks=[], refusedSeriesReadbacks=0)
        if args.cancellation:
            def pending(identifier, kind, owner, ultra, seasons):
                movie = kind == "movie"
                return {"id": identifier, "type": kind, "status": 1, "is4k": ultra,
                        "requestedBy": {"id": owner, "permissions": 0},
                        "seasons": [{"seasonNumber": index} for index in seasons],
                        "media": {"tmdbId": MOVIE_TMDB if movie else SERIES_TMDB,
                                  "status": 5 if movie else 4, "status4k": 2}}
            relay.pending_requests = {
                141: pending(141, "tv", SEERR_USER, False, [2]),
                142: pending(142, "movie", SEERR_USER, True, []),
                143: pending(143, "tv", SEERR_USER, False, [3]),
                144: pending(144, "movie", 99, True, []),
                145: pending(145, "tv", 99, False, [4]),
            }
            relay.fail_cancellation_readback = None
            relay.stale_series_summary = False
            relay.receipt.update(cancellationChecks=[], cancellationDeletes=[], refusedCancellationReadbacks=0,
                                 remainingRequests=sorted(relay.pending_requests))
        worker = Thread(target=relay.serve_forever, daemon=True)
        worker.start()
        data = dict(URL=f"http://127.0.0.1:{relay.server_port}", USER=VIEWER, PASSWORD=password,
                    KEY=relay.fixture_key, STOCK=json.dumps(stock))
        profile = ("CANCELLATION" if args.cancellation else "SERIES_REQUEST" if args.series_request
                   else "WATCHLIST" if args.watchlist else "ISSUE")
        env = dict(os.environ, **{f"TEST_RUNNER_MOONFIN_JELLYFIN_LOCAL_{profile}_{key}": value
                                for key, value in data.items()})
        if args.cancellation:
            selectors = [CANCELLATION_UI]
        elif args.series_request:
            selectors = [SERIES_REQUEST_UI]
        else:
            selectors = [WATCHLIST_UI] if args.watchlist else ([UI] if args.ui_only else [UNIT, UI])
        try:
            subprocess.run(["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                            "-scheme", "MoonfinNative", "-destination", "id=" + args.device,
                            "-derivedDataPath", str(args.derived_data), "-jobs", "3", "-testLanguage", "en",
                            "-testRegion", "US", "-parallel-testing-enabled", "NO",
                            "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                            *["-only-testing:" + selector for selector in selectors],
                            "-resultBundlePath", str(args.result_bundle)], check=True, env=env)
            result = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                         "--path", str(args.result_bundle)]))
            assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (len(selectors), 0, 0)
            if args.cancellation:
                assert relay.receipt["cancellationDeletes"] == [142, 143]
                assert relay.receipt["remainingRequests"] == [141, 144, 145]
                assert relay.receipt["refusedCancellationReadbacks"] == 1 and not relay.receipt["reports"]
            elif args.series_request:
                assert relay.receipt["seriesWrites"] == [
                    {"mediaId": SERIES_TMDB, "mediaType": "tv", "is4k": False, "seasons": [3]},
                ]
                assert relay.receipt["seriesReadbacks"] == [91]
                assert relay.receipt["refusedSeriesReadbacks"] == 1 and not relay.receipt["reports"]
            elif args.watchlist:
                assert relay.receipt["watchlistMutations"] == [
                    f"POST movie/{MOVIE_TMDB}", f"DELETE movie/{MOVIE_TMDB}", f"POST tv/{SERIES_TMDB}",
                ]
                assert relay.receipt["watchlistMembership"] == [f"tv/{SERIES_TMDB}"]
                assert relay.receipt["refusedReadbacks"] == 1 and not relay.receipt["reports"]
            else:
                assert relay.receipt["reports"] == [{key: str(value) for key, value in expected_report().items()}]
                assert relay.receipt["reads"].count(f"/issue/{REPORT_ID}") == 1
            assert not relay.receipt["wrongViewer"] and not relay.receipt["transport"] and not relay.receipt["writes"]
        finally:
            relay.shutdown()
            worker.join()
            args.receipt.write_text(json.dumps({"stock": stock, **relay.receipt}, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", nargs="?")
    parser.add_argument("--receipt", required=True, type=Path)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    parser.add_argument("--ui-only", action="store_true")
    scenarios = parser.add_mutually_exclusive_group()
    scenarios.add_argument("--watchlist", action="store_true", help="Run the local Details Watchlist workflow.")
    scenarios.add_argument("--series-request", action="store_true", help="Run the local Details Series request workflow.")
    scenarios.add_argument("--cancellation", action="store_true", help="Verify owned cancellation from local Details.")
    args = parser.parse_args()
    if args.device and (args.derived_data is None or args.result_bundle is None or args.result_bundle.exists()):
        parser.error("Supply derived data and a fresh result bundle for the signed iPhone workflow.")
    with TemporaryDirectory(prefix="moonfin-stock-iphone-local-issue-") as directory:
        root = Path(directory)
        media(root)
        (root / "config").mkdir()
        label = "org.moonfin.fixture=iphone-local-issue-" + secrets.token_hex(6)
        container = subprocess.check_output([
            "docker", "run", "--rm", "--detach", "--publish", "127.0.0.1::8096", "--label", label,
            "--mount", f'type=bind,source={root / "config"},target=/config',
            "--mount", f'type=bind,source={root / "media"},target=/media,readonly', IMAGE,
        ], text=True).strip()
        print(f"Owned Jellyfin fixture container {container}", flush=True)
        try:
            origin = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = seed(origin)
            if args.device:
                signed_run(args, origin, stock, password)
            else:
                args.receipt.write_text(json.dumps(stock, indent=2) + "\n")
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)
            print(f"Retired owned Jellyfin fixture container {container}", flush=True)


if __name__ == "__main__":
    main()
