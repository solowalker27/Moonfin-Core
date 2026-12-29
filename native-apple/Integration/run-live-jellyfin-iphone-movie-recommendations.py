#!/usr/bin/env python3
"""Verify the authorized stock Jellyfin Home recommendation rail."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock, Thread
import time
from urllib.parse import parse_qs, urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
SERIES = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-search-tv-titles.py"))
BROWSE = SERIES["BROWSE"]
DVR = SERIES["DVR"]
UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneMovieRecommendationsContinuePastFifteen"
SERIES_UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneSeriesRecommendationsUseTheWatchedEpisodesParent"
MIXED_UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneMixedRecommendationsPreserveBothAnchorsAndLateCard"
MIXED_ORDER = "MoonfinNativeTests/HomeRecommendationTests/testMixedRecommendationSourcesKeepBothTypesAndTheirPreviewOrder"
ORDER = "MoonfinNativeTests/HomeRecommendationTests/testExpandedMovieShelfPreservesItsPreviewOrderForBothSources"
VISIBILITY_UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneMixedRecommendationsHonorLibraryVisibility"
VISIBILITY_PLAN = "MoonfinNativeTests/HomeRecommendationTests/testLocalMixedRecommendationVisibilityScopesSeedsAndCandidates"
SERVER_VISIBILITY_UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneServerMixedRecommendationsHonorVisibleSeeds"
SERVER_VISIBILITY_PLAN = "MoonfinNativeTests/HomeRecommendationTests/testServerMixedRecommendationsScopeSeedsAndKeepSimilarOrder"
PURE_VISIBILITY_UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhonePureRecommendationsHonorLibraryVisibility"
PURE_VISIBILITY_PLAN = "MoonfinNativeTests/HomeRecommendationTests/testPureRecommendationsUseCompatibleVisibleParentsForBothSources"
TV_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinTVMovieRecommendationsKeepTheExactLateCardOnBack"
TV_SERIES_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinTVSeriesRecommendationsKeepTheExactLateCardOnBack"
TV_MIXED_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinTVMixedRecommendationsPreserveBothAnchorsAndLateFocus"
TV_SOURCES_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinTVMixedRecommendationVisibilitySwitchesSources"
TV_PURE_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinTVPureRecommendationVisibilitySwitchesMediaAndSources"
ANCHOR = "Atlas"
TAIL = "Orchard Signal"
WATCHED = "Atlas Previously Watched"
HIDDEN = "Atlas Restricted Film"
VISIBLE = [ANCHOR, WATCHED, *(f"Atlas Entry {number:02d}" for number in range(1, 17)), TAIL]
LIBRARY = "Atlas Archive"
RESTRICTED_LIBRARY = "Restricted Atlas Archive"


def create_title(filename, template, series, *, multi_episode_anchor=ANCHOR):
    filename.mkdir(parents=True)
    name = filename.name.removesuffix(" (2005)")
    if series:
        (filename / "tvshow.nfo").write_text(f"<tvshow><title>{name}</title><year>2005</year><genre>Drama</genre></tvshow>\n")
        season = filename / "Season 01"
        season.mkdir()
        for number in range(1, 3 if name == multi_episode_anchor else 2):
            episode = season / f"{name} S01E{number:02d}"
            os.link(template, episode.with_suffix(".mp4"))
            episode.with_suffix(".nfo").write_text(
                f"<episodedetails><title>{name} Chapter {number}</title><season>1</season><episode>{number}</episode></episodedetails>\n")
    else:
        asset = filename / filename.name
        os.link(template, asset.with_suffix(".mp4"))
        asset.with_suffix(".nfo").write_text(f"<movie><title>{name}</title><year>2005</year><genre>Drama</genre></movie>\n")


def prepare(root, origin, series):
    administrator = DVR["Jellyfin"](origin)
    DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
    username = "atlas-viewer-" + secrets.token_hex(4)
    owner, viewer, password = SERIES["sign_in"](origin, administrator, username, "atlas-recommendations-stock-setup")
    template = BROWSE["create_template"](root)
    for location, library, titles in (("visible", LIBRARY, VISIBLE), ("restricted", RESTRICTED_LIBRARY, [HIDDEN])):
        for name in titles:
            create_title(root / "media" / location / (name + " (2005)"), template, series)
        administrator.add_library(library, "tvshows" if series else "movies", "/media/" + location)
    administrator.request("/Library/Refresh", "POST")
    items = f"/Users/{viewer}/Items"
    views = f"/Users/{viewer}/Views"
    content = "Series" if series else "Movie"
    params = dict(Recursive="true", IncludeItemTypes=content, Fields="Genres,UserData,ProductionYear,SeriesId")
    for _ in range(65):
        indexed = {row["Name"]: row for row in owner.request(items + "?" + urlencode(params))["Items"]}
        libraries = {row["Name"]: row["Id"] for row in owner.request(views)["Items"]}
        ready = set(indexed) == set(VISIBLE) | {HIDDEN} and {LIBRARY, RESTRICTED_LIBRARY} <= libraries.keys()
        if ready and series:
            ready = all(indexed[name].get("Genres") == ["Drama"] for name in VISIBLE)
        if ready and series:
            episodes = owner.request(items + "?" + urlencode(params | dict(IncludeItemTypes="Episode")))["Items"]
            ready = sum(item.get("SeriesId") == indexed[ANCHOR]["Id"] for item in episodes) == 2 and len(episodes) == len(indexed) + 1
        if ready:
            break
        time.sleep(1)
    else:
        raise RuntimeError(f"Stock Jellyfin did not index the exact {content} libraries and titles.")
    stock = {key: {"id": indexed[name]["Id"], "title": name} for key, name in (
        ("anchor", ANCHOR), ("tail", TAIL), ("watched", WATCHED), ("hidden", HIDDEN),
    )}
    for name in VISIBLE:
        assert indexed[name]["Genres"] == ["Drama"]
        if not series:
            assert indexed[name]["ProductionYear"] == 2005
    policy = administrator.request(f"/Users/{viewer}")["Policy"]
    policy.update(EnableAllFolders=False, EnabledFolders=[libraries[LIBRARY]])
    administrator.request(f"/Users/{viewer}/Policy", "POST", policy)
    assert [row["Id"] for row in owner.request(views)["Items"]] == [libraries[LIBRARY]]
    visible = owner.request(items + "?" + urlencode(params | {"ParentId": libraries[LIBRARY]}))["Items"]
    assert {row["Name"] for row in visible} == set(VISIBLE)
    try:
        owner.request(items + "/" + stock["hidden"]["id"])
    except RuntimeError as refusal:
        assert str(refusal).endswith(("returned HTTP 401", "returned HTTP 403", "returned HTTP 404"))
        stock["hiddenStatus"] = int(str(refusal).rsplit(" ", 1)[1])
    else:
        raise RuntimeError(f"The ordinary fixture viewer can still read the restricted {content}.")
    owner.request("/UserPlayedItems/" + stock["watched"]["id"], "POST")
    seeds_query = params | dict(Filters="IsPlayed", SortBy="DatePlayed", SortOrder="Descending")
    if series:
        latest = sorted((item for item in episodes if item["SeriesId"] == stock["anchor"]["id"]), key=lambda item: item["IndexNumber"])
        for episode in latest:
            time.sleep(1)
            owner.request("/UserPlayedItems/" + episode["Id"], "POST")
        seeds = owner.request(items + "?" + urlencode(seeds_query | dict(IncludeItemTypes="Episode")))["Items"]
        stock["seedEpisodes"] = [item["Id"] for item in reversed(latest)]
        assert [item["Id"] for item in seeds[:2]] == stock["seedEpisodes"]
        assert all(item["SeriesId"] == stock["anchor"]["id"] for item in seeds[:2])
        assert any(item["SeriesId"] == stock["watched"]["id"] for item in seeds[2:])
    else:
        time.sleep(1)
        owner.request("/UserPlayedItems/" + stock["anchor"]["id"], "POST")
        seeds = owner.request(items + "?" + urlencode(seeds_query))["Items"]
        assert [row["Id"] for row in seeds] == [stock["anchor"]["id"], stock["watched"]["id"]]
    stock["content"] = content
    stock["allowedLibrary"] = libraries[LIBRARY]
    stock["visibleIDs"] = sorted(row["Id"] for row in visible)
    return viewer, username, password, stock


def prepare_mixed(root, origin, *, scope_visibility=False, server_visibility=False, tv_sources_visibility=False, pure_visibility=False):
    administrator = DVR["Jellyfin"](origin)
    DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
    username = "atlas-viewer-" + secrets.token_hex(4)
    owner, viewer, password = SERIES["sign_in"](origin, administrator, username, "atlas-recommendations-stock-setup")
    template = BROWSE["create_template"](root)
    series_anchor = "Atlas Observatory"
    hidden_series = "Atlas Restricted Series"
    extra_count = 9 if tv_sources_visibility else 16
    extra_movies = [f"Atlas Server Entry {number:02d}" for number in range(1, extra_count + 1)] if server_visibility else []
    movie_tail, hidden_series_seed = "Orchard Signal Film", "Atlas Hidden Watched Series"
    extra_shows = [f"Atlas Server Series {number:02d}" for number in range(1, 12)] if pure_visibility else []
    locations = [
        ("movies", LIBRARY, "movies", [ANCHOR, WATCHED, *VISIBLE[2:10], *extra_movies] + ([movie_tail] if pure_visibility else [])),
        ("shows", "Atlas TV Archive", "tvshows", [series_anchor, *VISIBLE[10:18], *extra_shows, TAIL]),
        ("restricted-movies", RESTRICTED_LIBRARY, "movies", [HIDDEN]),
        ("restricted-shows", "Restricted Atlas TV Archive", "tvshows", [hidden_series]),
    ]
    hidden_seed = "Atlas Hidden Watch"
    user_hidden = [
        ("hidden-movies", "Hidden Atlas Archive", "movies", [hidden_seed, "Atlas Hidden Movie"]),
        ("hidden-shows", "Hidden Atlas TV Archive", "tvshows", ["Atlas Hidden Series"]),
    ] if scope_visibility else []
    if pure_visibility:
        user_hidden[-1][3].append(hidden_series_seed)
    locations.extend(user_hidden)
    episode_count = 1 + sum(len(titles) for _, _, kind, titles in locations if kind == "tvshows")
    for location, library, kind, titles in locations:
        for name in titles:
            create_title(root / "media" / location / (name + " (2005)"), template, kind == "tvshows",
                         multi_episode_anchor=series_anchor)
        administrator.add_library(library, kind, "/media/" + location)
    administrator.request("/Library/Refresh", "POST")
    items = f"/Users/{viewer}/Items"
    views = f"/Users/{viewer}/Views"
    content = "Movie,Series"
    params = dict(Recursive="true", IncludeItemTypes=content, Fields="Genres,UserData,ProductionYear,SeriesId")
    expected_visible = {name for entry in locations[:2] for name in entry[3]}
    expected_owned_hidden = {name for entry in user_hidden for name in entry[3]}
    expected_titles = expected_visible | expected_owned_hidden | {HIDDEN, hidden_series}
    for _ in range(65):
        indexed = {row["Name"]: row for row in owner.request(items + "?" + urlencode(params))["Items"]}
        libraries = {row["Name"]: row["Id"] for row in owner.request(views)["Items"]}
        if (indexed.keys() == expected_titles
                and all(library in libraries for _, library, _, _ in locations)
                and all(indexed[name].get("Genres") == ["Drama"] for name in expected_visible | expected_owned_hidden)):
            episodes = owner.request(items + "?" + urlencode(params | dict(IncludeItemTypes="Episode")))["Items"]
            seeds = sorted((item for item in episodes if item.get("SeriesId") == indexed[series_anchor]["Id"]),
                           key=lambda item: item["IndexNumber"])
            if len(seeds) == 2 and len(episodes) == episode_count:
                break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the exact mixed recommendation fixture.")

    def title(name):
        item = indexed[name]
        return {"id": item["Id"], "title": name, "type": item["Type"]}

    allowed_libraries = [libraries[library] for _, library, _, _ in locations[:2]]
    excluded_libraries = [libraries[library] for _, library, _, _ in user_hidden]
    policy = administrator.request(f"/Users/{viewer}")["Policy"]
    policy.update(EnableAllFolders=False, EnabledFolders=allowed_libraries + excluded_libraries)
    administrator.request(f"/Users/{viewer}/Policy", "POST", policy)
    if scope_visibility:
        profile = owner.request("/Users/Me")
        assert profile["Id"] == viewer and not profile["Policy"]["IsAdministrator"]
        configuration = profile["Configuration"]
        configuration.update(MyMediaExcludes=excluded_libraries, OrderedViews=list(reversed(allowed_libraries)))
        owner.request("/Users/Configuration", "POST", configuration)
        readback = owner.request("/Users/Me")
        assert readback["Id"] == viewer and readback["Configuration"]["MyMediaExcludes"] == excluded_libraries
        assert readback["Configuration"]["OrderedViews"] == list(reversed(allowed_libraries))
    views_query = views + "?IncludeHidden=true" if scope_visibility else views
    assert {row["Id"] for row in owner.request(views_query)["Items"]} == set(allowed_libraries + excluded_libraries)
    all_owned = owner.request(items + "?" + urlencode(params))["Items"]
    assert {row["Name"] for row in all_owned} == expected_visible | expected_owned_hidden
    visible = [row for row in all_owned if row["Name"] in expected_visible]
    hidden_status = {}
    for name in (HIDDEN, hidden_series):
        restricted = title(name)["id"]
        try:
            owner.request(items + "/" + restricted)
        except RuntimeError as refusal:
            assert str(refusal).endswith("returned HTTP 404")
            hidden_status[restricted] = 404
        else:
            raise RuntimeError("The ordinary viewer can still read a restricted fixture title.")

    owner.request("/UserPlayedItems/" + title(WATCHED)["id"], "POST")
    for seed in [*seeds, indexed[ANCHOR]]:
        time.sleep(1)
        owner.request("/UserPlayedItems/" + seed["Id"], "POST")
    seeds_query = params | dict(IncludeItemTypes="Movie,Episode", Filters="IsPlayed",
                               SortBy="DatePlayed", SortOrder="Descending")
    watched = owner.request(items + "?" + urlencode(seeds_query))["Items"]
    expected_watched = [title(ANCHOR)["id"], seeds[1]["Id"], seeds[0]["Id"], title(WATCHED)["id"]]
    assert [item["Id"] for item in watched] == expected_watched
    assert all(item["SeriesId"] == title(series_anchor)["id"] for item in watched[1:3])
    if scope_visibility:
        time.sleep(1)
        owner.request("/UserPlayedItems/" + title(hidden_seed)["id"], "POST")
        unscoped = owner.request(items + "?" + urlencode(seeds_query))["Items"]
        assert [item["Id"] for item in unscoped] == [title(hidden_seed)["id"], *expected_watched]
    stock = dict(anchor=title(ANCHOR), secondAnchor=title(series_anchor), tail=title(TAIL), watched=title(WATCHED),
                 hidden=title(HIDDEN), hiddenIDs=list(hidden_status), hiddenStatuses=hidden_status,
                 seedEpisodes=[seeds[1]["Id"], seeds[0]["Id"]], allowedLibraries=allowed_libraries,
                 content=content, visibleIDs=sorted(item["Id"] for item in visible),
                 movieIDs=sorted(item["Id"] for item in visible if item["Type"] == "Movie"),
                 seriesIDs=sorted(item["Id"] for item in visible if item["Type"] == "Series"))
    if scope_visibility:
        controlled = {title(name)["id"]: owner.request(items + "/" + title(name)["id"])["Id"]
                      for name in sorted(expected_owned_hidden)}
        assert controlled.keys() == set(controlled.values())
        stock.update(userHiddenStatuses=dict.fromkeys(controlled, 200), userHiddenLibraries=excluded_libraries,
                     userHiddenSeed=title(hidden_seed)["id"])
    if pure_visibility:
        hidden_episode = next(episode for episode in episodes if episode["SeriesId"] == title(hidden_series_seed)["id"])
        owner.request("/UserPlayedItems/" + hidden_episode["Id"], "POST")
        stock["pureScopes"] = [
            dict(parent=allowed_libraries[0], seedType="Movie", anchor=title(ANCHOR), tail=title(movie_tail),
                 hiddenSeed=title(hidden_seed)["id"], seedIDs=[title(ANCHOR)["id"], title(WATCHED)["id"]]),
            dict(parent=allowed_libraries[1], seedType="Episode", anchor=title(series_anchor), tail=title(TAIL),
                 hiddenSeed=hidden_episode["Id"], seedIDs=stock["seedEpisodes"]),
        ]
        for scope in stock["pureScopes"]:
            query = seeds_query | dict(IncludeItemTypes=scope["seedType"])
            watched = owner.request(items + "?" + urlencode(query))["Items"]
            scoped = owner.request(items + "?" + urlencode(query | dict(ParentId=scope["parent"])))["Items"]
            assert [item["Id"] for item in watched] == [scope["hiddenSeed"], *scope["seedIDs"]]
            assert [item["Id"] for item in scoped] == scope["seedIDs"]
            anchor = scope["anchor"]
            payload = owner.request(f"/Items/{anchor['id']}/Similar?" + urlencode(dict(UserId=viewer, Limit=100, bypass="moonfin")))
            cards = eligible_server_cards(payload["Items"], anchor["id"], types={anchor["type"]})
            hidden_ids = {item["id"] for item in cards} & stock["userHiddenStatuses"].keys()
            if len(cards) <= 15 or not hidden_ids:
                raise RuntimeError(f"Stock {anchor['type']} Similar needs a late card and an authorized hidden card: "
                                   f"{len(cards)} eligible, {len(hidden_ids)} hidden.")
            scope.update(preflightCount=len(cards), preflightHidden=sorted(hidden_ids))
        stock["viewer"] = viewer
    if server_visibility:
        stock["serverVisibility"] = True
        if tv_sources_visibility:
            stock["tvSourcesVisibility"] = True
        stock["viewer"] = viewer
        anchor = stock["anchor"]["id"]
        payload = owner.request(f"/Items/{anchor}/Similar?" + urlencode(dict(UserId=viewer, Limit=100, bypass="moonfin")))
        cards = eligible_server_cards(payload["Items"], anchor)
        hidden_ids = {item["id"] for item in cards} & stock["userHiddenStatuses"].keys()
        if len(cards) <= 15 or not hidden_ids:
            raise RuntimeError(f"Stock Similar fixture needs a late card and an authorized hidden card: "
                               f"{len(cards)} eligible, {len(hidden_ids)} hidden.")
        stock["serverPreflightEligible"] = len(cards)
        stock["serverPreflightHidden"] = sorted(hidden_ids)
    return viewer, username, password, stock


def eligible_server_cards(items, anchor, *, types=("Movie", "Series")):
    return [
        dict(id=item["Id"], title=item["Name"], type=item["Type"]) for item in items
        if item.get("Id") and item["Id"] != anchor and item.get("Type") in types
        and not (item.get("UserData") or {}).get("Played", False)
        and item.get("LocationType") != "Virtual" and not item.get("IsVirtualItem") and not item.get("IsMissing")
    ]


class RecommendationRelay(BROWSE["LibraryRelay"]):
    do_GET = do_POST = do_HEAD = do_PUT = do_DELETE = BROWSE["LibraryRelay"].exchange

    def catalog_rejection(self, path, query):
        return None

    def authorized(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return bool(token and token[1] in self.server.tokens)

    def request_rejection(self, path, query, body):
        if (path.startswith("/Sessions/Playing") or path.endswith("/PlaybackInfo") or
                path.startswith("/Videos/") and ("stream" in path.lower() or path.endswith(".m3u8"))):
            with self.server.lock:
                self.server.receipt["playback"].append(path)
            return 403
        if self.command in {"POST", "DELETE", "PUT"} and path.startswith(
                ("/UserItems", "/UserPlayedItems", "/UserFavoriteItems", "/Playlists", "/Users/Configuration")):
            with self.server.lock:
                self.server.receipt["writes"].append(path)
            return 403
        return None

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        server = self.server
        if status == 200 and self.command == "GET" and (server.stock.get("serverVisibility") or server.stock.get("pureScopes")):
            route = urlsplit(self.path)
            query = {name.lower(): values[0] for name, values in parse_qs(route.query).items()}
            anchor = re.fullmatch(r"/Items/([a-f0-9]{32})/Similar", route.path)
            if (anchor and query.get("limit") == "100" and query.get("bypass") == "moonfin"
                    and query.get("userid") == server.viewer_id and self.authorized()):
                original = json.loads(body)["Items"]
                pure = server.stock.get("pureScopes")
                scope = next((scope for scope in pure if scope["anchor"]["id"] == anchor[1]), None) if pure else None
                eligible = (eligible_server_cards(original, anchor[1], types={scope["anchor"]["type"]})
                            if scope else eligible_server_cards(original, anchor[1]))
                with server.lock:
                    if pure or "mixedRecommendationOffset" in server.receipt:
                        server.receipt.setdefault("serverSimilar", []).append(
                            dict(anchor=anchor[1], caller=query["userid"], bypass=query["bypass"], items=eligible))
        return super().reply(status, body, content_type, headers)

    def observe_response(self, path, query, body, status):
        if self.command != "GET":
            return
        server = self.server
        items = f"/Users/{server.viewer_id}/Items"
        entry = None
        if (path == items and query.get("sortby") == "DatePlayed" and query.get("filters") == "IsPlayed"
                and query.get("limit") == "30"
                and query.get("fields") == "Overview,Genres,Tags,People,Studios,SeriesId"):
            entry = ("playedSeeds", dict(kind="seed", types=query.get("includeitemtypes"), parent=query.get("parentid")))
        elif (path == items and query.get("sortby") == "PremiereDate" and query.get("limit") == "100"
              and query.get("fields") == "Overview,Genres,Tags,People,Studios"):
            entry = ("recommendations", dict(kind="candidates", types=query.get("includeitemtypes"), parent=query.get("parentid")))
        elif query.get("limit") == "100" and (similar := re.fullmatch(r"/Items/([a-f0-9]{32})/Similar", path)):
            entry = ("recommendations", dict(kind="similar", types=None, anchor=similar[1],
                                            caller=query.get("userid"), bypass=query.get("bypass")))
        elif path.startswith(items + "/") and re.fullmatch(r"[a-f0-9]{32}", path.rsplit("/", 1)[-1]):
            entry = ("details", dict(item=path.rsplit("/", 1)[-1]))
        if entry is not None:
            key, row = entry
            with server.lock:
                authorized = self.authorized() and (row.get("kind") != "similar" or query.get("userid") == server.viewer_id)
                if (key == "playedSeeds" and row["types"] == "Movie,Episode" and authorized and status == 200
                        and server.stock["content"] == "Movie,Series"):
                    server.receipt.setdefault("mixedRecommendationOffset", len(server.receipt["recommendations"]))
                server.receipt[key].append(dict(row, authorized=authorized, status=status))


def assert_receipt(receipt, stock):
    assert receipt["playback"] == receipt["writes"] == []
    content = stock["content"]
    if pure := stock.get("pureScopes"):
        movie, series = pure
        seeds = receipt["playedSeeds"]
        expected_parents = {(scope["seedType"], scope["parent"]) for scope in pure}
        assert all((row["types"], row["parent"]) in expected_parents for row in seeds[:-4])
        assert [(row["types"], row["parent"]) for row in seeds[-4:]] == [
            (scope["seedType"], scope["parent"]) for scope in (movie, movie, series, series)
        ]
        assert all(row["authorized"] and row["status"] == 200 for row in seeds)
        movie_candidates, movie_similar, series_similar, series_candidates = receipt["recommendations"]
        for candidates, scope in ((movie_candidates, movie), (series_candidates, series)):
            assert candidates == dict(kind="candidates", types=scope["anchor"]["type"],
                                      parent=scope["parent"], authorized=True, status=200)
        for similar, scope in ((movie_similar, movie), (series_similar, series)):
            assert similar == dict(kind="similar", types=None, anchor=scope["anchor"]["id"], caller=stock["viewer"],
                                   bypass="moonfin", authorized=True, status=200)
        details = {row["item"] for row in receipt["details"] if row["authorized"] and row["status"] == 200}
        assert {movie["tail"]["id"], series["tail"]["id"], series["anchor"]["id"]} <= details
        assert len(receipt["serverSimilar"]) == 2
        for response, scope in zip(receipt["serverSimilar"], pure):
            cards = response["items"]
            ids = {item["id"] for item in cards}
            assert response["anchor"] == scope["anchor"]["id"] and response["caller"] == stock["viewer"] and response["bypass"] == "moonfin"
            assert len(cards) > 15 and ids & stock["userHiddenStatuses"].keys() and not ids & stock["hiddenStatuses"].keys()
            assert all(item["type"] == scope["anchor"]["type"] for item in cards)
            assert cards[-1]["id"] in details
        return
    if stock.get("tvSourcesVisibility"):
        assert receipt["mixedRecommendationOffset"] == 0
        scoped = receipt["recommendations"]
        assert len(scoped) == 6
        candidates, similar = scoped[:4], scoped[4:]
        assert all(row["kind"] == "candidates" and row["types"] == content
                   and row["authorized"] and row["status"] == 200 for row in candidates)
        assert sorted(row["parent"] for row in candidates) == sorted(stock["allowedLibraries"] * 2)
        anchors = {stock["anchor"]["id"], stock["secondAnchor"]["id"]}
        assert {row["anchor"] for row in similar} == anchors
        assert all(row["kind"] == "similar" and row["caller"] == stock["viewer"]
                   and row["bypass"] == "moonfin" and row["authorized"] and row["status"] == 200 for row in similar)
        seeds = [row for row in receipt["playedSeeds"] if row["types"] == "Movie,Episode"]
        assert sorted(row["parent"] for row in seeds) == sorted(stock["allowedLibraries"] * 2)
        assert all(row["authorized"] and row["status"] == 200 for row in seeds)
        responses = receipt["serverSimilar"]
        assert len(responses) == 2 and {row["anchor"] for row in responses} == anchors
        first = next(row for row in responses if row["anchor"] == stock["anchor"]["id"])
        ids = [item["id"] for item in first["items"]]
        assert len(ids) > 15 and set(ids) & stock["userHiddenStatuses"].keys()
        assert not set(ids) & stock["hiddenStatuses"].keys()
        details = {row["item"] for row in receipt["details"] if row["authorized"] and row["status"] == 200}
        assert {stock["secondAnchor"]["id"], stock["tail"]["id"], ids[-1]} <= details
        return
    if stock.get("serverVisibility"):
        exact_reads = receipt["recommendations"][receipt["mixedRecommendationOffset"]:]
        anchors = {stock["anchor"]["id"], stock["secondAnchor"]["id"]}
        assert len(exact_reads) == 2 and {row["anchor"] for row in exact_reads} == anchors
        assert all(row["kind"] == "similar" and row["caller"] == stock["viewer"]
                   and row["bypass"] == "moonfin" and row["authorized"] and row["status"] == 200 for row in exact_reads)
        seeds = [row for row in receipt["playedSeeds"] if row["types"] == "Movie,Episode"]
        assert sorted(row["parent"] for row in seeds) == sorted(stock["allowedLibraries"])
        assert all(row["authorized"] and row["status"] == 200 for row in seeds)
        responses = receipt["serverSimilar"]
        assert len(responses) == 2 and {row["anchor"] for row in responses} == anchors
        first = next(row for row in responses if row["anchor"] == stock["anchor"]["id"])
        ids = [item["id"] for item in first["items"]]
        assert len(ids) > 15 and set(ids) & stock["userHiddenStatuses"].keys()
        assert not set(ids) & stock["hiddenStatuses"].keys()
        details = {row["item"] for row in receipt["details"] if row["authorized"] and row["status"] == 200}
        assert {stock["secondAnchor"]["id"], ids[-1]} <= details
        assert all(row["authorized"] and row["status"] == 200 for row in receipt["details"])
        return
    if "userHiddenStatuses" in stock:
        exact_reads = receipt["recommendations"][receipt["mixedRecommendationOffset"]:]
        assert len(exact_reads) == 4 and all(row["authorized"] and row["status"] == 200 for row in exact_reads)
        assert all(row["kind"] == "candidates" and row["types"] == content for row in exact_reads)
        assert sorted(row["parent"] for row in exact_reads) == sorted(stock["allowedLibraries"] * 2)
        seeds = [row for row in receipt["playedSeeds"] if row["types"] == "Movie,Episode"]
        assert sorted(row["parent"] for row in seeds) == sorted(stock["allowedLibraries"])
        assert all(row["authorized"] and row["status"] == 200 for row in seeds)
        assert {stock[name]["id"] for name in ("secondAnchor", "tail")} <= {
            row["item"] for row in receipt["details"] if row["authorized"] and row["status"] == 200}
        assert all(row["item"] in stock["visibleIDs"] and row["authorized"] for row in receipt["details"])
        return
    assert {item["kind"] for item in receipt["recommendations"]} == {"candidates", "similar"}
    if content == "Movie,Series":
        exact_reads = receipt["recommendations"][receipt["mixedRecommendationOffset"]:]
        assert len(exact_reads) == 4 and all(row["authorized"] and row["status"] == 200 for row in exact_reads)
        assert [row["types"] for row in exact_reads if row["kind"] == "candidates"] == [content, content]
        assert sorted(row["anchor"] for row in exact_reads if row["kind"] == "similar") == sorted(
            stock[name]["id"] for name in ("anchor", "secondAnchor"))
        assert any(row["types"] == "Movie,Episode" and row["authorized"] and row["status"] == 200
                   for row in receipt["playedSeeds"])
        assert {stock[name]["id"] for name in ("secondAnchor", "tail")} <= {
            row["item"] for row in receipt["details"] if row["authorized"] and row["status"] == 200}
        assert all(row["item"] in stock["visibleIDs"] and row["authorized"] for row in receipt["details"])
        return
    assert any(item["types"] == ("Episode" if content == "Series" else "Movie") for item in receipt["playedSeeds"])
    assert all(item["authorized"] and item["status"] == 200 for item in receipt["recommendations"] + receipt["playedSeeds"])
    assert all(item["types"] == content for item in receipt["recommendations"] if item["kind"] == "candidates")
    assert all(item["anchor"] == stock["anchor"]["id"] for item in receipt["recommendations"] if item["kind"] == "similar")
    if content == "Series":
        assert any(row == {"item": stock["anchor"]["id"], "authorized": True, "status": 200} for row in receipt["details"])
    assert any(row == {"item": stock["tail"]["id"], "authorized": True, "status": 200} for row in receipt["details"])
    assert all(row["item"] in stock["visibleIDs"] and row["authorized"] for row in receipt["details"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    media_options = parser.add_mutually_exclusive_group()
    media_options.add_argument("--series", action="store_true", help="Run only the TV Shows recommendation case for the selected platform.")
    media_options.add_argument("--mixed", action="store_true", help="Run the Movies and TV Shows recommendation case for the selected platform.")
    media_options.add_argument("--mixed-visibility", action="store_true",
                               help="Verify the iPhone Moonfin-ranked mixed shelf with hidden stock libraries.")
    media_options.add_argument("--server-visibility", action="store_true",
                               help="Verify iPhone Media Server Similar with only visible mixed seed parents.")
    media_options.add_argument("--pure-visibility", action="store_true",
                               help="Verify both pure media scopes with both recommendation sources on the selected platform.")
    media_options.add_argument("--tv-sources-visibility", action="store_true",
                               help="Verify both Apple TV mixed sources through one stock native Edit Home transition.")
    parser.add_argument("--ui-only", action="store_true", help="Retry the signed UI selector without repeating the ranking test.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a fresh result bundle.")
    if (args.mixed_visibility or args.server_visibility) and args.platform != "iphone":
        parser.error("The iPhone visibility fixtures require iPhone.")
    if args.tv_sources_visibility and args.platform != "tvos":
        parser.error("The both-sources visibility fixture requires Apple TV.")
    if args.tv_sources_visibility:
        media = "sources_visibility"
    elif args.pure_visibility:
        media = "pure_visibility"
    elif args.server_visibility:
        media = "server_visibility"
    elif args.mixed_visibility:
        media = "mixed_visibility"
    else:
        media = "mixed" if args.mixed else ("series" if args.series else "movie")
    with TemporaryDirectory(prefix=f"stock-{args.platform}-{media}-recommendations-") as temporary:
        root = Path(temporary)
        for name in ("media", "config", "cache"):
            (root / name).mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            origin = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            visibility = args.mixed_visibility or args.server_visibility or args.tv_sources_visibility or args.pure_visibility
            viewer, username, password, stock = (
                prepare_mixed(root, origin, scope_visibility=visibility,
                              server_visibility=args.server_visibility or args.tv_sources_visibility or args.pure_visibility,
                              tv_sources_visibility=args.tv_sources_visibility, pure_visibility=args.pure_visibility)
                if args.mixed or visibility else prepare(root, origin, args.series)
            )
            print("Stock Jellyfin " + DVR["Jellyfin"](origin).request("/System/Info/Public")["Version"], flush=True)
            with ThreadingHTTPServer(("127.0.0.1", 0), RecommendationRelay) as relay:
                relay.upstream = urlsplit(origin)
                relay.viewer_id, relay.stock = viewer, stock
                relay.fixture_key, relay.lock, relay.tokens = secrets.token_urlsafe(24), Lock(), set()
                relay.receipt = dict(recommendations=[], playedSeeds=[], details=[], writes=[], playback=[], stock=stock)
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                relay_url = f"http://127.0.0.1:{relay.server_port}"
                prefix = "TV" if args.platform == "tvos" else "IPHONE"
                env = dict(os.environ, **{f"TEST_RUNNER_MOONFIN_{prefix}_{media.upper()}_RECOMMENDATIONS_" + key: value
                           for key, value in {"URL": relay_url, "KEY": relay.fixture_key,
                                              "USER": username, "PASSWORD": password, "STOCK": json.dumps(stock)}.items()})
                if args.platform == "tvos":
                    tv_selector = {
                        "movie": TV_UI, "series": TV_SERIES_UI, "mixed": TV_MIXED_UI,
                        "sources_visibility": TV_SOURCES_UI, "pure_visibility": TV_PURE_UI,
                    }[media]
                    scheme, tests = "MoonfinNativeTV", (SERIES["TV_SEED"], tv_selector)
                    seed_media = "mixed" if args.tv_sources_visibility else media
                    env.update({"TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_URL": relay_url,
                                "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_USERNAME": username,
                                "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_PASSWORD": password,
                                "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_VIEWER": viewer,
                                f"TEST_RUNNER_MOONFIN_TV_{seed_media.upper()}_RECOMMENDATION_ROW": "1"})
                elif args.pure_visibility:
                    scheme, tests = "MoonfinNative", (PURE_VISIBILITY_UI,) if args.ui_only else (PURE_VISIBILITY_PLAN, PURE_VISIBILITY_UI)
                elif args.server_visibility:
                    scheme, tests = "MoonfinNative", (SERVER_VISIBILITY_UI,) if args.ui_only else (SERVER_VISIBILITY_PLAN, SERVER_VISIBILITY_UI)
                elif args.mixed_visibility:
                    scheme, tests = "MoonfinNative", (VISIBILITY_UI,) if args.ui_only else (VISIBILITY_PLAN, VISIBILITY_UI)
                elif args.mixed:
                    scheme, tests = "MoonfinNative", (MIXED_UI,) if args.ui_only else (MIXED_ORDER, MIXED_UI)
                elif args.series:
                    scheme, tests = "MoonfinNative", (SERIES_UI,)
                else:
                    scheme, tests = "MoonfinNative", (UI,) if args.ui_only else (ORDER, UI)
                selectors = ["-only-testing:" + test for test in tests]
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                        "-derivedDataPath", str(args.derived_data.resolve()), "-jobs", "3", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", "-destination", "id=" + args.device, "-parallel-testing-enabled", "NO",
                        *selectors, "-resultBundlePath", str(args.result_bundle.resolve()),
                    ], check=True, env=env)
                    report = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                        "--path", str(args.result_bundle.resolve())]))
                    assert (report["passedTests"], report["failedTests"], report["skippedTests"]) == (len(selectors), 0, 0)
                finally:
                    relay.shutdown()
                    thread.join()
                    args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
                assert_receipt(relay.receipt, stock)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
