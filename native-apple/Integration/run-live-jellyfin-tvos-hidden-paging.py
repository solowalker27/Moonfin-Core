#!/usr/bin/env python3
"""Exercise entirely filtered Apple TV Home pages on disposable stock Jellyfin."""

import argparse
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
import time
from urllib.parse import parse_qsl, urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
HIDE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-home-hide.py"))
DVR = HIDE["DVR"]
ACTIVITY = HIDE["ACTIVITY"]
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinHiddenHomePagingViewer"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinHiddenHomePagesKeepTheirRawOffsets"
RESUME_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinStandaloneResumePagesKeepTheirBookmarkAndScope"
ORDER_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinEditHomeMovesOneVisibleRowAcrossDisabledPinnedLibraries"
GROUPS_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinEditHomeGroupsStartCollapsedAndPreserveEnabledOrder"
CUSTOM_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinEditHomeAddsAndRemovesTheExactCollection"
DISCOVERY_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinEditHomeDiscoversOnlyOptedInCollectionShelves"
SORT_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinCollectionRowSortUsesServerOrderAndStaysWithItsViewer"
AGGREGATE_PLAYLIST_SORT_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinAggregatePlaylistSortKeepsExactFocusAndViewer"
PLAYLIST_EPISODES_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinDiscoveredPlaylistShowsOnlyItsLinkedEpisodes"
PLAYLIST_ORDER_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinDiscoveredPlaylistSortPreservesStoredOccurrencesAndExactBack"
PLAYLIST_DISCOVERY_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinDiscoversOnlyAuthorizedOptedInPlaylistShelves"
MEMBER_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinDiscoveredCollectionMemberOrderKeepsSeriesCollapsed"
USERNAME = "Hidden Home Paging Viewer"
PEER_USERNAME = "Collection Row Peer"
COLLECTION_NAME = "Evening Collection"
PAGE_SIZE = 18
COUNT = 40
LATER_COUNT = 58
HIDDEN_RESUME_SERIES = "Paging Hidden Resume Series"
HIDDEN_RESUME_EPISODES = ("Paging Hidden Resume Episode 01", "Paging Hidden Resume Episode 02")


EXTRA_COLLECTION_EPISODES = ("Collection Season Two Episode", "Collection Special", "Unrelated Collection Episode")


def make_media(root, movie_count, next_up_count, resume_series, expanded_collection=False):
    clip = root / "fixture.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=navy:s=160x90:r=12:d=90",
        "-f", "lavfi", "-i", "anullsrc=channel_layout=stereo:sample_rate=48000", "-shortest", "-threads", "2",
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", str(clip),
    ], check=True)
    for index in range(movie_count):
        movie = f"Paging Resume Movie {index:02}"
        folder = root / "media" / "movies" / f"{movie} (2025)"
        folder.mkdir(parents=True)
        stem = folder / folder.name
        os.link(clip, stem.with_suffix(".mp4"))
        stem.with_suffix(".nfo").write_text(
            f"<movie><title>{movie}</title><year>2025</year><plot>{movie} stock paging synopsis.</plot></movie>\n"
        )
    shows = [(f"Paging Next Up Series {index:02}", (f"Prior Episode {index:02}", f"Paging Next Up Episode {index:02}"))
             for index in range(next_up_count)]
    if resume_series:
        shows.append((HIDDEN_RESUME_SERIES, HIDDEN_RESUME_EPISODES))
    for series, episodes in shows:
        show = root / "media" / "shows" / f"{series} (2025)"
        season = show / "Season 01"
        season.mkdir(parents=True)
        (show / "tvshow.nfo").write_text(f"<tvshow><title>{series}</title><year>2025</year></tvshow>\n")
        for number, title in enumerate(episodes, start=1):
            episode = season / f"{series} S01E{number:02}"
            os.link(clip, episode.with_suffix(".mp4"))
            episode.with_suffix(".nfo").write_text(
                f"<episodedetails><title>{title}</title><season>1</season><episode>{number}</episode>"
                f"<aired>2025-01-0{number}</aired><plot>{title} stock paging synopsis.</plot></episodedetails>\n"
            )

    if expanded_collection:
        series = "Paging Next Up Series 00"
        for folder, season, title in (
            (series, 2, EXTRA_COLLECTION_EPISODES[0]),
            (series, 0, EXTRA_COLLECTION_EPISODES[1]),
            ("Independent Collection Series", 1, EXTRA_COLLECTION_EPISODES[2]),
        ):
            show = root / "media" / "shows" / f"{folder} (2025)"
            season_dir = show / f"Season {season:02}"
            season_dir.mkdir(parents=True)
            (show / "tvshow.nfo").write_text(f"<tvshow><title>{folder}</title><year>2025</year></tvshow>\n")
            episode = season_dir / f"{folder} S{season:02}E01"
            os.link(clip, episode.with_suffix(".mp4"))
            episode.with_suffix(".nfo").write_text(
                f"<episodedetails><title>{title}</title><season>{season}</season><episode>1</episode>"
                f"<aired>2025-01-01</aired><plot>{title} stock paging synopsis.</plot></episodedetails>\n"
            )


def actual_pages(viewer, viewer_id, endpoint, *allowed_counts):
    path = ("/UserItems/Resume?MediaTypes=Video" if endpoint == "resume" else f"/Shows/NextUp?UserId={viewer_id}")

    def read(offset):
        scope = urlencode({"Limit": PAGE_SIZE, "StartIndex": offset})
        return viewer.request(f"{path}&{scope}")

    first = read(0)
    count = first["TotalRecordCount"]
    assert count in allowed_counts, (endpoint, count, allowed_counts)
    found = []
    for offset in range(0, count, PAGE_SIZE):
        page = first if offset == 0 else read(offset)
        assert page["TotalRecordCount"] == count, (endpoint, page["TotalRecordCount"])
        assert len(page["Items"]) == min(count - offset, PAGE_SIZE)
        found.extend({"id": item["Id"], "title": item["Name"], "series": item.get("SeriesId")} for item in page["Items"])
    assert len({item["id"] for item in found}) == count
    return found



def prepare_playlists(address, admin, viewer, viewer_id, stock, resume, bookmarks, ordering, aggregate_sort,
                      linked_episodes):
    peer, peer_id, peer_password = HIDE["ordinary_viewer"](admin, address, PEER_USERNAME)
    def create(account, user_id, title, movie, *, public=False, shares=()):
        return account.request("/Playlists", "POST", {
            "Name": title, "Ids": [movie["id"]], "UserId": user_id,
            "OpenAccess": public, "IsPublic": public,
            "Users": [{"UserId": user, "CanEdit": False} for user in shares],
        })["Id"]

    manual_title = "Zulu Personal Playlist" if aggregate_sort else "Evening Queue"
    picked_title = "Alpha Personal Playlist" if aggregate_sort else "Evening Queue"
    public_title = "Delta Public Playlist" if aggregate_sort else "Public Evening Queue"
    shared_title = "Bravo Shared Playlist" if aggregate_sort else "Shared Evening Queue"
    private_title = "Omega Peer Playlist" if aggregate_sort else "Private Peer Queue"
    manual = create(viewer, viewer_id, manual_title, resume[0])
    if aggregate_sort:
        time.sleep(1.1)
    picked = create(viewer, viewer_id, picked_title, resume[1])
    if aggregate_sort:
        time.sleep(1.1)
    public = create(peer, peer_id, public_title, resume[2], public=True)
    if aggregate_sort:
        time.sleep(1.1)
    shared = create(peer, peer_id, shared_title, resume[3], shares=[viewer_id])
    private = create(peer, peer_id, private_title, resume[4])
    expected = {
        "active": {manual: manual_title, picked: picked_title, public: public_title, shared: shared_title},
        "peer": {public: public_title, shared: shared_title, private: private_title},
    }
    assert len({manual, picked, public, shared, private}) == 5
    expected_members = {playlist: [movie["id"]] for playlist, movie in zip((manual, picked, public, shared, private), resume)}
    if aggregate_sort:
        viewer.request(f"/Playlists/{picked}/Items?" + urlencode({"Ids": resume[2]["id"]}), "POST")
        expected_members[picked].append(resume[2]["id"])

        def aggregate_order(account, user, sort_by="SortName", direction="Ascending"):
            query = urlencode({"IncludeItemTypes": "Playlist", "Recursive": "true", "SortBy": sort_by,
                               "SortOrder": direction, "Limit": 18})
            return [item["Id"] for item in account.request(f"/Users/{user}/Items?{query}")["Items"]]

        alpha = aggregate_order(viewer, viewer_id)
        date_ascending = aggregate_order(viewer, viewer_id, "DateCreated,SortName")
        date_descending = aggregate_order(viewer, viewer_id, "DateCreated,SortName", "Descending")
        peer_alpha = aggregate_order(peer, peer_id)
        assert alpha == [picked, shared, public, manual], alpha
        assert date_ascending == [manual, picked, public, shared], date_ascending
        assert date_descending == list(reversed(date_ascending)), date_descending
        assert peer_alpha == [shared, public, private], peer_alpha
        control = admin.request("/Collections?" + urlencode({
            "Name": "Collection Sort Control", "Ids": resume[0]["id"],
        }), "POST")["Id"]

        def control_exists():
            request = f"/Users/{viewer_id}/Items?IncludeItemTypes=BoxSet&Recursive=true&Limit=18"
            return {item["Id"] for item in viewer.request(request)["Items"]} == {control}

        for _ in range(25):
            if control_exists():
                break
            time.sleep(1)
        else:
            raise RuntimeError("Stock viewer could not see the isolated Collection control.")

    if ordering:
        playlist_items = f"/Playlists/{picked}/Items"
        for movie in (resume[3], resume[2], resume[1]):
            viewer.request(playlist_items + "?" + urlencode({"Ids": movie["id"]}), "POST")
        default_items = viewer.request(playlist_items + "?" + urlencode({"UserId": viewer_id, "Limit": 500}))["Items"]
        expected_members[picked] = [resume[index]["id"] for index in (1, 3, 2, 1)]
        assert [item["Id"] for item in default_items] == expected_members[picked]
        repeated_ids = [item.get("PlaylistItemId") for item in default_items if item["Id"] == resume[1]["id"]]
        assert len(repeated_ids) == 2 and repeated_ids[0] and repeated_ids[0] == repeated_ids[1]

        def catalog_order(direction):
            path = f"/Users/{viewer_id}/Items?" + urlencode({
                "ParentId": picked, "Recursive": "false", "Limit": 500, "SortBy": "SortName", "SortOrder": direction,
            })
            items = viewer.request(path)["Items"]
            assert all(not item.get("PlaylistItemId") for item in items)
            return [item["Id"] for item in items]

        assert catalog_order("Ascending") == [resume[index]["id"] for index in (1, 2, 3)]
        descending = catalog_order("Descending")
        assert descending == [resume[index]["id"] for index in (3, 2, 1)]
    if linked_episodes:
        target = stock["rawNextUp"][0]
        series = target["series"]
        series_info = viewer.request(f"/Users/{viewer_id}/Items/{series}")
        assert series_info["Type"] == "Series"
        series_items = viewer.request(f"/Shows/{series}/Episodes?" + urlencode({"UserId": viewer_id}))["Items"]
        assert len(series_items) == 2
        earlier = next(item["Id"] for item in series_items if item["Id"] != target["id"])
        selected_items = f"/Playlists/{picked}/Items"
        for entry in [target["id"], resume[2]["id"], earlier, target["id"], resume[2]["id"]]:
            viewer.request(selected_items + "?" + urlencode({"Ids": entry}), "POST")
            expected_members[picked].append(entry)
        actual = viewer.request(selected_items + "?" + urlencode({"UserId": viewer_id, "Limit": 500}))["Items"]
        assert [entry["Id"] for entry in actual] == expected_members[picked]
        repeated_episode = [entry["PlaylistItemId"] for entry in actual if entry["Id"] == target["id"]]
        assert len(repeated_episode) == 2 and repeated_episode[0] == repeated_episode[1]
        assert all(entry.get("SeriesId") == series for entry in actual if entry["Type"] == "Episode")
        explicit = viewer.request(f"/Users/{viewer_id}/Items?" + urlencode({
            "ParentId": picked, "Recursive": "false", "Limit": 500, "SortBy": "SortName", "SortOrder": "Descending",
        }))["Items"]
        assert len(explicit) == 4 and {entry["Id"] for entry in explicit} == set(expected_members[picked])

        def collapsed(items):
            order = []
            seen = set()
            for entry in items:
                if entry["Type"] == "Episode":
                    parent = entry["SeriesId"]
                    if parent not in seen:
                        order.append(parent)
                        seen.add(parent)
                else:
                    order.append(entry["Id"])
            return order

        details = viewer.request(f"/Users/{viewer_id}/Items/{target['id']}")
        episode_source, = details["MediaSources"]
        episode_ticks = 260_120_000
        viewer.request(f"/UserItems/{target['id']}/UserData", "POST",
                       {"PlaybackPositionTicks": episode_ticks, "LastPlayedDate": datetime.now(timezone.utc).isoformat()})
        stock["hidden"] += ["series:" + series, "nextUp:series:" + series]
        assert HIDE["user_data"](viewer, target) == {"position": episode_ticks, "played": False}
        episode_fixture = {
            "series": series, "seriesName": series_info["Name"], "episode": target["id"], "otherEpisode": earlier,
            "episodeSource": episode_source["Id"], "episodeDetails": details["Overview"], "bookmarkTicks": episode_ticks,
            "dedicatedOrder": [entry["Id"] for entry in actual], "dedicatedCollapsed": collapsed(actual),
            "sortedOrder": [entry["Id"] for entry in explicit], "sortedCollapsed": collapsed(explicit),
        }

    def authorized_lists(account, user_id):
        query = urlencode({"IncludeItemTypes": "Playlist", "Recursive": "true", "SortBy": "SortName",
                           "SortOrder": "Ascending", "StartIndex": 0, "Limit": 250})
        return {item["Id"]: item["Name"] for item in account.request(f"/Users/{user_id}/Items?{query}")["Items"]}

    def memberships(account, user_id, keys):
        return {playlist: [entry["Id"] for entry in account.request(
            f"/Playlists/{playlist}/Items?" + urlencode({"UserId": user_id})
        )["Items"]] for playlist in keys}

    def verify_playlists():
        assert authorized_lists(viewer, viewer_id) == expected["active"]
        assert authorized_lists(peer, peer_id) == expected["peer"]
        for account, user, access in ((viewer, viewer_id, "active"), (peer, peer_id, "peer")):
            assert memberships(account, user, expected[access]) == {
                playlist: expected_members[playlist] for playlist in expected[access]
            }

    verify_playlists()
    movie = viewer.request(f"/Users/{viewer_id}/Items/{resume[1]['id']}")
    source, = movie["MediaSources"]
    stock["hidden"] += ["item:" + entry["id"] for entry in resume[:4]]
    stock["editOrder"]["libraryIDs"] = [entry["Id"] for entry in viewer.request(f"/Users/{viewer_id}/Views")["Items"]]
    stock["editPlaylists"] = {
        "manual": manual, "selected": picked, "publicID": public, "shared": shared, "privateID": private,
        "manualTitle": "Manually Pinned Queue", "manualMovie": resume[0]["id"], "targetMovie": resume[1]["id"],
        "targetSource": source["Id"], "targetDetails": movie["Overview"], "bookmarkTicks": bookmarks[resume[1]["id"]],
        "peer": peer_id, "peerName": PEER_USERNAME, "activeIDs": sorted(expected["active"]), "peerIDs": sorted(expected["peer"]),
    }

    if linked_episodes:
        stock["editPlaylists"]["episodes"] = episode_fixture
    if aggregate_sort:
        stock["editPlaylists"]["aggregateSort"] = {
            "alpha": alpha, "dateAscending": date_ascending, "dateDescending": date_descending, "peerAlpha": peer_alpha,
            "collection": control, "titles": expected["active"] | expected["peer"],
            "members": expected_members,
        }

    if ordering:
        stock["editPlaylists"]["ordering"] = {
            "defaultOrder": expected_members[picked], "descendingOrder": descending,
            "repeatedID": repeated_ids[0],
        }

    def verify_after():
        verify_playlists()
        if aggregate_sort:
            assert control_exists()
        untouched = resume if aggregate_sort or linked_episodes else [resume[0], *resume[2:]]
        if linked_episodes:
            assert HIDE["user_data"](peer, target) == {"position": 0, "played": False}
            assert HIDE["user_data"](viewer, {"id": earlier})["played"]
        for entry in untouched:
            assert HIDE["user_data"](viewer, entry) == {"position": bookmarks[entry["id"]], "played": False}
        for entry in resume:
            assert HIDE["user_data"](peer, entry) == {"position": 0, "played": False}
        return {"stockPlaylistsIntact": True, "otherBookmarksIntact": True, "peerBookmarksIntact": True}

    return peer_password, verify_after


def prepare(address, exhaust, movie_count, next_up_count, layout, hold_first, *, username=USERNAME, server_name=None):
    resume_series = layout in {"standalone-resume", "standalone-both"}
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    if not version.startswith("12.4"):
        raise RuntimeError(f"Expected stock Jellyfin 12.4, got {version}.")
    viewer, viewer_id, password = HIDE["ordinary_viewer"](admin, address, username)
    config = admin.request("/System/Configuration")
    config["MinResumeDurationSeconds"] = 0
    if server_name:
        config["ServerName"] = server_name
    admin.request("/System/Configuration", "POST", config)
    admin.add_library("Paging Movies", "movies", "/media/movies")
    admin.add_library("Paging Shows", "tvshows", "/media/shows")
    admin.request("/Library/Refresh", "POST")
    movies = [f"Paging Resume Movie {index:02}" for index in range(movie_count)]
    expanded_collection = layout == "edit-collection-episodes"
    titles = set(movies)
    if expanded_collection:
        titles.update(EXTRA_COLLECTION_EPISODES)
    if resume_series:
        titles.update(HIDDEN_RESUME_EPISODES)
    for prefix in ("Prior Episode", "Paging Next Up Episode"):
        titles.update(f"{prefix} {index:02}" for index in range(next_up_count))
    for _ in range(55):
        request = f"/Users/{viewer_id}/Items?Recursive=true&IncludeItemTypes=Movie,Episode"
        items = {entry["Name"]: entry["Id"] for entry in viewer.request(request)["Items"]}
        if titles.issubset(items):
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index all controlled Home paging media.")
    now = datetime.now(timezone.utc)
    for index in range(next_up_count):
        played_at = (now - timedelta(minutes=index)).isoformat()
        prior = items[f"Prior Episode {index:02}"]
        viewer.request(f"/UserPlayedItems/{prior}?" + urlencode({"DatePlayed": played_at}), "POST")
    resume_titles = [*HIDDEN_RESUME_EPISODES, *movies] if resume_series else movies
    bookmark_ticks = {}
    for index, title in enumerate(resume_titles):
        played_at = (now - timedelta(minutes=index)).isoformat()
        item = items[title]
        ticks = 220_000_000 + index * 10_000
        viewer.request(f"/UserItems/{item}/UserData", "POST",
                       {"PlaybackPositionTicks": ticks, "LastPlayedDate": played_at})
        bookmark_ticks[item] = ticks
    resume = actual_pages(viewer, viewer_id, "resume", len(resume_titles))
    next_counts = (next_up_count, next_up_count + 1) if resume_series else (next_up_count,)
    next_up = actual_pages(viewer, viewer_id, "nextUp", *next_counts)
    assert all(item["series"] for item in next_up)
    collection_sort = layout == "edit-collection-sort"
    collection_members = layout in {"edit-collection-members", "edit-collection-episodes"}
    collection_workflow = layout in {"edit-collection", "edit-discovered"} or collection_sort or collection_members
    playlist_workflow = layout in {"edit-discovered-playlists", "edit-playlist-order", "edit-aggregate-playlist-sort", "edit-playlist-episodes"}
    edit_order = layout in {"edit-order", "edit-groups"} or collection_workflow or playlist_workflow
    resume_prefix = 0 if edit_order or layout == "standalone" else len(resume) if exhaust else 2 * PAGE_SIZE
    next_prefix = 0 if edit_order or layout == "standalone-resume" else len(next_up) if exhaust else 2 * PAGE_SIZE
    hidden = {f"series:{item['series']}" if item["series"] else f"item:{item['id']}" for item in resume[:resume_prefix]}
    for item in next_up[:next_prefix]:
        hidden.update((f"series:{item['series']}", f"nextUp:series:{item['series']}"))
    resume_ids = {item["id"] for item in resume[:PAGE_SIZE]}
    visible_next_up = [item for item in next_up[next_prefix:next_prefix + PAGE_SIZE]
                       if not resume_series or item["id"] not in resume_ids]
    stock = {"version": version, "viewer": viewer_id, "exhaust": exhaust, "hidden": sorted(hidden),
             "standalone": layout != "combined", "holdsFirstPage": hold_first, "both": layout == "standalone-both",
             "visibleResume": resume[resume_prefix:resume_prefix + PAGE_SIZE], "visibleNextUp": visible_next_up,
             "rawResume": resume, "rawNextUp": next_up, "details": {}}
    for item in visible_next_up:
        data = viewer.request(f"/Users/{viewer_id}/Items/{item['id']}")
        stock["details"][item["id"]] = data["Overview"]
    if layout == "standalone" and hold_first:
        item = stock["visibleResume"][0]
        stock["details"][item["id"]] = viewer.request(f"/Users/{viewer_id}/Items/{item['id']}")["Overview"]
    if resume_series:
        series_ids = {item["series"] for item in resume[:resume_prefix] if item["title"] in HIDDEN_RESUME_EPISODES}
        assert len(series_ids) == 1 and None not in series_ids
        stock["hiddenSeries"] = series_ids.pop()
        stock["hiddenEpisodes"] = [items[title] for title in HIDDEN_RESUME_EPISODES]
        if not exhaust:
            item = stock["visibleResume"][1]
            data = viewer.request(f"/Users/{viewer_id}/Items/{item['id']}")
            stock["details"][item["id"]] = data["Overview"]
            source, = data["MediaSources"]
            assert data["UserData"]["PlaybackPositionTicks"] == bookmark_ticks[item["id"]]
            stock["bookmark"] = {"source": source["Id"], "ticks": bookmark_ticks[item["id"]]}
    if edit_order:
        libraries = viewer.request(f"/Users/{viewer_id}/Views")["Items"]
        movie_library, = (library for library in libraries if library["Name"] == "Paging Movies")
        movie = resume[-1] if collection_workflow else resume[0]
        episode, = next_up
        data = viewer.request(f"/Users/{viewer_id}/Items/{movie['id']}")
        source, = data["MediaSources"]
        stock["editOrder"] = {"libraryIDs": [library["Id"] for library in libraries], "pinnedLibraryID": movie_library["Id"],
                              "movieID": movie["id"], "episodeID": episode["id"], "movieDetails": data["Overview"],
                              "source": source["Id"], "ticks": bookmark_ticks[movie["id"]]}
    if playlist_workflow:
        peer_password, verify_after = prepare_playlists(address, admin, viewer, viewer_id, stock, resume,
                                                        bookmark_ticks, ordering=layout == "edit-playlist-order",
                                                        aggregate_sort=layout == "edit-aggregate-playlist-sort",
                                                        linked_episodes=layout == "edit-playlist-episodes")
        return stock, password, peer_password, verify_after
    if not collection_workflow:
        return stock, password, None, None
    scan_path = "/ScheduledTasks/" + next(task["Id"] for task in admin.request("/ScheduledTasks")
                                          if task["Key"] == "RefreshLibrary")

    def completed_scan(after=None):
        for _ in range(40):
            scan = admin.request(scan_path)
            result = scan.get("LastExecutionResult") or {}
            if scan["State"] == "Idle" and result.get("Status") == "Completed" and result != after:
                return result
            time.sleep(1)
        raise RuntimeError("Stock Jellyfin did not finish indexing the owned fixture libraries.")

    previous_scan = completed_scan()
    peer, peer_id, peer_password = HIDE["ordinary_viewer"](admin, address, PEER_USERNAME)
    owned, target, neighbor = resume[:3]
    manual_title = "Zulu Fixture Collection" if collection_sort else COLLECTION_NAME
    candidate_title = "Alpha Fixture Collection" if collection_sort else COLLECTION_NAME

    def create_collection(title, movie):
        return admin.request("/Collections?" + urlencode({"Name": title, "Ids": movie["id"]}), "POST")["Id"]

    kept = create_collection(manual_title, owned)
    if collection_sort:
        time.sleep(1.1)
        candidate = create_collection(candidate_title, target)
    else:
        candidate = create_collection("Collection Fixture Temporary", target)
        metadata = admin.request("/Items/" + candidate)
        metadata["Name"] = COLLECTION_NAME
        metadata["LockData"] = True
        admin.request("/Items/" + candidate, "POST", metadata)
    links = {kept: (manual_title, owned), candidate: (candidate_title, target)}
    if collection_sort:
        time.sleep(1.1)
        third_title = "Middle Fixture Collection"
        third = create_collection(third_title, neighbor)
        links[third] = (third_title, neighbor)
    assert len(links) == (3 if collection_sort else 2)

    members = {collection: [movie["id"]] for collection, (_, movie) in links.items()}
    if collection_members:
        extra = resume[3]
        series_id = next_up[0]["series"]
        episode_id = next_up[0]["id"]
        series = viewer.request(f"/Users/{viewer_id}/Items/{series_id}")
        assert series["Type"] == "Series" and series["Name"] == "Paging Next Up Series 00"
        members[kept].append(neighbor["id"])
        members[candidate].extend([extra["id"], series_id])
        if expanded_collection:
            ordinary_episode = items[EXTRA_COLLECTION_EPISODES[2]]
            members[candidate].append(ordinary_episode)

    # The first BoxSet also creates Jellyfin's virtual Collections library.
    # Write the exact links once that new library has completed its first scan.
    admin.request("/Library/Refresh", "POST")
    completed_scan(after=previous_scan)
    for collection, ids in members.items():
        admin.request(f"/Collections/{collection}/Items?" + urlencode({"Ids": ",".join(ids)}), "POST")

    def collections(viewer, viewer_id):
        scope = f"/Users/{viewer_id}/Items?"
        query = urlencode({"IncludeItemTypes": "BoxSet", "Recursive": "true"})
        available = {item["Id"]: item["Name"] for item in viewer.request(scope + query)["Items"]}
        return (available, {
            collection: sorted(item["Id"] for item in viewer.request(scope + urlencode(
                {"ParentId": collection, "Recursive": "false"}))["Items"])
            for collection in links
        })

    expected = ({collection: title for collection, (title, _) in links.items()},
                {collection: sorted(ids) for collection, ids in members.items()})
    for _ in range(25):
        observed = (collections(viewer, viewer_id), collections(peer, peer_id))
        if observed == (expected, expected):
            break
        time.sleep(1)
    else:
        raise RuntimeError(f"Stock Jellyfin did not index the controlled collections and their exact members: {observed}")
    hidden_movies = resume[:4] if collection_members else (owned, target)
    stock["hidden"] += ["item:" + item["id"] for item in hidden_movies]
    movie = viewer.request(f"/Users/{viewer_id}/Items/{target['id']}")
    source, = movie["MediaSources"]
    after_collections = viewer.request(f"/Users/{viewer_id}/Views")["Items"]
    stock["editOrder"]["libraryIDs"] = [item["Id"] for item in after_collections]
    stock["editCollection"] = {
        "title": manual_title, "targetTitle": candidate_title, "retained": kept, "added": candidate, "retainedMovie": owned["id"],
        "targetMovie": target["id"], "targetDetails": movie["Overview"], "targetSource": source["Id"],
        "bookmarkTicks": bookmark_ticks[target["id"]], "peer": peer_id, "peerName": PEER_USERNAME,
    }
    if collection_sort:
        def ordered(viewer, viewer_id, sort_by, direction):
            query = urlencode({"IncludeItemTypes": "BoxSet", "Recursive": "true", "SortBy": sort_by,
                               "SortOrder": direction, "Limit": 18})
            response = viewer.request(f"/Users/{viewer_id}/Items?{query}")
            return [item["Id"] for item in response["Items"]]

        title_order = ordered(viewer, viewer_id, "SortName", "Ascending")
        date_order = ordered(viewer, viewer_id, "DateCreated,SortName", "Ascending")
        reversed_date = ordered(viewer, viewer_id, "DateCreated,SortName", "Descending")
        assert title_order == [candidate, third, kept]
        assert len({tuple(title_order), tuple(date_order), tuple(reversed_date)}) == 3, (
            title_order, date_order, reversed_date
        )
        assert ordered(peer, peer_id, "SortName", "Ascending") == title_order
        stock["collectionSort"] = {
            "titleOrder": title_order, "dateOrder": date_order, "descendingDateOrder": reversed_date,
            "titles": {collection: title for collection, (title, _) in links.items()},
            "members": {collection: movie["id"] for collection, (_, movie) in links.items()},
        }

    if collection_members:
        def ordered(collection, **order):
            query = urlencode({"ParentId": collection, "Recursive": "false", "Limit": 18, **order})
            return [item["Id"] for item in viewer.request(f"/Users/{viewer_id}/Items?{query}")["Items"]]

        original = ordered(candidate)
        reverse_name = ordered(candidate, SortBy="SortName", SortOrder="Descending")
        assert set(original) == set(reverse_name) == set(members[candidate])
        if not expanded_collection:
            assert original != reverse_name and reverse_name[-1] == series_id, (original, reverse_name)
        assert episode_id not in original
        stock["collectionMembers"] = {
            "series": series_id, "episode": episode_id,
            "defaultOrder": original, "reverseNameOrder": reverse_name, "manualOrder": ordered(kept),
        }

    if expanded_collection:
        stock["hidden"].append("series:" + series_id)
        result = viewer.request(f"/Shows/{series_id}/Episodes?" + urlencode({"UserId": viewer_id, "Limit": 100}))
        episodes = result["Items"]
        assert len(episodes) == 4 and all(entry["SeriesId"] == series_id for entry in episodes)
        episode_order = [entry["Id"] for entry in sorted(
            episodes, key=lambda entry: (entry["ParentIndexNumber"] == 0, entry["ParentIndexNumber"], entry["IndexNumber"])
        )]
        assert episode_order[1:] == [episode_id, items[EXTRA_COLLECTION_EPISODES[0]], items[EXTRA_COLLECTION_EPISODES[1]]]
        assert ordinary_episode not in episode_order
        episode = viewer.request(f"/Users/{viewer_id}/Items/{episode_id}")
        source, = episode["MediaSources"]
        ticks = 260_120_000
        viewer.request(f"/UserItems/{episode_id}/UserData", "POST",
                       {"PlaybackPositionTicks": ticks, "LastPlayedDate": now.isoformat()})
        assert HIDE["user_data"](viewer, {"id": episode_id}) == {"position": ticks, "played": False}
        stock["collectionMembers"]["expansion"] = {
            "episodeOrder": episode_order, "ordinaryEpisode": ordinary_episode,
            "episodeSource": source["Id"], "episodeDetails": episode["Overview"], "bookmarkTicks": ticks,
            "expandedOrder": [member for entry in original for member in (episode_order if entry == series_id else [entry])],
        }

    def verify_after():
        observed = (collections(viewer, viewer_id), collections(peer, peer_id))
        assert observed == (expected, expected), observed
        untouched = [item for item in resume if item["id"] != target["id"]] if collection_members and not expanded_collection else (
            tuple(resume) if expanded_collection else (owned, neighbor, target) if collection_sort else (owned, neighbor))
        for item in untouched:
            assert HIDE["user_data"](viewer, item) == {"position": bookmark_ticks[item["id"]], "played": False}
        for item in resume:
            assert HIDE["user_data"](peer, item) == {"position": 0, "played": False}
        if expanded_collection:
            for item in [*episode_order, ordinary_episode]:
                assert HIDE["user_data"](peer, {"id": item}) == {"position": 0, "played": False}
            for item in (ordinary_episode, *episode_order[2:]):
                assert HIDE["user_data"](viewer, {"id": item}) == {"position": 0, "played": False}
        return {"stockCollectionsIntact": True, "unplayedBookmarksIntact": True, "secondViewerStockStateIntact": True}

    return stock, password, peer_password, verify_after


class PagingRelay(ACTIVITY["ActivityRelay"]):
    def do_POST(self):
        if self.path != "/fixture/deny-collection-episodes":
            return self.exchange()
        if not self.server.series_id or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
            return self.reply(404)
        self.server.deny_series_episodes.set()
        return self.reply(204)

    def catalog_rejection(self, path, query):
        parent = self.server.playlist_episode_parent
        if parent and self.command == "GET" and path in {
            f"/Items/{parent}", f"/Users/{self.server.viewer_id}/Items/{parent}",
        }:
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            with self.server.lock:
                authorized = token and token[1] in self.server.tokens
            if authorized:
                self.observe_response(path, query, None, 403)
                return 403
        if (self.server.deny_series_episodes.is_set() and self.command == "GET"
                and path == f"/Shows/{self.server.series_id}/Episodes" and query.get("limit") == "100"
                and query.get("userid") == self.server.viewer_id):
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            with self.server.lock:
                authorized = token and token[1] in self.server.tokens
            if authorized:
                self.observe_response(path, query, None, 403)
                return 403
        return super().catalog_rejection(path, query)

    def request_rejection(self, path, query, body):
        if path != self.server.hold_path or query.get("startindex") != "18":
            return None
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            if self.server.receipt["held"] or not token or token[1] not in self.server.tokens:
                return None
            self.server.receipt["held"] = True
        return None if self.server.released.wait(25) else 504

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        kind = {"/UserItems/Resume": "resume", "/Shows/NextUp": "nextUp"}.get(path)
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            authorized = bool(token and token[1] in self.server.tokens)
            if kind and self.command == "GET":
                scope = (query.get("userid") == self.server.viewer_id if kind == "nextUp"
                         else query.get("mediatypes") == "Video" and "userid" not in query)
                self.server.receipt["pages"].append({"source": kind, "offset": int(query.get("startindex", "0")),
                                                     "limit": int(query.get("limit", "0")), "status": status,
                                                     "authorized": authorized and scope})
            elif "startindex" in query and query["startindex"] != "0":
                self.server.receipt["otherPaging"].append(dict(path=path, status=status))
            if self.server.series_id and path == f"/Shows/{self.server.series_id}/Episodes" and self.command == "GET":
                self.server.receipt["seriesEpisodes"].append({
                    "authorized": authorized and query.get("userid") == self.server.viewer_id, "status": status,
                    "limit": int(query.get("limit", "0")),
                    "viewer": "active" if authorized else
                    "peer" if token and token[1] in self.server.peer_tokens else "unknown",
                })
            if self.server.playlist_ids and self.command == "GET" and (match := re.fullmatch(
                    r"/Playlists/([^/]+)(?:/(Items|Users))?", path)):
                viewer = "active" if authorized else "peer" if token and token[1] in self.server.peer_tokens else "unknown"
                self.server.receipt["playlistReads"].append({
                    "playlist": match[1], "resource": match[2] or "metadata", "status": status, "viewer": viewer,
                    "scoped": query.get("userid") == (self.server.viewer_id if authorized else self.server.peer_id),
                    "limit": int(query.get("limit", "0")),
                })
            if self.server.playlist_ids and self.command == "GET" and query.get("parentid") in self.server.playlist_ids:
                viewer = ("active" if authorized and path == f"/Users/{self.server.viewer_id}/Items" else
                          "peer" if token and token[1] in self.server.peer_tokens and path == f"/Users/{self.server.peer_id}/Items"
                          else "unknown")
                self.server.receipt["playlistParentReads"].append({
                    "playlist": query["parentid"], "viewer": viewer, "status": status, "recursive": query.get("recursive"),
                    "sortBy": query.get("sortby"), "sortOrder": query.get("sortorder"), "limit": int(query.get("limit", "0")),
                })
            if self.server.collection_ids or self.server.playlist_ids:
                collection = query.get("parentid")
                if self.command == "GET" and (collection in self.server.collection_ids or query.get("includeitemtypes") == "BoxSet"):
                    self.server.receipt["collections"].append({
                        "collection": collection, "status": status,
                        "offset": int(query.get("startindex", "0")), "limit": int(query.get("limit", "0")),
                        "recursive": query.get("recursive"), "sortBy": query.get("sortby"), "sortOrder": query.get("sortorder"),
                        "viewer": "active" if authorized and path == f"/Users/{self.server.viewer_id}/Items" else
                        "peer" if token and token[1] in self.server.peer_tokens and path == f"/Users/{self.server.peer_id}/Items"
                        else "unknown",
                    })
                elif self.command in {"POST", "DELETE", "PUT", "PATCH"} and not (
                    path in {"/Users/AuthenticateByName", "/Sessions/Capabilities/Full"} or
                    path.startswith("/Sessions/Playing") or path.endswith("/PlaybackInfo")
                ):
                    self.server.receipt["unexpectedWrites"].append({"path": path, "method": self.command, "status": status})

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        path = urlsplit(self.path)
        if self.server.playlist_ids and self.command == "GET" and path.path.endswith("/Items"):
            query = {key.lower(): value for key, value in parse_qsl(path.query)}
            if query.get("includeitemtypes") == "Playlist":
                token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
                with self.server.lock:
                    viewer = ("active" if token and token[1] in self.server.tokens
                              and path.path == f"/Users/{self.server.viewer_id}/Items" else
                              "peer" if token and token[1] in self.server.peer_tokens
                              and path.path == f"/Users/{self.server.peer_id}/Items" else "unknown")
                    items = json.loads(body).get("Items", []) if status == 200 else []
                    self.server.receipt["playlistDiscovery"].append({
                        "viewer": viewer, "status": status, "ids": sorted(item["Id"] for item in items),
                        "limit": int(query.get("limit", 0)), "offset": int(query.get("startindex", 0)),
                        "recursive": query.get("recursive"), "sortBy": query.get("sortby"), "sortOrder": query.get("sortorder"),
                    })
        if self.server.peer_id and status == 200 and self.path == "/Users/AuthenticateByName":
            login = json.loads(body)
            if login["User"]["Id"] == self.server.peer_id and not login["User"]["Policy"]["IsAdministrator"]:
                with self.server.lock:
                    self.server.peer_tokens.add(login["AccessToken"])
        return super().reply(status, body, content_type, headers)

    do_DELETE = ACTIVITY["ActivityRelay"].exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated Apple TV simulator ID.")
    parser.add_argument("--case", choices=("later-visible", "exhausted"), required=True)
    parser.add_argument("--layout", choices=("combined", "standalone", "standalone-resume", "standalone-both", "edit-order", "edit-groups", "edit-collection", "edit-discovered", "edit-collection-sort", "edit-collection-members", "edit-collection-episodes", "edit-discovered-playlists", "edit-playlist-order", "edit-aggregate-playlist-sort", "edit-playlist-episodes"), default="combined")
    parser.add_argument("--hold-first", action="store_true", help="Hold the first continuation of the row under test.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.hold_first and (args.layout not in {"standalone", "standalone-both"} or args.case != "later-visible"):
        parser.error("--hold-first requires later-visible with the standalone or standalone-both layout.")
    edit_home_tests = {"edit-order": ORDER_UI, "edit-groups": GROUPS_UI, "edit-collection": CUSTOM_UI, "edit-discovered": DISCOVERY_UI,
                       "edit-collection-sort": SORT_UI, "edit-collection-members": MEMBER_UI,
                       "edit-discovered-playlists": PLAYLIST_DISCOVERY_UI, "edit-playlist-order": PLAYLIST_ORDER_UI,
                       "edit-aggregate-playlist-sort": AGGREGATE_PLAYLIST_SORT_UI,
                       "edit-playlist-episodes": PLAYLIST_EPISODES_UI,
                       "edit-collection-episodes":
                           "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinDiscoveredCollectionShowsIndividualEpisodes"}
    if args.layout in edit_home_tests and args.case != "later-visible":
        parser.error("The Edit Home layouts use the later-visible case.")
    with TemporaryDirectory(prefix="moonfin-stock-tv-hidden-paging-") as temporary:
        root = Path(temporary)
        for name in ("media", "config", "cache"):
            (root / name).mkdir()
        exhaust = args.case == "exhausted"
        resume_series = args.layout in {"standalone-resume", "standalone-both"}
        resume_count = LATER_COUNT if resume_series and not exhaust else COUNT
        movie_count = resume_count - (len(HIDDEN_RESUME_EPISODES) if resume_series else 0)
        next_up_count = COUNT if exhaust or args.layout == "standalone-resume" else LATER_COUNT
        if args.layout in edit_home_tests:
            movie_count, next_up_count = 1, 1
        if args.layout in {"edit-collection", "edit-discovered", "edit-collection-sort"}:
            movie_count = 3
        if args.layout in {"edit-collection-members", "edit-collection-episodes", "edit-discovered-playlists",
                           "edit-playlist-order", "edit-aggregate-playlist-sort", "edit-playlist-episodes"}:
            movie_count = 5
        test = edit_home_tests.get(args.layout, RESUME_UI if resume_series else UI)
        make_media(root, movie_count, next_up_count, resume_series, args.layout == "edit-collection-episodes")
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-tv-hidden-paging",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password, peer_password, verify_after = prepare(address, exhaust, movie_count, next_up_count, args.layout, args.hold_first)
            with ThreadingHTTPServer(("127.0.0.1", 0), PagingRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = stock["viewer"]
                relay.tokens = set()
                relay.peer_tokens = set()
                collection = stock.get("editCollection")
                playlist = stock.get("editPlaylists")
                relay.peer_id = (collection or playlist or {}).get("peer")
                relay.playlist_ids = set(playlist["activeIDs"] + playlist["peerIDs"]) if playlist else set()
                sorting = stock.get("collectionSort")
                relay.playlist_episode_parent = (playlist or {}).get("episodes", {}).get("series")
                relay.series_id = stock.get("collectionMembers", {}).get("series") or relay.playlist_episode_parent
                relay.deny_series_episodes = Event()
                relay.collection_ids = (set(sorting["titles"]) if sorting else
                                        {collection["added"], collection["retained"]} if collection else set())
                if playlist and (aggregate := playlist.get("aggregateSort")):
                    relay.collection_ids.add(aggregate["collection"])
                relay.lock = Lock()
                relay.hold_path = ({"standalone": "/Shows/NextUp", "standalone-both": "/UserItems/Resume"}[args.layout]
                                   if args.hold_first else None)
                relay.released = Event()
                relay.receipt = {"transport": [], "details": [], "edl": [], "pages": [], "otherPaging": [], "held": False,
                                 "collections": [], "unexpectedWrites": [], "seriesEpisodes": [],
                                 "playlistDiscovery": [], "playlistReads": [], "playlistParentReads": []}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                environment = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_TV_HIDDEN_PAGING_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_TV_HIDDEN_PAGING_USERNAME": USERNAME,
                    "TEST_RUNNER_MOONFIN_TV_HIDDEN_PAGING_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_TV_HIDDEN_PAGING_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_HIDDEN_PAGING_STOCK": json.dumps(stock),
                })
                if peer_password is not None:
                    environment["TEST_RUNNER_MOONFIN_TV_HIDDEN_PAGING_PEER_PASSWORD"] = peer_password
                try:
                    status = subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                        "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath",
                        str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                        "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                        "-only-testing:" + HOST, "-only-testing:" + test,
                    ], env=environment).returncode
                    if status == 0:
                        summary = json.loads(subprocess.check_output([
                            "xcrun", "xcresulttool", "get", "test-results", "summary",
                            "--path", str(args.result_bundle.resolve()),
                        ]))
                        assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
                    if verify_after is not None:
                        relay.receipt["readback"] = verify_after()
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
