#!/usr/bin/env python3
"""Run signed native library browsing against a disposable stock Jellyfin."""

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
import subprocess
import tempfile
from threading import Event, Lock, Thread
import time
from unicodedata import combining, normalize
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import Request, urlopen


NATIVE = Path(__file__).resolve().parents[1]
DVR = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-dvr.py"))
TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
        "testStockJellyfinBrowseSearchKeepsTheExactLibraryPagesAndQueryOnBack")
FOLDER_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
               "testStockJellyfinFolderShowsDirectoriesBeforePagedMediaAndPreservesParentSearch")
FOLDER_VIEW_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
                    "testStockJellyfinFolderViewDefaultsAndRemembersTheExactLibrary")
IPAD_MOVIE_VIEWER_SEED = ("MoonfinNativeTests/LibraryBrowsingPreferencesTests/"
                         "testSeedStockIPadMovieLibraryViewer")
IPAD_MOVIE_FOLDER_VIEW_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
                              "testStockJellyfinIPadMovieFolderViewKeepsExactLibraryAndBack")
CLEAR_FILTERS_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
                      "testStockJellyfinClearFiltersRestoresOnlyTheSelectedLibrary")
IPAD_LETTER_INDEX_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
                          "testStockJellyfinIPadLibraryAlphabetScrubsExactFilteredPagesAndReturns")
TV_LETTER_INDEX_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                        "testAppleTVJellyfinAlphabetJumpsToAFilteredTitleAndReturnsToTheIndex")
TV_LIBRARY_CARD_PLAY_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                            "testAppleTVJellyfinMovieLibraryContextStartsTheExactGridOrListMovie")
TV_SEARCH_MOVIE_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                        "testStockJellyfinAppleTVSearchMovieContextPlaysAndResumesTheFocusedResult")
TV_LIBRARY_DECADE_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                         "testAppleTVJellyfinMovieLibraryGroupsByDecadeAndPreservesPlaybackFocus")
TV_LIBRARY_RATINGS_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                          "testAppleTVJellyfinMovieLibraryGroupsByParentalRatingAndPersistsScope")
TV_LIBRARY_METADATA_GROUPS_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                                   "testAppleTVJellyfinMovieLibraryGroupsByGenreAndStudio")
TV_LIBRARY_GROUPED_FAVORITE_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                                    "testAppleTVJellyfinGroupedFavoriteRemovalKeepsTheNewBrowseFocus")
TV_LIBRARY_GROUPED_FAVORITE_RAIL_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                                         "testAppleTVJellyfinGroupedFavoriteRemovalMovesFocusWhenARailDisappears")
TV_LIBRARY_GROUPED_FAVORITE_SEED = ("MoonfinNativeTVTests/LiveTVChannelPickerTests/"
                                    "testSeedAppleTVJellyfinGroupedFavoritesViewer")
IPHONE_LIBRARY_COLLECTIONS_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
                                  "testStockIPhoneJellyfinFlatLibraryCollections")
IPHONE_LIBRARY_COLLECTION_DEFAULT_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
                                          "testStockIPhoneJellyfinLibraryCollectionDefaultIsProfileScoped")
LIBRARY_COLLECTION_DEFAULT_CONTRACT = "LibraryBrowsingPreferencesTests/testCollectionDefaultMigratesLegacyChoicesAndKeepsExplicitOverrides"
TV_LIBRARY_COLLECTION_DEFAULT_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                                      "testAppleTVJellyfinLibraryCollectionDefaultIsProfileScoped")
IPHONE_GENRE_COLLECTIONS_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
                                 "testStockIPhoneJellyfinTypedGenreCollectionsKeepExactMembersAndBack")
GENRE_COLLECTIONS_CONTRACT = "LibraryBrowsingPreferencesTests/testJellyfinGenreCollectionRequestsKeepTypedParentAndMemberScope"
IPHONE_MOVIE_GENRE_QUEUE_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
                                "testStockIPhoneJellyfinMovieGenreCollectionPlaysAndShufflesTheCompleteExactQueue")
MOVIE_GENRE_QUEUE_CONTRACT = "ContainerPlaybackTests/testScopedMovieCollectionPlaybackRequiresCompleteExactMoviesAndPreservesBookmark"
TV_MOVIE_GENRE_QUEUE_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                            "testAppleTVJellyfinMovieGenreCollectionPlaysAndShufflesTheCompleteExactEDLQueue")
MOVIE_GENRE_QUEUE_EDL = "0 4 0\n30 34 0\n"
TV_GENRE_COLLECTIONS_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                            "testAppleTVJellyfinTypedGenreCollectionsKeepMembersAndSiriBack")
TV_LIBRARY_COLLECTIONS_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                               "testAppleTVJellyfinFlatLibraryCollections")
IPHONE_LIBRARY_COLLECTIONS_CONTRACT = ("MoonfinNativeTests/LibraryBrowsingPreferencesTests/"
                                      "testIPhoneCollectionGroupingKeepsExactFlatRequestAndSavedScope")
IPHONE_LIBRARY_GROUPS_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
                              "testStockIPhoneJellyfinGroupsMoviesAndSeriesAndReturnsToTheExactCategory")
IPHONE_LIBRARY_GENRE_GROUPS_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
                                    "testStockIPhoneJellyfinGroupsMoviesAndSeriesInsideTheirLibraryGenres")
TV_LIBRARY_GENRE_GROUPS_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                                "testAppleTVJellyfinGroupsMoviesAndSeriesInsideTheirLibraryGenres")
IPHONE_GENRE_LIBRARY_FILTER_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
                                     "testStockIPhoneJellyfinGenreLibraryPickerKeepsExactScopedResults")
IPHONE_HOME_GENRE_LIBRARY_FILTER_TEST = ("MoonfinNativeUITests/FederatedSearchUITests/"
                                          "testStockIPhoneJellyfinHomeGenreUsesItsAuthorizedLibraryPicker")
TV_HOME_GENRE_LIBRARY_FILTER_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                                    "testAppleTVJellyfinHomeGenreUsesItsAuthorizedLibraryPicker")
TV_GENRE_LIBRARY_FILTER_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                                "testAppleTVJellyfinGenreLibraryPickerKeepsExactScopedResults")
GROUPING_GENRE = "Showcase"
TV_LIBRARY_SERIES_GROUPS_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                                 "testAppleTVJellyfinSeriesLibraryGroupsAndPreservesTheExactOccurrence")
TV_LIBRARY_DECADE_SEED = ("MoonfinNativeTVTests/LiveTVChannelPickerTests/"
                         "testSeedAppleTVJellyfinLibraryDecadeViewers")
IPHONE_INFO_TOUCH_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                          "testStockJellyfinIPhoneTouchReturnsFromPlaybackInfo")
IPHONE_LIBRARY_MOVIE_ACTIONS_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                                     "testStockJellyfinIPhoneLibraryMovieContextActionsInGridAndList")
IPHONE_SEARCH_MOVIE_TEST = ("MoonfinNativeUITests/PlaybackInformationUITests/"
                            "testStockJellyfinIPhoneSearchMovieContextPlaysAndResumesTheExactResult")
IPHONE_SEARCH_MOVIE_SCOPE_TEST = ("MoonfinNativeTests/NativeSearchSectionsTests/"
                                  "testMovieSearchPlaybackUsesOnlyTheActiveLocalJellyfinProfile")
TV_LIBRARY_CARD_PLAY_SEED = ("MoonfinNativeTVTests/LiveTVChannelPickerTests/"
                            "testSeedAppleTVJellyfinLibraryCardPlaybackViewer")
TV_LIBRARY_CARD_WATCHED_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                                "testAppleTVJellyfinMovieCardWatchStateIsScopedAndPreservesBrowseFocus")
TV_LIBRARY_CARD_FAVORITE_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                                 "testAppleTVJellyfinMovieCardFavoritesAreScopedAndPreserveBrowseFocus")
TV_LIBRARY_CARD_PLAYLIST_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                                 "testAppleTVJellyfinMovieCardAddsToAnExistingPrivatePlaylist")
TV_PLAYLIST_ROW_PLAY_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                             "testAppleTVStockJellyfinPlaylistRowPlaysTheExactOccurrenceAndKeepsItsQueue")
TV_PLAYLIST_NEXT_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                         "testAppleTVStockJellyfinPlaylistNextStepsItsChapterBeforeTheExactQueueOccurrence")
TV_PLAYLIST_TERMINAL_NEXT_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                                  "testAppleTVStockJellyfinTerminalPlaylistNextUsesChapterThenOrdinaryFinish")
TV_PLAYLIST_PREVIOUS_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                             "testAppleTVStockJellyfinPlaylistPreviousStepsChaptersAndTheExactPriorOccurrence")
TV_TYPED_FOLDER_DEFAULTS_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                                "testAppleTVJellyfinMixedAndHomeVideosDefaultToFoldersAndSaveOwnFlatOverrides")
TV_TYPED_FOLDER_DEFAULTS_SEED = ("MoonfinNativeTVTests/LiveTVChannelPickerTests/"
                                "testSeedAppleTVJellyfinTypedFolderDefaultsViewer")
TV_FOLDER_VIEW_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                       "testAppleTVJellyfinMoviesFolderViewPersistsOnlyInItsOwnLibrary")
TV_FOLDER_VIEW_SEED = ("MoonfinNativeTVTests/LiveTVChannelPickerTests/"
                       "testSeedAppleTVJellyfinFolderViewViewer")
TV_FOLDER_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                  "testAppleTVJellyfinPlainFolderOpensDirectPagesAndRestoresParentFocus")
TV_FOLDER_SEED = ("MoonfinNativeTVTests/LiveTVChannelPickerTests/"
                  "testSeedAppleTVJellyfinFolderViewer")
TV_LIBRARY_SEARCH_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                          "testAppleTVJellyfinLibrarySearchKeepsItsExactFilteredPagesAndResultOnBack")
TV_LETTER_INDEX_SEED = ("MoonfinNativeTVTests/LiveTVChannelPickerTests/"
                        "testSeedAppleTVJellyfinLetterIndexViewer")
TV_CLEAR_FILTERS_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                         "testAppleTVJellyfinClearFiltersRecoversAnEmptyLibraryAndRestoresItsAlphabet")
TV_FACET_SEARCH_TEST = ("MoonfinNativeTVUITests/MoonfinUITests/"
                        "testAppleTVJellyfinSearchesLongTagAndGenreFacetsWithinTheExactLibrary")
TV_CLEAR_FILTERS_SEED = ("MoonfinNativeTVTests/LiveTVChannelPickerTests/"
                         "testSeedAppleTVJellyfinClearFiltersViewer")
USERNAME = "library-viewer"
OWNED = "Owned Archive"
OUTSIDE = "Other Archive"
EARLY = "Cançó of the Archive"
LATE = "Late Archive Feature"
ALIAS = "Zulu Álias Archive"
DECOY = "Álias Outside the Library"
FOLDER_LIBRARY = "Field Library"
FOLDER = "Field Notes"
NESTED = "Zulu Workbook"
OUTSIDE_FOLDER = "Other Folder"
DIRECTORIES = "Folder,CollectionFolder,UserView,PhotoAlbum"


def create_template(root):
    template = root / "template.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
        "color=c=navy:s=320x180:r=24:d=6", "-c:v", "libx264", "-preset", "ultrafast",
        "-pix_fmt", "yuv420p", str(template),
    ], check=True)
    return template


def arrange_catalog(root, administrator, viewer, viewer_id, *, alphabet=False):
    template = create_template(root)
    prefix_count = 119 if alphabet else 59
    titles = [(f"A Archive Entry {index:03d}", None) for index in range(prefix_count)]
    titles += [(EARLY, None), (LATE, ALIAS)]
    excluded_title = "Zebra Previous Year"
    if alphabet:
        titles += [(excluded_title, None), ("Zulu Neighbor", None)]
    for folder, library, titles in (
        ("owned", OWNED, titles),
        ("other", OUTSIDE, [(DECOY, "Zebra Outside Archive" if alphabet else None)]),
    ):
        for title, sort in titles:
            year = 2024 if title == excluded_title else 2025
            directory = root / "media" / folder / f"{title} ({year})"
            directory.mkdir(parents=True)
            movie = directory / directory.name
            os.link(template, movie.with_suffix(".mp4"))
            alternate = f"<sorttitle>{sort}</sorttitle>" if sort else ""
            movie.with_suffix(".nfo").write_text(f"<movie><title>{title}</title>{alternate}<year>{year}</year></movie>\n")
        administrator.add_library(library, "movies", "/media/" + folder)
    administrator.request("/Library/Refresh", "POST")

    def items(library, offset, limit, **filters):
        args = urlencode({"ParentId": library, "StartIndex": offset, "Limit": limit,
                          "SortBy": "SortName", "SortOrder": "Ascending", "Fields": "SortName", **filters})
        return viewer.request(f"/Users/{viewer_id}/Items?{args}")["Items"]

    def folded(value):
        return "".join(character for character in normalize("NFD", value.casefold()) if not combining(character))

    status = {}
    for _ in range(55):
        views = viewer.request(f"/Users/{viewer_id}/Views")["Items"]
        scoped = {item["Name"]: item["Id"] for item in views if item["Name"] in {OWNED, OUTSIDE}}
        if {OWNED, OUTSIDE}.issubset(scoped):
            first = items(scoped[OWNED], 0, 60)
            if alphabet:
                middle = items(scoped[OWNED], 60, 60)
                tail = items(scoped[OWNED], 120, 60)
                counterpart = items(scoped[OUTSIDE], 0, 60)
                excluded = next((item for item in tail if item["Name"] == excluded_title), None)
                status = {"first": len(first), "middle": len(middle),
                          "tail": [item["Name"] for item in tail], "other": [item["Name"] for item in counterpart]}
                if len(first) == len(middle) == 60 and excluded and len(tail) == 3 and len(counterpart) == 1:
                    visible_tail = items(scoped[OWNED], 120, 60, Years="2025")
                    status["filtered_tail"] = [(item["Name"], item.get("SortName")) for item in visible_tail]
                    if ([item["Name"] for item in visible_tail] == [LATE, "Zulu Neighbor"]
                            and folded(visible_tail[0].get("SortName") or "").startswith("zulu alias")
                            and counterpart[0]["Name"] == DECOY):
                        return dict(OWNED=scoped[OWNED], OTHER=scoped[OUTSIDE], FIRST=first[0]["Id"],
                                    LATE=visible_tail[0]["Id"], EXCLUDED=excluded["Id"], DECOY=counterpart[0]["Id"])
                time.sleep(1)
                continue
            later = items(scoped[OWNED], 60, 60)
            other = items(scoped[OUTSIDE], 0, 60)
            early = next((item for item in first if item["Name"] == EARLY), None)
            status = {"first_page_count": len(first), "early_title": early is not None,
                      "later_titles": [(item["Name"], item.get("SortName")) for item in later],
                      "other_titles": [item["Name"] for item in other]}
            if (len(first) == 60 and early and len(later) == 1 and later[0]["Name"] == LATE
                    and "alias" in folded(later[0].get("SortName") or "") and len(other) == 1 and other[0]["Name"] == DECOY):
                return scoped[OWNED], scoped[OUTSIDE], first[0]["Id"], early["Id"], later[0]["Id"], other[0]["Id"]
        time.sleep(1)
    raise RuntimeError(f"Stock Jellyfin did not expose the expected first, later and other-library pages: {status}")


def arrange_folders(root, administrator, viewer, viewer_id, *, with_ancestors=False):
    template = create_template(root)
    library = root / "media" / "field"
    folders = [
        (FOLDER, [f"A Field Reel {index:03d}" for index in range(61)]),
        (f"{FOLDER}/{NESTED}", ["Inside Clip One", "Inside Clip Two"]),
        (OUTSIDE_FOLDER, ["Other Clip One", "Other Clip Two"]),
    ]
    if with_ancestors:
        folders.extend([
            (f"{FOLDER}/{NESTED}/{FOLDER}", ["Inner Clip", "Spare Inner Clip"]),
            (f"{FOLDER}/{NESTED}/{FOLDER}/Appendix", ["Deep Clip", "Spare Clip"]),
        ])
    for relative, names in folders:
        directory = library / relative
        directory.mkdir(parents=True)
        for name in names:
            os.link(template, directory / (name + ".mp4"))
    administrator.add_library(FOLDER_LIBRARY, "", "/media/field")
    administrator.request("/Library/Refresh", "POST")
    item_path = f"/Users/{viewer_id}/Items?"

    def items(parent, **options):
        params = urlencode({"ParentId": parent, "SortBy": "SortName", "SortOrder": "Ascending",
                            "Recursive": "false", **options})
        return viewer.request(item_path + params)["Items"]

    status = {}
    for _ in range(55):
        views = viewer.request(f"/Users/{viewer_id}/Views")["Items"]
        view = next((item for item in views if item["Name"] == FOLDER_LIBRARY), None)
        if view:
            children = items(view["Id"])
            parents = {item["Name"]: item["Id"] for item in children if item["Type"] == "Folder"}
            status = {"root": [(item["Name"], item["Type"]) for item in children]}
            if {FOLDER, OUTSIDE_FOLDER}.issubset(parents):
                target = parents[FOLDER]
                directories = items(target, IncludeItemTypes=DIRECTORIES)
                first = items(target, ExcludeItemTypes=DIRECTORIES, StartIndex=0, Limit=60)
                later = items(target, ExcludeItemTypes=DIRECTORIES, StartIndex=60, Limit=60)
                plain_first = items(target, StartIndex=0, Limit=60)
                status.update(directories=[item["Name"] for item in directories], first=len(first),
                              later=[item["Name"] for item in later])
                if (len(directories) == 1 and directories[0]["Name"] == NESTED
                        and len(first) == 60 and len(later) == 1 and plain_first[0]["Id"] == first[0]["Id"]):
                    nested = directories[0]["Id"]
                    inside = items(nested, ExcludeItemTypes=DIRECTORIES)
                    status["inside"] = [(item["Name"], item["Type"]) for item in inside]
                    if len(inside) == 2:
                        result = dict(LIBRARY=view["Id"], TARGET=target, NESTED=nested, OTHER=parents[OUTSIDE_FOLDER],
                                      FIRST=first[0]["Id"], LAST=later[0]["Id"], INSIDE=inside[0]["Id"])
                        if not with_ancestors:
                            return result
                        duplicates = items(nested, IncludeItemTypes=DIRECTORIES)
                        status["duplicates"] = [(item["Name"], item["Type"]) for item in duplicates]
                        if len(duplicates) == 1 and duplicates[0]["Name"] == FOLDER and duplicates[0]["Id"] != target:
                            inner = duplicates[0]["Id"]
                            deepest = items(inner, IncludeItemTypes=DIRECTORIES)
                            status["deepest"] = [(item["Name"], item["Type"]) for item in deepest]
                            if len(deepest) == 1 and deepest[0]["Name"] == "Appendix":
                                appendix = deepest[0]["Id"]
                                deep_items = items(appendix, ExcludeItemTypes=DIRECTORIES)
                                status["deepItems"] = [(item["Name"], item["Type"]) for item in deep_items]
                                if len(deep_items) == 2 and deep_items[0]["Name"] == "Deep Clip":
                                    return dict(result, INNER=inner, APPENDIX=appendix, DEEP=deep_items[0]["Id"])
        time.sleep(1)
    raise RuntimeError(f"Stock Jellyfin did not expose the expected direct folder pages: {status}")


def arrange_folder_view(root, administrator, viewer, viewer_id, *, with_movie_peer=False, with_typed_children=False):
    template = create_template(root)
    media_root = root / "media"
    for kind, library, title, folder in (
        ("", "Mixed Archive", "A Mixed Reel", "Zulu Mixed Folder"),
        ("homevideos", "Home Archive", "A Home Reel", "Zulu Home Folder"),
    ):
        key = "home" if kind else "mixed"
        path = media_root / key
        (path / folder).mkdir(parents=True)
        os.link(template, path / (title + ".mp4"))
        for index in (1, 2):
            os.link(template, path / folder / f"Inside {key} {index}.mp4")
        administrator.add_library(library, kind, "/media/" + key)

    def movie_library(storage, name, folder, root_title, nested_titles):
        for title in (root_title, *nested_titles):
            parent = media_root / storage
            if title != root_title:
                parent /= folder
            directory = parent / (title + " (2025)")
            directory.mkdir(parents=True)
            filename = directory / directory.name
            os.link(template, filename.with_suffix(".mp4"))
            filename.with_suffix(".nfo").write_text(f"<movie><title>{title}</title><year>2025</year></movie>\n")
        administrator.add_library(name, "movies", "/media/" + storage)

    movie_library("movies", "Movie Archive", "Zulu Workprints", "A Root Matinee", ("A Film Study", "B Film Study"))
    if with_movie_peer:
        movie_library("movies-peer", "Peer Movie Archive", "Zulu Peer Workprints", "A Peer Matinee",
                      ("A Peer Study", "B Peer Study"))
    administrator.request("/Library/Refresh", "POST")

    def items(parent, **options):
        query = urlencode({"ParentId": parent, "SortBy": "SortName", "SortOrder": "Ascending", **options})
        return viewer.request(f"/Users/{viewer_id}/Items?" + query)["Items"]

    cases = [
        ("MIXED", "Mixed Archive", "A Mixed Reel", "Zulu Mixed Folder"),
        ("HOME", "Home Archive", "A Home Reel", "Zulu Home Folder"),
        ("MOVIE", "Movie Archive", "A Film Study", "Zulu Workprints"),
    ]
    if with_movie_peer:
        cases.append(("PEER_MOVIE", "Peer Movie Archive", "A Peer Study", "Zulu Peer Workprints"))
    status = {}
    for _ in range(55):
        views = {item["Name"]: item for item in viewer.request(f"/Users/{viewer_id}/Views")["Items"]}
        ids = {}
        for key, library, title, folder in cases:
            if library not in views:
                continue
            parent = views[library]["Id"]
            options = {"IncludeItemTypes": "Movie", "ExcludeItemTypes": "BoxSet"} if key.endswith("MOVIE") else {
                "ExcludeItemTypes": DIRECTORIES,
            }
            dirs = items(parent, Recursive="false", IncludeItemTypes=DIRECTORIES)
            flat = items(parent, Recursive="true", **options)
            status[key] = ([entry["Name"] for entry in dirs], [(entry["Name"], entry["Type"]) for entry in flat])
            picked_folder = next((entry for entry in dirs if entry["Name"] == folder), None)
            picked_title = next((entry for entry in flat if entry["Name"] == title), None)
            if picked_folder and picked_title and len(flat) == 3:
                ids.update({key + "_LIBRARY": parent, key + "_FOLDER": picked_folder["Id"], key + "_TITLE": picked_title["Id"]})
            if with_movie_peer and key == "MOVIE":
                root_movie = next((entry for entry in flat if entry["Name"] == "A Root Matinee"), None)
                if root_movie:
                    ids["MOVIE_ROOT_TITLE"] = root_movie["Id"]
            if with_typed_children and key in ("MIXED", "HOME") and picked_folder:
                first_child_name = f"Inside {key.lower()} 1"
                inside = next((entry for entry in flat if entry["Name"] == first_child_name), None)
                direct = items(picked_folder["Id"], Recursive="false", ExcludeItemTypes=DIRECTORIES)
                if inside and any(entry["Id"] == inside["Id"] for entry in direct):
                    ids[key + "_NESTED_TITLE"] = inside["Id"]
        if len(ids) == len(cases) * 3 + int(with_movie_peer) + 2 * int(with_typed_children):
            return ids
        time.sleep(1)
    raise RuntimeError(f"Stock Jellyfin did not expose the expected Folder View roots: {status}")


def arrange_clear_filters(root, administrator, viewer, viewer_id):
    template = create_template(root)
    captions = root / "caption.srt"
    captions.write_text("1\n00:00:00,100 --> 00:00:02,000\nFixture caption\n")
    subtitled = root / "subtitled.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(template), "-i", str(captions),
        "-map", "0:v", "-map", "1:s", "-c:v", "copy", "-c:s", "mov_text",
        "-metadata:s:s:0", "language=eng", str(subtitled),
    ], check=True)
    watched = "Watched Matinee"
    tagged = "Tagged Matinee"
    plain = "Plain Matinee"
    selected_tag = "imax"
    libraries = {
        "selected": ("Filter Archive", [(watched, "vault", subtitled), (tagged, selected_tag, subtitled), (plain, "vault", template)]),
        "outside": ("Other Filter Archive", [("Other Matinee", selected_tag, subtitled)]),
    }
    for location, (library, records) in libraries.items():
        for title, tag, media in records:
            directory = root / "media" / location / (title + " (2025)")
            directory.mkdir(parents=True)
            filename = directory / directory.name
            os.link(media, filename.with_suffix(".mp4"))
            filename.with_suffix(".nfo").write_text(f"<movie><title>{title}</title><tag>{tag}</tag><year>2025</year></movie>\n")
        administrator.add_library(library, "movies", "/media/" + location)
    administrator.request("/Library/Refresh", "POST")

    def items(parent, **values):
        query = urlencode({"ParentId": parent, "Recursive": "true", "IncludeItemTypes": "Movie",
                           "ExcludeItemTypes": "BoxSet", "CollapseBoxSetItems": "false", **values})
        return viewer.request(f"/Users/{viewer_id}/Items?" + query)["Items"]

    status = {}
    marked = False
    for _ in range(55):
        views = {item["Name"]: item["Id"] for item in viewer.request(f"/Users/{viewer_id}/Views")["Items"]}
        if all(name in views for name, _ in libraries.values()):
            selected = views["Filter Archive"]
            titles = {item["Name"]: item["Id"] for item in items(selected)}
            status = {"titles": sorted(titles)}
            if {watched, tagged, plain}.issubset(titles):
                if not marked:
                    viewer.request("/UserPlayedItems/" + titles[watched], "POST")
                    marked = True
                facet_params = urlencode({"UserId": viewer_id, "ParentId": selected, "IncludeItemTypes": "Movie"})
                tags = viewer.request("/Items/Filters?" + facet_params).get("Tags") or []
                played_with_subtitles = items(selected, Filters="IsPlayed", HasSubtitles="true")
                empty = items(selected, Filters="IsPlayed", HasSubtitles="true", Tags=selected_tag)
                status.update(tags=tags, matched=[item["Name"] for item in played_with_subtitles], empty=not empty)
                if selected_tag in tags and status["matched"] == [watched] and not empty:
                    return dict(SELECTED=selected, OUTSIDE=views["Other Filter Archive"], WATCHED=titles[watched],
                                TAGGED=titles[tagged], PLAIN=titles[plain], TAG=selected_tag)
        time.sleep(1)
    raise RuntimeError(f"Stock Jellyfin did not expose the three independently working filters: {status}")


def arrange_tv_clear_filters(root, administrator, viewer, viewer_id):
    template = create_template(root)
    selected_name, outside_name = "Filter Archive", "Other Filter Archive"
    first, tagged, last, decoy = "Amber Vault", "Larch IMAX", "Zinnia Archive", "Outside Matinee"
    tag = "imax"
    for folder, library, records in (
        ("selected", selected_name, [(first, "vault", 2024), (tagged, tag, 2025), (last, "vault", 2025)]),
        ("outside", outside_name, [(decoy, tag, 2024)]),
    ):
        for name, movie_tag, year in records:
            entry = root / "media" / folder / f"{name} ({year})"
            entry.mkdir(parents=True)
            os.link(template, entry / f"{entry.name}.mp4")
            (entry / f"{entry.name}.nfo").write_text(
                f"<movie><title>{name}</title><tag>{movie_tag}</tag><year>{year}</year></movie>\n"
            )
        administrator.add_library(library, "movies", "/media/" + folder)
    administrator.request("/Library/Refresh", "POST")

    def items(library, **filters):
        query = urlencode({"ParentId": library, "SortBy": "SortName", "SortOrder": "Ascending", **filters})
        return viewer.request(f"/Users/{viewer_id}/Items?{query}")["Items"]

    for _ in range(55):
        views = {item["Name"]: item["Id"] for item in viewer.request(f"/Users/{viewer_id}/Views")["Items"]}
        if selected_name in views and outside_name in views:
            selected, outside = views[selected_name], views[outside_name]
            titles = {item["Name"]: item["Id"] for item in items(selected)}
            other = items(outside, Years="2024", Tags=tag)
            facets = urlencode({"UserId": viewer_id, "ParentId": selected, "IncludeItemTypes": "Movie"})
            tags = viewer.request("/Items/Filters?" + facets).get("Tags") or []
            if ({first, tagged, last} == titles.keys() and tag in tags and
                    [item["Name"] for item in items(selected, Years="2024")] == [first] and
                    not items(selected, Years="2024", Tags=tag) and
                    [item["Name"] for item in other] == [decoy]):
                return dict(SELECTED=selected, OUTSIDE=outside, FIRST=titles[first],
                            TAGGED=titles[tagged], LAST=titles[last], DECOY=other[0]["Id"], TAG=tag)
        time.sleep(1)
    raise RuntimeError("Stock Jellyfin did not expose the scoped Year and Tags combination.")


def arrange_tv_facet_search(root, administrator, viewer, viewer_id):
    template = create_template(root)
    tag, genre = "Cinéma Archive", "Mystère Branch"
    records = {
        "FIRST": ("Amber Vault", 2024, [tag], [genre]),
        "NEIGHBOR": ("Birch Vault", 2024, [tag], ["Known Drama"]),
        "INDEPENDENT": ("Cedar Vault", 2024, ["Ordinary Archive"], [genre]),
        "TAGGED": ("Larch IMAX", 2025, [tag], [genre]),
        "LAST": ("Zinnia Archive", 2025, [f"Collection {i:02d}" for i in range(12)],
                 [f"Drama Group {i:02d}" for i in range(12)]),
    }
    outside_name, selected_name = "Other Filter Archive", "Filter Archive"
    decoy = ("Outside Matinee", 2024, ["Cinéma Outside"], ["Mystère Outside"])
    for library, location, movies in ((selected_name, "selected", records.values()), (outside_name, "outside", [decoy])):
        for name, year, tags, genres in movies:
            entry = root / "media" / location / f"{name} ({year})"
            entry.mkdir(parents=True)
            os.link(template, entry / f"{entry.name}.mp4")
            xml = "".join(f"<tag>{value}</tag>" for value in tags)
            xml += "".join(f"<genre>{value}</genre>" for value in genres)
            (entry / f"{entry.name}.nfo").write_text(f"<movie><title>{name}</title>{xml}<year>{year}</year></movie>\n")
        administrator.add_library(library, "movies", "/media/" + location)
    administrator.request("/Library/Refresh", "POST")
    status = {}

    def names(library, **filters):
        query = urlencode(dict(ParentId=library, Recursive="true", IncludeItemTypes="Movie", **filters))
        return {row["Name"]: row["Id"] for row in viewer.request(f"/Users/{viewer_id}/Items?{query}")["Items"]}

    for _ in range(50):
        views = {item["Name"]: item["Id"] for item in viewer.request(f"/Users/{viewer_id}/Views")["Items"]}
        if selected_name in views and outside_name in views:
            selected, outside = views[selected_name], views[outside_name]
            titles, decoys = names(selected), names(outside)
            query = urlencode(dict(UserId=viewer_id, ParentId=selected, IncludeItemTypes="Movie"))
            facets = viewer.request("/Items/Filters?" + query)
            tags, genres = facets.get("Tags") or [], facets.get("Genres") or []
            status = dict(tags=len(tags), genres=len(genres), titles=sorted(titles))
            if ({record[0] for record in records.values()} == titles.keys() and decoy[0] in decoys
                    and len(tags) >= 10 and len(genres) >= 10 and tag in tags and genre in genres
                    and decoy[2][0] not in tags and decoy[3][0] not in genres):
                with_tag = names(selected, Years="2024", Tags=tag)
                combined = names(selected, Years="2024", Tags=tag, Genres=genre)
                if set(with_tag) == {records["FIRST"][0], records["NEIGHBOR"][0]} and set(combined) == {records["FIRST"][0]}:
                    return dict(SELECTED=selected, OUTSIDE=outside, DECOY=decoys[decoy[0]], TAG=tag, GENRE=genre,
                                **{key: titles[record[0]] for key, record in records.items()})
        time.sleep(1)
    raise RuntimeError(f"Stock Jellyfin did not expose the exact long scoped facets: {status}")


PLAYLIST_CHAPTER_TICKS = 640_000_000


def create_playback_template(root, *, chapters=False):
    template = root / "playback-template.mp4"
    picture = "testsrc2=s=320x180:r=24:d=100" if chapters else "color=c=navy:s=320x180:r=24:d=60"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
        picture, "-f", "lavfi", "-i",
        "anullsrc=channel_layout=stereo:sample_rate=48000", "-shortest", "-c:v", "libx264",
        "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart", str(template),
    ], check=True)
    return template


def arrange_library_card_play(root, administrator, viewer, viewer_id, chapter_title_key=None, *, search_person=False):
    chapters = chapter_title_key is not None
    template = create_playback_template(root, chapters=chapters)
    chapter_movie = None
    if chapters:
        chapter_ms = PLAYLIST_CHAPTER_TICKS // 10_000
        metadata = root / "playback-chapters.txt"
        metadata.write_text(
            f";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND={chapter_ms}\ntitle=Opening\n"
            f"[CHAPTER]\nTIMEBASE=1/1000\nSTART={chapter_ms}\nEND=100000\ntitle=Last Chapter\n")
        chapter_movie = root / "playback-chapter-template.mp4"
        subprocess.run([
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(template), "-i", str(metadata),
            "-map", "0", "-map_chapters", "1", "-c", "copy", "-movflags", "+faststart", str(chapter_movie),
        ], check=True)
    resume_title, play_title, outside_title = "Amber Matinee", "Amber Preview", "Amber Outside"
    search_actor = "Amber Performer"
    chapter_title = {"resume": resume_title, "preview": play_title, "finale": outside_title}.get(chapter_title_key)
    for key, library, titles in (
        ("playback", "Playback Archive", (resume_title, play_title)),
        ("outside", "Outside Playback Archive", (outside_title,)),
    ):
        for title in titles:
            path = root / "media" / key / f"{title} (2025)"
            path.mkdir(parents=True)
            os.link(chapter_movie if title == chapter_title and chapter_movie else template, path / f"{path.name}.mp4")
            cast = (f"<actor><name>{search_actor}</name><role>Projectionist</role></actor>"
                    if search_person and title == play_title else "")
            (path / f"{path.name}.nfo").write_text(
                f"<movie><title>{title}</title><year>2025</year>{cast}</movie>\n"
            )
        administrator.add_library(library, "movies", "/media/" + key)
    administrator.request("/Library/Refresh", "POST")

    def films(library):
        query = urlencode({"ParentId": library, "Recursive": "true", "IncludeItemTypes": "Movie"})
        return {item["Name"]: item["Id"] for item in viewer.request(f"/Users/{viewer_id}/Items?{query}")["Items"]}

    for _ in range(55):
        views = {item["Name"]: item["Id"] for item in viewer.request(f"/Users/{viewer_id}/Views")["Items"]}
        owned = views.get("Playback Archive")
        other = views.get("Outside Playback Archive")
        if owned and other:
            movies, outside = films(owned), films(other)
            if movies.keys() == {resume_title, play_title} and outside.keys() == {outside_title}:
                resume, play = [viewer.request(f"/Users/{viewer_id}/Items/{movies[name]}?Fields=MediaSources,Chapters")
                                for name in (resume_title, play_title)]
                if resume.get("MediaSources") and play.get("MediaSources"):
                    chapter_item = {resume_title: resume, play_title: play}.get(chapter_title)
                    if chapter_title == outside_title:
                        chapter_item = viewer.request(f"/Users/{viewer_id}/Items/{outside[outside_title]}?Fields=MediaSources,Chapters")
                    if chapter_item and [row["StartPositionTicks"] for row in chapter_item.get("Chapters", [])] != [0, PLAYLIST_CHAPTER_TICKS]:
                        time.sleep(1)
                        continue
                    cast_fields = {}
                    if search_person:
                        people = viewer.request("/Persons?" + urlencode({"UserId": viewer_id, "SearchTerm": "Amber"}))["Items"]
                        match = next((person["Id"] for person in people if person["Name"] == search_actor), None)
                        if match is None:
                            time.sleep(1)
                            continue
                        cast_fields["SEARCH_PERSON"] = match
                    bookmark = f"/UserItems/{resume['Id']}/UserData"
                    viewer.request(bookmark, "POST", {"PlaybackPositionTicks": 180_000_000})
                    stored = viewer.request(bookmark)["PlaybackPositionTicks"]
                    if stored != 180_000_000:
                        raise RuntimeError("Stock Jellyfin did not persist the ordinary viewer's exact bookmark.")
                    return dict(OWNED=owned, OTHER=other, RESUME=resume["Id"], FRESH=play["Id"],
                                RESUME_SOURCE=resume["MediaSources"][0]["Id"], FRESH_SOURCE=play["MediaSources"][0]["Id"],
                                DECOY=outside[outside_title], **cast_fields)
        time.sleep(1)
    raise RuntimeError("Stock Jellyfin did not expose both selectable movies and their ordinary viewer sources.")


def arrange_grouped_movies(root, address, administrator, viewer, viewer_id, *,
                           parental_ratings, metadata_groups, stable_favorite_focus=False, filter_genre=False):
    template = create_playback_template(root)
    grouping_name = "Metadata" if metadata_groups else "Rating" if parental_ratings else "Decade"
    library_name = f"{grouping_name} Archive"
    outside_name = "Other " + library_name
    folder_name = "Decade Workprints"
    newest, unknown = "A New Tide", "B Uncatalogued Night"
    if metadata_groups:
        newest = "AA New Tide"
    older, resume, decoy = "Y Decade Evening", "Z Decade Matinee", "Z Outside Matinee"
    fillers = [(f"C Archive Entry {index:02}", 2004) for index in range(58)]
    years = dict([(newest, 2018), (unknown, None), *fillers, (older, 1999), (resume, 1994)])
    ratings = dict.fromkeys(years, "PG-13")
    ratings.update({newest: "G", older: "R", resume: "R", unknown: None, fillers[1][0]: "NC-17"})
    genres = dict.fromkeys(years, ("Action",))
    genres.update({newest: ("Action", "Comedy"), older: ("Comedy",), resume: ("Comedy",),
                   unknown: (), decoy: ("Western",)})
    if stable_favorite_focus:
        genres[fillers[0][0]] = ("Biography",)
    if filter_genre:
        for name in genres:
            if name != unknown:
                genres[name] += (GROUPING_GENRE,)
    studios = dict.fromkeys(years, ("A24",))
    studios.update({newest: ("A24", "Warner Bros."), older: ("Warner Bros.",), resume: ("Warner Bros.",),
                    unknown: (), decoy: ("Outside Studio",)})

    def movie(parent, name, year):
        dirname = name if year is None else f"{name} ({year})"
        folder = parent / dirname
        folder.mkdir(parents=True)
        title = folder / dirname
        os.link(template, title.with_suffix(".mp4"))
        year_tag = "" if year is None else f"<year>{year}</year>"
        rating = ratings.get(name) if parental_ratings else None
        rating_tag = f"<mpaa>{rating}</mpaa>" if rating else ""
        labels = ""
        if metadata_groups:
            labels = "".join(f"<genre>{genre}</genre>" for genre in genres[name])
            labels += "".join(f"<studio>{studio}</studio>" for studio in studios[name])
        plot = "<plot>The exact bookmarked later-page movie.</plot>" if name == resume else ""
        title.with_suffix(".nfo").write_text(f"<movie><title>{name}</title>{year_tag}{rating_tag}{labels}{plot}</movie>\n")

    owned_root = root / "media" / "decade"
    for name, year in years.items():
        movie(owned_root / folder_name if name in {older, resume} else owned_root, name, year)
    movie(root / "media" / "outside", decoy, 1994)
    administrator.add_library(library_name, "movies", "/media/decade")
    administrator.add_library(outside_name, "movies", "/media/outside")
    administrator.request("/Library/Refresh", "POST")
    peer_name = f"Grouped Library Peer {secrets.token_hex(4)}"
    peer_password = secrets.token_urlsafe(18)
    administrator.request("/Users/New", "POST", {"Name": peer_name, "Password": peer_password})
    peer = DVR["Jellyfin"](address)
    peer.authorization = peer.authorization.replace('DeviceId="moonfin-fixture"', 'DeviceId="moonfin-decade-stock-peer"')
    login = peer.request("/Users/AuthenticateByName", "POST", {"Username": peer_name, "Pw": peer_password})
    peer_id = login["User"]["Id"]
    assert not login["User"]["Policy"]["IsAdministrator"] and peer_id != viewer_id
    peer.authorization += ', Token="' + login["AccessToken"] + '"'

    def films(client, user, parent, **options):
        query = urlencode({"ParentId": parent, "SortBy": "SortName", "SortOrder": "Ascending", **options})
        return client.request(f"/Users/{user}/Items?{query}")["Items"]

    observed = {}
    for _ in range(55):
        views = {item["Name"]: item["Id"] for item in viewer.request(f"/Users/{viewer_id}/Views")["Items"]}
        owned, other = views.get(library_name), views.get(outside_name)
        if owned and other:
            fields = {"Fields": "Genres,Studios"} if metadata_groups else {}
            movies = films(viewer, viewer_id, owned, Recursive="true", IncludeItemTypes="Movie", Limit=65, **fields)
            outside = films(viewer, viewer_id, other, Recursive="true", IncludeItemTypes="Movie")
            directories = films(viewer, viewer_id, owned, Recursive="false", IncludeItemTypes=DIRECTORIES)
            folder = next((item["Id"] for item in directories if item["Name"] == folder_name), None)
            observed = {item["Name"]: item.get("ProductionYear") for item in movies}
            observed_ratings = {item["Name"]: item.get("OfficialRating") for item in movies}
            metadata_matches = True
            if metadata_groups:
                observed_genres = {item["Name"]: set(item.get("Genres") or []) for item in movies}
                observed_studios = {item["Name"]: {studio["Name"] for studio in (item.get("Studios") or [])} for item in movies}
                metadata_matches = (observed_genres == {name: set(genres[name]) for name in years}
                                    and observed_studios == {name: set(studios[name]) for name in years})
            if (observed == years and len(outside) == 1 and folder and
                    (not parental_ratings or observed_ratings == ratings) and metadata_matches):
                ids = {item["Name"]: item["Id"] for item in movies}
                if metadata_groups:
                    assert movies[0]["Name"] == newest, "The repeated Movie must be the lead focusable card."
                assert [item["Name"] for item in movies[60:]] == [older, resume]
                assert [item["Id"] for item in films(viewer, viewer_id, owned, Recursive="true", IncludeItemTypes="Movie", Years=1994)] == [ids[resume]]
                assert [item["Id"] for item in films(peer, peer_id, owned, Recursive="true", IncludeItemTypes="Movie", Limit=65)] == list(ids.values())
                selected = viewer.request(f"/Users/{viewer_id}/Items/{ids[resume]}?Fields=MediaSources")
                if not selected.get("MediaSources"):
                    time.sleep(1)
                    continue
                target = f"/UserItems/{ids[resume]}/UserData"
                viewer.request(target, "POST", {"PlaybackPositionTicks": 180_000_000})
                peer.request(target, "POST", {"PlaybackPositionTicks": 140_000_000})

                def snapshot():
                    own = viewer.request(target)
                    peer_title = peer.request(target)
                    other_title = viewer.request(f"/UserItems/{outside[0]['Id']}/UserData")
                    return {"ownerBookmark": own["PlaybackPositionTicks"], "ownerWatched": own["Played"],
                            "peerBookmark": peer_title["PlaybackPositionTicks"], "peerWatched": peer_title["Played"],
                            "outsideBookmark": other_title["PlaybackPositionTicks"], "outsideWatched": other_title["Played"]}

                initial = snapshot()
                assert initial == {"ownerBookmark": 180_000_000, "ownerWatched": False, "peerBookmark": 140_000_000,
                                   "peerWatched": False, "outsideBookmark": 0, "outsideWatched": False}
                return dict(OWNED=owned, OTHER=other, DECOY=outside[0]["Id"], RESUME=ids[resume], FOLDER=folder,
                            RESUME_SOURCE=selected["MediaSources"][0]["Id"], NEWEST=ids[newest], UNKNOWN=ids[unknown],
                            MIDDLE=ids[fillers[0][0]], OLDER=ids[older], ADULT_RATING=ids[fillers[1][0]], DECADE_PEER_NAME=peer_name,
                            DECADE_PEER_PASSWORD=peer_password, DECADE_PEER_ID=peer_id), initial, snapshot
        time.sleep(1)
    raise RuntimeError(f"Stock Jellyfin did not index the expected Movie grouping metadata and folder: {observed}")


def arrange_grouped_series(root, administrator, viewer, viewer_id, *, filter_genre=False):
    newest, unknown = "AA Group Series", "B Uncatalogued Series"
    fillers = [f"C Group Series {index:02d}" for index in range(58)]
    older, late = "Y Archive Series", "Z Final Series"
    names = [newest, unknown, *fillers, older, late]
    media_root = root / "media" / "group-series"
    metadata = dict.fromkeys(fillers, (2004, "TV-14", ("Action",), ("A24",)))
    metadata.update({
        newest: (2017, "TV-G", ("Action", "Comedy"), ("A24", "Warner Bros.")),
        unknown: (None, None, (), ()),
        older: (1999, "TV-MA", ("Comedy",), ("Warner Bros.",)),
        late: (1994, "TV-MA", ("Comedy",), ("Warner Bros.",)),
    })
    if filter_genre:
        for name in names:
            if name != unknown:
                year, rating, genres, studios = metadata[name]
                metadata[name] = (year, rating, (*genres, GROUPING_GENRE), studios)
    for name in names:
        year, rating, genres, studios = metadata[name]
        show = media_root / (f"{name} ({year})" if year else name)
        season = show / "Season 01"
        season.mkdir(parents=True)
        os.link(root / "playback-template.mp4", season / f"{name} S01E01.mp4")
        labels = f"<year>{year}</year>" if year else ""
        labels += f"<mpaa>{rating}</mpaa>" if rating else ""
        labels += "".join(f"<genre>{genre}</genre>" for genre in genres)
        labels += "".join(f"<studio>{studio}</studio>" for studio in studios)
        (show / "tvshow.nfo").write_text(f"<tvshow><title>{name}</title>{labels}</tvshow>\n")

    administrator.add_library("Series Archive", "tvshows", "/media/group-series")
    administrator.request("/Library/Refresh", "POST")
    for _ in range(55):
        library = next((item for item in viewer.request(f"/Users/{viewer_id}/Views")["Items"] if item["Name"] == "Series Archive"), None)
        if library and library.get("CollectionType") == "tvshows":
            base = {"ParentId": library["Id"], "Recursive": "true", "IncludeItemTypes": "Series",
                    "Fields": "Genres,Studios", "SortBy": "SortName", "SortOrder": "Ascending"}
            pages = [viewer.request(f"/Users/{viewer_id}/Items?" + urlencode(base | {"StartIndex": offset, "Limit": 60}))
                     for offset in (0, 60)]
            first, second = (page["Items"] for page in pages)
            if [item["Name"] for item in first + second] == names:
                indexed = {item["Name"]: (item.get("ProductionYear"), item.get("OfficialRating"),
                           set(item.get("Genres") or []), {studio["Name"] for studio in item.get("Studios") or []})
                           for item in first + second}
                expected = {name: (year, rating, set(genres), set(studios))
                            for name, (year, rating, genres, studios) in metadata.items()}
                if indexed == expected:
                    return dict(SERIES=library["Id"], SERIES_NEWEST=first[0]["Id"], SERIES_UNKNOWN=first[1]["Id"],
                                SERIES_LATE=second[-1]["Id"])
        time.sleep(1)
    raise RuntimeError("Stock Jellyfin did not index the two exact authorized Series grouping pages.")


def exact_grouping_genre(viewer, viewer_id, library_id, item_type, target, excluded, tail):
    scope = {"ParentId": library_id, "Recursive": "true", "IncludeItemTypes": item_type}
    response = viewer.request("/Genres?" + urlencode(scope | {"UserId": viewer_id}))
    genre = next(item["Id"] for item in response["Items"] if item["Name"] == GROUPING_GENRE)
    params = scope | {"GenreIds": genre, "SortBy": "SortName", "SortOrder": "Ascending", "Limit": 60}
    pages = [viewer.request(f"/Users/{viewer_id}/Items?" + urlencode(params | {"StartIndex": offset}))
             for offset in (0, 60)]
    first, last = (page["Items"] for page in pages)
    assert len(first) == 60 and len(last) == 1 and first[0]["Id"] == target and last[0]["Id"] == tail
    assert all(item["Type"] == item_type and item["Id"] != excluded for item in first + last)
    return genre


def ordinary_peer(address, administrator, viewer_id):
    name, password = "Independent Library Viewer", secrets.token_urlsafe(18)
    administrator.request("/Users/New", "POST", {"Name": name, "Password": password})
    peer = DVR["Jellyfin"](address)
    login = peer.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
    if login["User"]["Policy"]["IsAdministrator"] or login["User"]["Id"] == viewer_id:
        raise RuntimeError("The second library-state snapshot requires a distinct ordinary viewer.")
    peer.authorization += ', Token="' + login["AccessToken"] + '"'
    return peer, login["User"]["Id"]


def arrange_library_card_playlists(address, administrator, viewer, viewer_id, movies, *, peer_account=None):
    peer, peer_id = peer_account or ordinary_peer(address, administrator, viewer_id)

    def create(account, user_id, name, first, public=False):
        return account.request("/Playlists", "POST", {
            "Name": name, "Ids": [first], "UserId": user_id, "IsPublic": public, "OpenAccess": public,
        })["Id"]

    selected = create(viewer, viewer_id, "Evening Features", movies["FRESH"])
    second = create(viewer, viewer_id, "Afternoon Features", movies["DECOY"])
    public = create(viewer, viewer_id, "Public Movie Queue", movies["DECOY"], public=True)
    peer_list = create(peer, peer_id, "Private Peer Queue", movies["FRESH"])
    def flags(account, playlist):
        metadata = account.request(f"/Playlists/{playlist}")
        return metadata.get("OpenAccess", metadata.get("IsPublic"))

    for playlist in (selected, second):
        if flags(viewer, playlist) is not False or not isinstance(viewer.request(f"/Playlists/{playlist}/Users"), list):
            raise RuntimeError("Stock Jellyfin did not prove the viewer's private playlist ownership.")
    if flags(viewer, public) is not True or flags(peer, peer_list) is not False:
        raise RuntimeError("Stock Jellyfin did not distinguish the public and private playlists.")
    owner_only = Request(f"{address}/Playlists/{peer_list}/Users", headers={"Authorization": viewer.authorization})
    try:
        with urlopen(owner_only, timeout=15):
            pass
    except HTTPError as error:
        if error.code not in (403, 404):
            raise
    else:
        raise RuntimeError("The active viewer could read the private peer playlist's owner-only users.")

    def playlist_items(account, user_id, playlist_id):
        query = urlencode({"UserId": user_id})
        return [entry["Id"] for entry in account.request(f"/Playlists/{playlist_id}/Items?{query}")["Items"]]

    def readback():
        source = viewer.request(f"/UserItems/{movies['RESUME']}/UserData")
        return dict(selected=playlist_items(viewer, viewer_id, selected),
                    other=playlist_items(viewer, viewer_id, second),
                    public=playlist_items(viewer, viewer_id, public),
                    peer=playlist_items(peer, peer_id, peer_list),
                    watched=source["Played"], favorite=source["IsFavorite"], bookmark=source["PlaybackPositionTicks"])

    initial = readback()
    if initial != dict(selected=[movies["FRESH"]], other=[movies["DECOY"]], public=[movies["DECOY"]],
                       peer=[movies["FRESH"]], watched=False, favorite=False, bookmark=180_000_000):
        raise RuntimeError("Stock playlist entries and the selected movie's initial state did not match the fixture.")
    return dict(PLAYLIST=selected, OTHER_PLAYLIST=second, PUBLIC_PLAYLIST=public, PEER_PLAYLIST=peer_list), initial, readback


def arrange_playlist_row_play(viewer, viewer_id, movies, only_finale=False):
    order = [movies["DECOY"]] if only_finale else [movies["RESUME"], movies["FRESH"], movies["RESUME"], movies["DECOY"]]
    playlist = viewer.request("/Playlists", "POST", {
        "Name": "Row Playback Queue", "Ids": order[:1], "UserId": viewer_id, "IsPublic": False,
    })["Id"]
    for item in order[1:]:
        viewer.request(f"/Playlists/{playlist}/Items?" + urlencode({"Ids": item}), "POST")
    query = urlencode({"UserId": viewer_id, "Fields": "MediaSources"})
    entries = viewer.request(f"/Playlists/{playlist}/Items?{query}")["Items"]
    if [item["Id"] for item in entries] != order:
        raise RuntimeError("Stock Jellyfin did not preserve the playlist occurrences in the expected order.")
    if not only_finale and entries[0]["PlaylistItemId"] != entries[2]["PlaylistItemId"]:
        raise RuntimeError("Stock Jellyfin did not preserve both same-ID playlist occurrences.")
    if not only_finale and entries[0]["UserData"]["PlaybackPositionTicks"] != 180_000_000:
        raise RuntimeError("The exact repeated movie must retain its stock 18-second bookmark before the signed run.")
    finale = viewer.request(f"/Users/{viewer_id}/Items/{movies['DECOY']}?Fields=MediaSources")["MediaSources"][0]["Id"]
    return dict(PLAYBACK_PLAYLIST=playlist, PLAYBACK_FINALE_SOURCE=finale), order


def seed_exact_collections(administrator, viewer, viewer_id, specs):
    scan_path = "/ScheduledTasks/" + next(task["Id"] for task in administrator.request("/ScheduledTasks")
                                          if task["Key"] == "RefreshLibrary")

    def completed_scan(after=None):
        for _ in range(40):
            scan = administrator.request(scan_path)
            result = scan.get("LastExecutionResult") or {}
            if scan["State"] == "Idle" and result.get("Status") == "Completed" and result != after:
                return result
            time.sleep(1)
        raise RuntimeError("Stock Jellyfin did not finish refreshing the controlled libraries.")

    previous_scan = completed_scan()
    collections = {}
    for label, members in specs:
        collection = administrator.request("/Collections?" + urlencode(dict(Name=label, Ids=members[0])), "POST")["Id"]
        collections[label] = (collection, members)
    # The first BoxSet creates the virtual Collections library. Wait until
    # Jellyfin finishes scanning it before adding the exact member links.
    administrator.request("/Library/Refresh", "POST")
    completed_scan(after=previous_scan)

    scope = f"/Users/{viewer_id}/Items?"
    for _ in range(25):
        views = viewer.request(f"/Users/{viewer_id}/Views")["Items"]
        if any(view.get("CollectionType") == "boxsets" for view in views):
            break
        time.sleep(1)
    else:
        raise RuntimeError("The seeded stock Jellyfin Collections library was not available.")

    for name, (collection, members) in collections.items():
        administrator.request(f"/Collections/{collection}/Items?" + urlencode(dict(Ids=",".join(members))), "POST")
        for _ in range(25):
            result = viewer.request(scope + urlencode(dict(ParentId=collection, Recursive="false")))
            if {item["Id"] for item in result["Items"]} == set(members):
                break
            time.sleep(1)
        else:
            raise RuntimeError(f"Stock Jellyfin did not expose the exact members of {name}.")

    return collections


def arrange_library_collections(administrator, viewer, viewer_id, values):
    library_scopes = (
        ("MOVIE", values["OWNED"], "Movie", "AA Movie Collection", [values["NEWEST"], values["MIDDLE"]]),
        ("SERIES", values["SERIES"], "Series", "AA Series Collection", [values["SERIES_NEWEST"], values["SERIES_LATE"]]),
    )
    specs = [(label, members) for _, _, _, label, members in library_scopes]
    specs.append(("Outside Collection", [values["DECOY"]]))
    collections = seed_exact_collections(administrator, viewer, viewer_id, specs)
    scope = f"/Users/{viewer_id}/Items?"
    result = {"OUTSIDE_COLLECTION": collections["Outside Collection"][0]}
    for label, parent, kind, name, members in library_scopes:
        collection = collections[name][0]
        base = dict(ParentId=parent, Recursive="true", SortBy="SortName", SortOrder="Ascending", Limit=60)
        off = viewer.request(scope + urlencode(base | dict(IncludeItemTypes=kind, ExcludeItemTypes="BoxSet",
                                                            CollapseBoxSetItems="false")))
        on = [viewer.request(scope + urlencode(base | dict(IncludeItemTypes=kind + ",BoxSet",
                            CollapseBoxSetItems="true", StartIndex=offset))) for offset in (0, 60)]
        ids = [item["Id"] for page in on for item in page["Items"]]
        assert off["TotalRecordCount"] == 62 and off["Items"][0]["Id"] in members
        assert [len(page["Items"]) for page in on] == [60, 1]
        assert [page["TotalRecordCount"] for page in on] == [61, 61] and len(ids) == len(set(ids))
        assert on[0]["Items"][0]["Id"] == collection
        assert [item["Id"] for page in on for item in page["Items"] if item["Type"] == "BoxSet"] == [collection]
        assert not set(ids).intersection(members)
        result[f"{label}_COLLECTION"] = collection
        result[f"{label}_COLLECTION_TAIL"] = ids[-1]
    return result


def outside_genre_series(root, administrator, viewer, viewer_id):
    name = "Authorized Cross Library Series"
    folder = root / "media" / "outside-series" / name
    season = folder / "Season 01"
    season.mkdir(parents=True)
    os.link(root / "playback-template.mp4", season / (name + " S01E01.mp4"))
    (folder / "tvshow.nfo").write_text(f"<tvshow><title>{name}</title><genre>{GROUPING_GENRE}</genre></tvshow>")
    administrator.add_library("Outside Series Archive", "tvshows", "/media/outside-series")
    administrator.request("/Library/Refresh", "POST")
    for _ in range(45):
        library = next((item for item in viewer.request(f"/Users/{viewer_id}/Views")["Items"]
                        if item["Name"] == "Outside Series Archive"), None)
        if library:
            params = dict(ParentId=library["Id"], Recursive="true", IncludeItemTypes="Series", Fields="Genres")
            response = viewer.request(f"/Users/{viewer_id}/Items?" + urlencode(params))["Items"]
            if len(response) == 1 and GROUPING_GENRE in (response[0].get("Genres") or []):
                return response[0]["Id"]
        time.sleep(1)
    raise RuntimeError("The authorized outside Series did not index with the controlled Genre.")


def arrange_genre_collections(root, administrator, viewer, viewer_id, values, *, includes_cross_library_members=False):
    for index in range(3):
        name = f"X Showcase Extra {index}"
        movie = root / "media" / "decade" / (name + " (2000)")
        movie.mkdir()
        os.link(root / "playback-template.mp4", movie / (movie.name + ".mp4"))
        (movie / (movie.name + ".nfo")).write_text(f"<movie><title>{name}</title><year>2000</year><genre>{GROUPING_GENRE}</genre></movie>")
        series = root / "media" / "group-series" / (name + " (2000)")
        season = series / "Season 01"
        season.mkdir(parents=True)
        os.link(root / "playback-template.mp4", season / (name + " S01E01.mp4"))
        (series / "tvshow.nfo").write_text(f"<tvshow><title>{name}</title><year>2000</year><genre>{GROUPING_GENRE}</genre></tvshow>")
    administrator.request("/Library/Refresh", "POST")
    path = f"/Users/{viewer_id}/Items?"
    specs = [("Outside Collection", [values["DECOY"]])]
    cross_library = {"MOVIE": [], "SERIES": []}
    if includes_cross_library_members:
        cross_library = {"MOVIE": [values["DECOY"]], "SERIES": [outside_genre_series(root, administrator, viewer, viewer_id)]}
    scopes = (("MOVIE", values["OWNED"], "Movie", values["NEWEST"], values["MIDDLE"],
               values["UNKNOWN"], "Y Decade Evening"),
              ("SERIES", values["SERIES"], "Series", values["SERIES_NEWEST"], values["SERIES_LATE"],
               values["SERIES_UNKNOWN"], "Y Archive Series"))
    result = {}
    for label, parent, kind, lead, same, unrelated, mixed_name in scopes:
        scope = dict(ParentId=parent, Recursive="true", IncludeItemTypes=kind, SortBy="SortName", SortOrder="Ascending")
        genres = viewer.request("/Genres?" + urlencode(scope | dict(UserId=viewer_id)))["Items"]
        genre = next(item["Id"] for item in genres if item["Name"] == GROUPING_GENRE)
        params = scope | dict(GenreIds=genre)
        for _ in range(35):
            page = viewer.request(path + urlencode(params))
            if page["TotalRecordCount"] == 64:
                break
            time.sleep(1)
        else:
            raise RuntimeError(f"The exact {kind} Genre did not index its three additional matching titles.")
        matching = {item["Name"]: item["Id"] for item in page["Items"]}
        mixed = matching[mixed_name]
        assert lead in matching.values() and same in matching.values() and unrelated not in matching.values()
        if "COLLECTION_GENRE" in result:
            assert result["COLLECTION_GENRE"] == genre
        result.update(COLLECTION_GENRE=genre)
        result[f"{label}_MIXED_MEMBER"] = mixed
        result[f"{label}_NONMATCHING_MEMBER"] = unrelated
        outside = cross_library[label]
        if outside:
            result[f"{label}_OUTSIDE_MEMBER"], = outside
        specs.extend([(f"AA {kind} Genre Collection", [lead, same]),
                      (f"AB {kind} Mixed Genre Collection", [mixed, unrelated, *outside]),
                      (f"AC {kind} Wrong Genre Collection", [unrelated])])
    boxes = seed_exact_collections(administrator, viewer, viewer_id, specs)
    result["OUTSIDE_COLLECTION"] = boxes["Outside Collection"][0]
    for label, parent, kind, _, _, _, _ in scopes:
        genuine = boxes[f"AA {kind} Genre Collection"][0]
        mixed = boxes[f"AB {kind} Mixed Genre Collection"][0]
        wrong = boxes[f"AC {kind} Wrong Genre Collection"][0]
        result.update({f"{label}_COLLECTION": genuine, f"{label}_MIXED_COLLECTION": mixed,
                       f"{label}_WRONG_COLLECTION": wrong})
        params = dict(ParentId=parent, GenreIds=result["COLLECTION_GENRE"], Recursive="true", IncludeItemTypes=kind + ",BoxSet",
                      CollapseBoxSetItems="true", SortBy="SortName", SortOrder="Ascending", Limit=60)
        pages = [viewer.request(path + urlencode(params | dict(StartIndex=offset))) for offset in (0, 60)]
        assert [len(page["Items"]) for page in pages] == [60, 3]
        assert [page["TotalRecordCount"] for page in pages] == [63, 63]
        rows = [item for page in pages for item in page["Items"]]
        assert len({item["Id"] for item in rows}) == 63 and [item["Id"] for item in rows if item["Type"] == "BoxSet"] == [genuine, mixed]
        assert not set(cross_library[label]).intersection(item["Id"] for item in rows)
        result[f"{label}_COLLECTION_TAIL"] = rows[-1]["Id"]
    return result


def arrange_movie_genre_queue(root, administrator, viewer, viewer_id, values):
    genre = exact_grouping_genre(viewer, viewer_id, values["OWNED"], "Movie", values["NEWEST"], values["UNKNOWN"], values["RESUME"])
    path = f"/Users/{viewer_id}/Items?"
    scope = dict(GenreIds=genre, IncludeItemTypes="Movie", SortBy="SortName", SortOrder="Ascending")
    own = viewer.request(path + urlencode(scope | dict(ParentId=values["OWNED"], Recursive="true")))["Items"]
    assert len(own) == 61

    name = "ZA Restricted Same Genre Film"
    folder = root / "media" / "hidden-movie" / (name + " (2001)")
    folder.mkdir(parents=True)
    os.link(root / "playback-template.mp4", folder / (folder.name + ".mp4"))
    (folder / (folder.name + ".nfo")).write_text(f"<movie><title>{name}</title><year>2001</year><genre>{GROUPING_GENRE}</genre></movie>")
    administrator.add_library("Hidden Genre Archive", "movies", "/media/hidden-movie")
    administrator.request("/Library/Refresh", "POST")
    for _ in range(45):
        library = next((item for item in viewer.request(f"/Users/{viewer_id}/Views")["Items"]
                        if item["Name"] == "Hidden Genre Archive"), None)
        if library:
            hidden = viewer.request(path + urlencode(scope | dict(ParentId=library["Id"], Recursive="true")))["Items"]
            if len(hidden) == 1:
                break
        time.sleep(1)
    else:
        raise RuntimeError("The restricted outside matching Movie did not index in the disposable fixture.")
    hidden_id = hidden[0]["Id"]
    expected = {item["Id"] for item in own} | {values["DECOY"]}
    name = "AA Exact Scoped Movie Queue"
    visible_ids = [item["Id"] for item in own] + [values["DECOY"]]
    boxes = seed_exact_collections(administrator, viewer, viewer_id,
                                  [(name, visible_ids + [values["UNKNOWN"], hidden_id])])
    collection = boxes[name][0]
    details = f"/Users/{viewer_id}/Items/{values['NEWEST']}"
    viewer.request(f"/UserItems/{values['NEWEST']}/UserData", "POST", {"PlaybackPositionTicks": 180_000_000})
    assert viewer.request(details)["UserData"]["PlaybackPositionTicks"] == 180_000_000
    policy = administrator.request(f"/Users/{viewer_id}")["Policy"]
    policy.update(EnableAllFolders=False, EnabledFolders=[values["OWNED"], values["OTHER"]])
    administrator.request(f"/Users/{viewer_id}/Policy", "POST", policy)
    try:
        viewer.request(path + urlencode(scope | dict(ParentId=library["Id"], Recursive="true")))
    except RuntimeError as error:
        if not str(error).endswith('returned HTTP 401'):
            raise
    else:
        raise RuntimeError("The exact Movie fixture viewer unexpectedly has access to the hidden parent.")

    member_query = scope | dict(ParentId=collection, Recursive="false", Fields="Overview,Genres,SortName,UserData,MediaSources",
                                EnableTotalRecordCount="true")
    members = viewer.request(path + urlencode(member_query))
    ids = [item["Id"] for item in members["Items"]]
    assert members["TotalRecordCount"] == len(ids) == len(expected) == 62 and set(ids) == expected and ids[0] == values["NEWEST"]
    sources = {item["Id"]: item["MediaSources"][0]["Id"] for item in members["Items"]}
    assert all(sources.values())
    assert members["Items"][0]["UserData"]["PlaybackPositionTicks"] == 180_000_000
    return dict(COLLECTION_GENRE=genre, MOVIE_COLLECTION=collection,
                PLAY_QUEUE_AUTHORIZED=values["DECOY"], PLAY_QUEUE_HIDDEN=hidden_id), ids, sources


def write_movie_genre_queue_edl(root, viewer, ids, sources):
    for film in (root / "media").rglob("*.mp4"):
        edits = film.parent / "edl"
        edits.mkdir(exist_ok=True)
        (edits / (film.stem + ".edl")).write_text(MOVIE_GENRE_QUEUE_EDL)
    for title in (ids[0], ids[-1]):
        export = viewer.request(f"/Plugins/Edl/ByItem/{title}?" + urlencode(dict(mediaSourceId=sources[title])))
        assert export.decode().splitlines() == MOVIE_GENRE_QUEUE_EDL.splitlines()


class LibraryRelay(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        length = headers.get("Content-Length", str(len(body))) if self.command == "HEAD" and headers else str(len(body))
        self.send_header("Content-Length", length)
        self.send_header("Cache-Control", "no-store")
        if headers:
            for name in ("Accept-Ranges", "Content-Range"):
                if name in headers:
                    self.send_header(name, headers[name])
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def exchange(self):
        route = urlsplit(self.path)
        server = self.server
        if route.path in {"/fixture/state", "/fixture/release"}:
            action = route.path.rsplit("/", 1)[-1]
            if (self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key
                    or self.command != ("GET" if action == "state" else "POST")):
                return self.reply(404)
            with server.lock:
                if action == "release":
                    server.released.set()
                body = json.dumps(server.receipt).encode()
            return self.reply(200, body)

        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
        rejection = self.catalog_rejection(route.path, query)
        if rejection is not None:
            return self.reply(rejection)

        headers = {name: value for name, value in self.headers.items()
                   if name.lower() not in {"connection", "host", "accept-encoding", "x-moonfin-fixture-key"}}
        length = int(self.headers.get("Content-Length", "0"))
        connection = HTTPConnection(server.upstream.hostname, server.upstream.port, timeout=20)
        try:
            request_body = self.rfile.read(length) if length else None
            rejection = self.request_rejection(route.path, query, request_body)
            if rejection is not None:
                return self.reply(rejection)
            connection.request(self.command, self.path, request_body, headers)
            response = connection.getresponse()
            body = response.read()
            self.observe_response(route.path, query, request_body, response.status)
            if response.status == 200 and route.path == "/Users/AuthenticateByName":
                sign_in = json.loads(body)
                if sign_in["User"]["Id"] == server.viewer_id and not sign_in["User"]["Policy"]["IsAdministrator"]:
                    with server.lock:
                        server.tokens.add(sign_in["AccessToken"])
            try:
                return self.reply(response.status, body, response.getheader("Content-Type", "application/octet-stream"),
                                  response.headers)
            except (BrokenPipeError, ConnectionResetError):
                return
        finally:
            connection.close()

    def observe_response(self, path, query, body, status):
        pass

    def request_rejection(self, path, query, body):
        return None

    def is_viewer(self, path):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return path == f"/Users/{self.server.viewer_id}/Items" and token and token[1] in self.server.tokens

    def catalog_rejection(self, path, query):
        server = self.server
        browse = path.endswith("/Items") and query.get("parentid") in {server.owned, server.other}
        global_search = "searchterm" in query and not browse
        if browse or global_search:
            with server.lock:
                if not self.is_viewer(path):
                    server.receipt["wrongViewer"] += 1
                    return 403
                if "searchterm" in query:
                    server.receipt["serverSearches"] += 1
                if query.get("parentid") == server.other:
                    server.receipt["outsidePages"] += 1
                else:
                    page = dict(offset=int(query.get("startindex", "0")), limit=int(query.get("limit", "0")),
                                sort=query.get("sortby", ""), direction=query.get("sortorder", ""))
                    server.receipt["pages"].append(page)
                    if page["offset"] == 60 and not server.released.is_set():
                        server.receipt["heldPages"] += 1
                        wait = True
                    else:
                        wait = False
            if query.get("parentid") == server.owned and wait and not server.released.wait(timeout=24):
                return 504
        return None

    do_GET = exchange
    do_POST = exchange
    do_HEAD = exchange


class TVLibraryCardPlaybackRelay(LibraryRelay):
    def observe_response(self, path, query, body, status):
        parts = path.strip("/").split("/")
        event = {
            "/Sessions/Playing": "start",
            "/Sessions/Playing/Progress": "progress",
            "/Sessions/Playing/Stopped": "stop",
        }.get(path)
        if event is not None:
            payload = json.loads(body)
            item = payload["ItemId"]
        elif len(parts) == 3 and parts[0] == "Items" and parts[2] == "PlaybackInfo":
            event, item, payload = "negotiate", parts[1], {}
        elif len(parts) >= 3 and parts[0].lower() == "videos" and self.command == "GET":
            event, item, payload = "stream", parts[1], {}
        else:
            return
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        token_value = token[1] if token else query.get("api_key")
        with self.server.lock:
            self.server.receipt["transport"].append({
                "event": event, "item": item, "authorized": token_value in self.server.tokens, "status": status,
                "position": payload.get("PositionTicks"), "source": payload.get("MediaSourceId"),
                "session": payload.get("PlaySessionId"), "paused": payload.get("IsPaused"),
                "method": payload.get("PlayMethod"),
            })


class SearchMoviePlaybackRelay(TVLibraryCardPlaybackRelay):
    def catalog_rejection(self, path, query):
        if path != "/Persons" or "searchterm" not in query:
            return super().catalog_rejection(path, query)
        if query.get("userid") == self.server.viewer_id and self.authorized():
            return None
        with self.server.lock:
            self.server.receipt["wrongViewer"] += 1
        return 403

    def authorized(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            return bool(token and token[1] in self.server.tokens)

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        parts = path.strip("/").split("/")
        if self.command != "GET" or len(parts) != 4 or parts[0] != "Users" or parts[2] != "Items":
            return
        if parts[3] not in self.server.movie_ids:
            return
        authorized = parts[1] == self.server.viewer_id and self.authorized()
        with self.server.lock:
            before_negotiation = not any(entry["event"] == "negotiate" and entry["item"] == parts[3]
                                         for entry in self.server.receipt["transport"])
            self.server.receipt["details"].append(dict(item=parts[3], authorized=authorized, status=status,
                                                       beforeNegotiation=before_negotiation))


class TVLibraryDecadeRelay(TVLibraryCardPlaybackRelay):
    def reply(self, status, body=b"", content_type="application/json", headers=None):
        if self.command == "POST" and self.path == "/Users/AuthenticateByName" and status == 200:
            login = json.loads(body)
            user = login["User"]["Id"]
            if user in self.server.roles and not login["User"]["Policy"]["IsAdministrator"]:
                with self.server.lock:
                    self.server.tokens.add(login["AccessToken"])
                    self.server.token_viewers[login["AccessToken"]] = user
        route = urlsplit(self.path)
        if self.command == "GET" and route.path in {"/Items/Filters", "/Items/Filters2"}:
            query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
            viewer = self.request_viewer()
            parent = self.server.parents.get(query.get("parentid"))
            if parent:
                advertised = (json.loads(body).get("Years") or []) if route.path.endswith("/Filters") and status == 200 else []
                with self.server.lock:
                    self.server.receipt["facets"].append(dict(parent=parent, role=self.server.roles.get(viewer),
                        kind="years" if route.path.endswith("/Filters") else "languages", status=status,
                        authorized=viewer is not None and query.get("userid") == viewer,
                        types=query.get("includeitemtypes", ""), years=[int(year) for year in advertised if str(year).isdigit()]))
        super().reply(status, body, content_type, headers)

    def request_viewer(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return self.server.token_viewers.get(token[1]) if token else None

    def catalog_rejection(self, path, query):
        viewer = self.request_viewer()
        parent = self.server.parents.get(query.get("parentid"))
        if path.endswith("/Items") and parent:
            authorized = viewer is not None and path == f"/Users/{viewer}/Items"
            with self.server.lock:
                self.server.receipt["pages"].append({
                    "parent": parent, "role": self.server.roles.get(viewer), "authorized": authorized,
                    "offset": int(query.get("startindex", "0")), "limit": int(query.get("limit", "0")),
                    "sort": query.get("sortby", ""), "direction": query.get("sortorder", ""),
                    "recursive": query.get("recursive", ""), "types": query.get("includeitemtypes", ""),
                    "years": query.get("years", ""), "fields": query.get("fields", ""),
                })
            if not authorized:
                return 403
        elif "searchterm" in query:
            with self.server.lock:
                self.server.receipt["serverSearches"] += 1
        return None

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if self.command == "GET" and (match := re.fullmatch(r"/Users/([^/]+)/Items/([^/]+)", path)) and match[2] != "Latest":
            viewer = self.request_viewer()
            with self.server.lock:
                self.server.receipt["details"].append(dict(item=match[2], role=self.server.roles.get(viewer),
                                                           authorized=viewer == match[1], status=status))
        if self.command in {"POST", "DELETE"} and path.startswith(("/UserFavoriteItems/", "/UserPlayedItems/", "/UserItems/")):
            with self.server.lock:
                self.server.receipt["writes"].append(self.command)


class LibraryCollectionBrowseRelay(TVLibraryDecadeRelay):
    def observe_edl(self, route, query, body, status):
        if not getattr(self.server, "records_queue_edl", False) or not route.path.startswith("/Plugins/Edl/ByItem/"):
            return
        with self.server.lock:
            self.server.receipt["queueEDL"].append(dict(item=route.path.rsplit("/", 1)[-1],
                source=query.get("mediasourceid"), authorized=self.request_viewer() == self.server.viewer_id,
                status=status, lines=body.decode().splitlines() if status == 200 else []))

    def catalog_rejection(self, path, query):
        parent = query.get("parentid")
        if path.endswith("/Items") and parent in self.server.collection_members:
            if path != f"/Users/{self.server.viewer_id}/Items" or self.request_viewer() != self.server.viewer_id:
                return 403
        return super().catalog_rejection(path, query)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
        server = self.server
        self.observe_edl(route, query, body, status)
        if route.path.endswith("/Items"):
            parent = query.get("parentid")
            viewer = self.request_viewer()
            authorized = viewer in server.roles and route.path == f"/Users/{viewer}/Items"
            if parent in server.collection_members or (parent in server.collection_libraries and
                    ("collapseboxsetitems" in query or "genreids" in query)):
                response = json.loads(body) if status == 200 else {}
                items = response.get("Items", [])
                with server.lock:
                    if parent in server.collection_members:
                        server.receipt["collectionMembers"].append(dict(parent=parent, status=status, authorized=authorized,
                            recursive=query.get("recursive", ""), genre=query.get("genreids", ""),
                            types=query.get("includeitemtypes", ""), ids=[item["Id"] for item in items],
                            includesAllMovies=("limit" not in query and "MediaSources" in query.get("fields", "").split(","))))
                    else:
                        server.receipt["collectionPages"].append(dict(parent=parent, status=status, authorized=authorized,
                            role=server.roles.get(viewer), collapse=query.get("collapseboxsetitems", ""),
                            genre=query.get("genreids", ""), filters=query.get("filters", ""),
                            offset=int(query.get("startindex", "0")), count=len(items), total=response.get("TotalRecordCount"),
                            types=query.get("includeitemtypes", ""), excluded=query.get("excludeitemtypes", ""),
                            recursive=query.get("recursive", ""), boxes=[item["Id"] for item in items if item["Type"] == "BoxSet"]))
        return super().reply(status, body, content_type, headers)


class TypedLibraryGenreGroupingRelay(TVLibraryDecadeRelay):
    def catalog_rejection(self, path, query):
        genre = query.get("genreids")
        if path.endswith("/Items") and genre:
            server = self.server
            parent = query.get("parentid")
            viewer = self.request_viewer()
            expected = server.grouping_genres.get(parent)
            authorized = (viewer == server.viewer_id and path == f"/Users/{viewer}/Items"
                          and expected == (genre, query.get("includeitemtypes")) and query.get("recursive") == "true")
            with server.lock:
                server.receipt["genrePages"].append(dict(parent=parent, genre=genre,
                    authorized=authorized, types=query.get("includeitemtypes"), recursive=query.get("recursive"),
                    offset=int(query.get("startindex", "0")), fields=query.get("fields", "")))
            if not authorized:
                return 403
        return super().catalog_rejection(path, query)


class GenreLibraryFilterRelay(TypedLibraryGenreGroupingRelay):
    def catalog_rejection(self, path, query):
        genre = query.get("genreids")
        if path.endswith("/Items") and genre and not query.get("parentid"):
            server = self.server
            viewer = self.request_viewer()
            authorized = (viewer == server.viewer_id and path == f"/Users/{viewer}/Items"
                          and genre == server.global_genre and query.get("includeitemtypes") == "Movie,Series"
                          and query.get("recursive") == "true")
            with server.lock:
                server.receipt["genrePages"].append(dict(parent=None, genre=genre, authorized=authorized,
                    types=query.get("includeitemtypes"), recursive=query.get("recursive"),
                    offset=int(query.get("startindex", "0")), fields=query.get("fields", "")))
            return None if authorized else 403
        return super().catalog_rejection(path, query)

    def request_rejection(self, path, query, body):
        server = self.server
        if path.endswith("/Items") and query.get("genreids") == server.global_genre and (
            query.get("parentid") == server.held_movie_parent and query.get("startindex", "0") == "0"
        ):
            with server.lock:
                first = not server.receipt["heldGenrePages"]
                if first:
                    server.receipt["heldGenrePages"].append(dict(parent=server.held_movie_parent, offset=0))
            if first and not server.released.wait(timeout=55):
                return 504
        return super().request_rejection(path, query, body)

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if path.endswith("/Items") and query.get("genreids"):
            with self.server.lock:
                self.server.receipt["genreReplies"].append(dict(parent=query.get("parentid"),
                    offset=int(query.get("startindex", "0")), status=status))


class HomeGenreLibraryFilterRelay(GenreLibraryFilterRelay):
    @staticmethod
    def genre_artwork(path, query):
        return path.endswith("/Items") and query.get("genreids") and query.get("sortby") == "Random"

    def catalog_rejection(self, path, query):
        server = self.server
        viewer = self.request_viewer()
        if path == "/Genres":
            authorized = (viewer == server.viewer_id and query.get("userid") == viewer and
                          query.get("includeitemtypes") == "Movie,Series" and query.get("recursive") == "true" and
                          {"ItemCounts", "PrimaryImageAspectRatio"}.issubset(query.get("fields", "").split(",")))
            with server.lock:
                server.receipt["homeGenres"].append(dict(authorized=authorized,
                    offset=int(query.get("startindex", "0")), types=query.get("includeitemtypes")))
            return None if authorized else 403
        if path == f"/Users/{server.viewer_id}/Views" and not query.get("includehidden"):
            authorized = viewer == server.viewer_id
            with server.lock:
                server.receipt["homeLibraryViews"].append(dict(authorized=authorized))
            return None if authorized else 403
        if self.genre_artwork(path, query):
            authorized = (viewer == server.viewer_id and path == f"/Users/{viewer}/Items" and
                          not query.get("parentid") and query.get("includeitemtypes") == "Movie,Series" and
                          query.get("recursive") == "true" and query.get("excludeitemtypes") == "Episode")
            return None if authorized else 403
        return super().catalog_rejection(path, query)

    def observe_response(self, path, query, body, status):
        if not self.genre_artwork(path, query):
            super().observe_response(path, query, body, status)


class TVGroupedFavoriteRelay(TVLibraryDecadeRelay):
    do_DELETE = LibraryRelay.exchange

    def request_rejection(self, path, query, body):
        if self.command != "DELETE" or not path.startswith("/UserFavoriteItems/"):
            return super().request_rejection(path, query, body)
        server = self.server
        item = path.rsplit("/", 1)[-1]
        role = server.roles.get(self.request_viewer())
        with server.lock:
            history = server.receipt["favoriteDeletes"]
            expected = server.favorite_items[len(history):][:1]
            if role != "owner" or expected != [item] or (history and history[-1]["status"] != 200):
                server.receipt["unexpectedFavoriteDeletes"].append(item)
                return 403
            pending = dict(item=item, role=role, status=None)
            server.released.clear()
            history.append(pending)
            server.receipt["heldFavorite"] = pending
        return None if server.released.wait(timeout=55) else 504

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if self.command == "DELETE" and path.startswith("/UserFavoriteItems/"):
            with self.server.lock:
                self.server.receipt["heldFavorite"]["status"] = status


class TVPlaylistRowPlayRelay(TVLibraryCardPlaybackRelay):
    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if path.startswith("/Playlists/") and path.endswith("/Items"):
            playlist = path.strip("/").split("/")[1]
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            with self.server.lock:
                self.server.receipt["playlistRequests"].append(dict(
                    method=self.command, playlist=playlist, status=status,
                    authorized=bool(token and token[1] in self.server.tokens and query.get("userid") == self.server.viewer_id),
                ))


class TVPlaylistStepRelay(TVPlaylistRowPlayRelay):
    do_DELETE = LibraryRelay.exchange
    do_PUT = LibraryRelay.exchange

    def request_rejection(self, path, query, body):
        server = self.server
        if path.startswith("/Playlists") and self.command not in {"GET", "HEAD"}:
            with server.lock:
                server.receipt["playlistWrites"].append(self.command)
            return 403
        if server.stop_mode is None or path != "/Sessions/Playing/Stopped" or self.command != "POST" or not body:
            return None
        payload = json.loads(body)
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with server.lock:
            original = next((entry for entry in server.receipt["transport"]
                             if entry["event"] == "start" and entry["item"] == server.stop_item and entry["authorized"]), None)
            if (server.intercepted or not original or not token or token[1] not in server.tokens
                    or payload.get("ItemId") != server.stop_item or payload.get("MediaSourceId") != server.stop_source
                    or payload.get("PlaySessionId") != original["session"]):
                return None
            server.intercepted = True
            event = "stop-refused" if server.stop_mode == "rejected" else "stop-pending"
            server.receipt["transport"].append(dict(event=event, item=server.stop_item, source=server.stop_source,
                                                   session=original["session"], authorized=True,
                                                   status=503 if event == "stop-refused" else 0,
                                                   position=payload["PositionTicks"], paused=payload.get("IsPaused")))
        if server.stop_mode == "rejected":
            return 503
        return None if server.released.wait(timeout=15) else 504


class TVLibraryCardPlaylistRelay(TVLibraryCardPlaybackRelay):
    do_DELETE = LibraryRelay.exchange

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        server = self.server
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        authorized = bool(token and token[1] in server.tokens)
        with server.lock:
            if self.command == "GET" and (path == f"/Users/{server.viewer_id}/Items"
                    and query.get("includeitemtypes") == "Playlist"):
                server.receipt["lists"].append(dict(authorized=authorized, status=status))
            elif self.command == "GET" and path.startswith("/Playlists/"):
                server.receipt["playlistReads"].append(dict(path=path, authorized=authorized, status=status))
            elif self.command in {"POST", "DELETE"} and path.startswith("/Playlists"):
                server.receipt["writes"].append(dict(method=self.command, path=path, status=status,
                                                     item=query.get("ids"), authorized=authorized and "userid" not in query,
                                                     readback=server.playlist_readback()))


class IPhoneLibraryMovieActionsRelay(SearchMoviePlaybackRelay, TVLibraryCardPlaylistRelay):
    def request_rejection(self, path, query, body):
        endpoint, _, item = path.rpartition("/")
        exact_mutations = {"/UserFavoriteItems": self.server.resume_id, "/UserPlayedItems": self.server.fresh_id}
        if self.command in {"POST", "DELETE"} and endpoint in exact_mutations:
            if not self.authorized() or "userid" in query or item != exact_mutations[endpoint]:
                return 403
        if self.command in {"POST", "DELETE"} and path.startswith("/Playlists"):
            expected = path == f"/Playlists/{self.server.private_playlist}/Items" and query.get("ids") == self.server.resume_id
            if not self.authorized() or "userid" in query or not expected or self.command != "POST":
                return 403
        return super().request_rejection(path, query, body)

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        endpoint, _, item = path.rpartition("/")
        if self.command in {"POST", "DELETE"} and endpoint in {"/UserFavoriteItems", "/UserPlayedItems"}:
            authorized = self.authorized()
            readback = self.server.action_readback()
            with self.server.lock:
                self.server.receipt["mutationWrites"].append(dict(method=self.command, endpoint=endpoint, item=item,
                    status=status, authorized=authorized, readback=readback))


class TVLibraryCardMutationRelay(TVLibraryCardPlaybackRelay):
    do_DELETE = LibraryRelay.exchange

    def catalog_rejection(self, path, query):
        status = super().catalog_rejection(path, query)
        if (status is None and self.is_viewer(path) and query.get("parentid") == self.server.owned
                and "startindex" in query):
            with self.server.lock:
                self.server.receipt["scopedPages"].append({
                    name: query.get(name, "") for name in
                    ("startindex", "sortby", "sortorder", "filters", "isplayed", "isfavorite")
                })
        return status

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        endpoint, _, item = path.rpartition("/")
        if endpoint not in ("/UserPlayedItems", "/UserFavoriteItems") or self.command not in ("POST", "DELETE"):
            return
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            self.server.receipt["writes"].append({
                "method": self.command, "endpoint": endpoint, "item": item, "status": status,
                "authorized": bool(token and token[1] in self.server.tokens and "userid" not in query),
                "readback": self.server.mutation_readback(),
                "source": self.server.source_readback(),
            })


class TVAlphabetRelay(LibraryRelay):
    def catalog_rejection(self, path, query):
        relay = self.server
        status = super().catalog_rejection(path, query)
        if (status is None and self.is_viewer(path) and query.get("parentid") == relay.owned
                and "startindex" in query):
            with relay.lock:
                relay.receipt["letterPages"].append({
                    key: query.get(key) for key in ("startindex", "limit", "sortby", "sortorder", "years")
                })
        return status


class IPadAlphabetRelay(TVAlphabetRelay):
    def do_POST(self):
        if not self.path.startswith("/fixture/content-size/"):
            return self.exchange()
        sizes = {"standard": "large", "larger": "accessibility-extra-extra-extra-large"}
        size = sizes.get(self.path.rsplit("/", 1)[-1])
        if size is None or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
            return self.reply(404)
        command = ["xcrun", "simctl", "ui", self.server.content_size_device, "content_size"]
        subprocess.run([*command, size], check=True, stdout=subprocess.DEVNULL)
        applied = subprocess.check_output(command, text=True).strip()
        with self.server.lock:
            self.server.receipt["ipadContentSizes"].append(applied)
        return self.reply(200, json.dumps({"size": applied}).encode())

    def request_rejection(self, path, query, body):
        is_media = path.startswith(("/Sessions/Playing", "/Videos/", "/Audio/")) or path.endswith("/PlaybackInfo")
        is_write = self.command in {"POST", "DELETE", "PUT"} and path not in {
            "/Users/AuthenticateByName", "/Sessions/Capabilities", "/Sessions/Capabilities/Full"}
        if is_media or is_write:
            with self.server.lock:
                self.server.receipt["activityRequests"].append(f"{self.command} {path}")
            return 403
        return super().request_rejection(path, query, body)

    def observe_response(self, path, query, body, status):
        items = f"/Users/{self.server.viewer_id}/Items"
        identity = path.removeprefix(items + "/")
        if (status == 200 and self.command == "GET" and re.fullmatch(r"[0-9a-f]{32}", identity)
                and self.is_viewer(items)):
            with self.server.lock:
                self.server.receipt["details"].append(identity)

    do_DELETE = LibraryRelay.exchange
    do_PUT = LibraryRelay.exchange


class FolderRelay(LibraryRelay):
    def request_rejection(self, path, query, body):
        if self.server.tracks_folder_navigation_writes and self.command in ("POST", "DELETE"):
            if path.startswith("/Sessions/Playing") or path == "/Videos/ActiveEncodings" or any(
                f"/{segment}/" in path for segment in ("PlayedItems", "FavoriteItems")
            ):
                with self.server.lock:
                    self.server.receipt["folderNavigationWrites"].append(path.rsplit("/", 1)[-1])
                return 403
        return super().request_rejection(path, query, body)

    captured_keys = ("recursive", "startindex", "limit", "sortby", "sortorder", "includeitemtypes",
                     "excludeitemtypes", "collapseboxsetitems")

    def catalog_rejection(self, path, query):
        server = self.server
        parent = server.known_parents.get(query.get("parentid"))
        if not path.endswith("/Items") or not (parent or "searchterm" in query):
            return None
        with server.lock:
            if not self.is_viewer(path):
                server.receipt["wrongViewer"] += 1
                return 403
            if "searchterm" in query:
                server.receipt["serverSearches"] += 1
            if parent:
                values = {key: query.get(key, "") for key in self.captured_keys}
                server.receipt["pages"].append(dict(parent=parent, **values))
        return None


class IPadMovieFolderRelay(FolderRelay):
    def observe_response(self, path, query, body, status):
        items = f"/Users/{self.server.viewer_id}/Items"
        item = path.removeprefix(items + "/")
        if status == 200 and self.command == "GET" and re.fullmatch(r"[0-9a-f]{32}", item) and self.is_viewer(items):
            with self.server.lock:
                self.server.receipt["details"].append(item)

    def request_rejection(self, path, query, body):
        is_media = path.startswith(("/Sessions/Playing", "/Videos/", "/Audio/")) or path.endswith("/PlaybackInfo")
        is_write = self.command in {"POST", "DELETE", "PUT"} and path not in {
            "/Users/AuthenticateByName", "/Sessions/Capabilities", "/Sessions/Capabilities/Full"}
        if is_media or is_write:
            with self.server.lock:
                self.server.receipt["activityRequests"].append(f"{self.command} {path}")
            return 403
        return super().request_rejection(path, query, body)

    do_DELETE = LibraryRelay.exchange
    do_PUT = LibraryRelay.exchange


class FilterRelay(FolderRelay):
    captured_keys = FolderRelay.captured_keys + ("filters", "hassubtitles", "tags", "years")


class TVFacetSearchRelay(FilterRelay):
    captured_keys = FilterRelay.captured_keys + ("genres",)

    def catalog_rejection(self, path, query):
        if path in ("/Items/Filters", "/Items/Filters2"):
            server = self.server
            with server.lock:
                scoped = self.is_viewer(f"/Users/{server.viewer_id}/Items") and query.get("userid") == server.viewer_id
                parent = server.known_parents.get(query.get("parentid"))
                if not scoped or parent != "selected" or query.get("includeitemtypes") != "Movie":
                    server.receipt["wrongViewer"] += 1
                    return 403
                server.receipt["facets"].append({"parent": parent, "types": query["includeitemtypes"]})
        return super().catalog_rejection(path, query)

    def request_rejection(self, path, query, body):
        if self.command in ("POST", "DELETE", "PUT") and (
                path.startswith(("/Sessions/Playing", "/UserPlayedItems/", "/UserFavoriteItems/", "/Items/"))
                or path.endswith("/PlaybackInfo")):
            with self.server.lock:
                self.server.receipt["facetWrites"].append(self.command)
            return 403
        return super().request_rejection(path, query, body)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="A dedicated booted simulator identifier.")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--xctestrun", type=Path, help="Use an existing signed test build.")
    parser.add_argument("--receipt", type=Path, help="Save the disposable relay receipt.")
    parser.add_argument("--seed-ipad-viewer", action="store_true", help="Prepare the exact stock iPad Alphabet viewer before opening the UI.")
    parser.add_argument("--plugin-build", type=Path, help="Locally compiled Jellyfin EDL plugin for the scoped TV Movie queue.")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--folders", action="store_true", help="Exercise direct stock folder browsing.")
    mode.add_argument("--ipad-movie-folder-view", action="store_true", help="Exercise the exact iPad Movie Folder View.")
    mode.add_argument("--folder-view", action="store_true", help="Exercise the per-library stock Folder View preference.")
    mode.add_argument("--clear-filters", action="store_true", help="Exercise clearing a stock library's combined filters.")
    mode.add_argument("--ipad-letter-index", action="store_true", help="Exercise iPad stock touch alphabet scrubbing.")
    mode.add_argument("--tv-letter-index", action="store_true", help="Exercise Apple TV letter jumps and Back.")
    mode.add_argument("--tv-clear-filters", action="store_true", help="Exercise Apple TV scoped Clear Filters.")
    mode.add_argument("--tv-facet-search", action="store_true", help="Search long stock Jellyfin Tags and Genres on Apple TV.")
    mode.add_argument("--tv-library-search", action="store_true", help="Exercise Apple TV selected-library search.")
    mode.add_argument("--tv-folders", action="store_true", help="Exercise Apple TV direct stock folder browsing.")
    mode.add_argument("--tv-folder-view", action="store_true", help="Exercise saved Apple TV Movies Folder View.")
    mode.add_argument("--tv-typed-folder-defaults", action="store_true", help="Exercise default and saved Apple TV Mixed and Home Videos Folder View.")
    mode.add_argument("--tv-library-card-play", action="store_true", help="Exercise Apple TV Movie grid and list context playback.")
    mode.add_argument("--tv-search-movie-context", action="store_true", help="Exercise local Apple TV Search Movie Play and Resume.")
    mode.add_argument("--tv-library-decade", action="store_true", help="Exercise Apple TV local Movie browsing grouped by stock ProductionYear.")
    mode.add_argument("--tv-library-ratings", action="store_true", help="Exercise Apple TV local Movie browsing grouped by stock OfficialRating.")
    mode.add_argument("--tv-library-grouped-favorite-focus", action="store_true",
                      help="Hold a grouped Movie Favorite removal while changing Apple TV focus and grouping.")
    mode.add_argument("--tv-library-grouped-favorite-rail-removal", action="store_true",
                      help="Hold exact Favorite removals while Apple TV grouped rails disappear.")
    mode.add_argument("--tv-library-metadata-groups", action="store_true", help="Exercise Apple TV Movie grouping by stock genres and studios.")
    mode.add_argument("--tv-library-genre-groups", action="store_true",
                      help="Exercise native Apple TV grouping rails inside typed Jellyfin library genres.")
    mode.add_argument("--iphone-genre-library-filter", action="store_true",
                      help="Exercise changing the authorized local Library scope from an iPhone Genre.")
    mode.add_argument("--iphone-home-genre-library-filter", action="store_true",
                      help="Exercise the local iPhone Home Genre shelf and its authorized Library picker.")
    mode.add_argument("--tv-home-genre-library-filter", action="store_true",
                      help="Exercise the local Apple TV Home Genre shelf and its authorized Library picker.")
    mode.add_argument("--tv-genre-library-filter", action="store_true",
                      help="Exercise changing the authorized local Library scope from an Apple TV Genre.")
    mode.add_argument("--iphone-library-genre-groups", action="store_true",
                      help="Exercise all grouping modes inside a typed iPhone Jellyfin library genre.")
    mode.add_argument("--tv-movie-genre-collection-queue", action="store_true",
                      help="Exercise exact real scoped Movie Collection queue Play and Shuffle with stock EDL on Apple TV.")
    mode.add_argument("--iphone-movie-genre-collection-queue", action="store_true",
                      help="Exercise exact real scoped Movie Collection queue Play and Shuffle on iPhone.")
    mode.add_argument("--tv-genre-collections", action="store_true",
                      help="Exercise the exact Apple TV Movie and Series Genre Collections, scoped members and Siri Back.")
    mode.add_argument("--iphone-genre-collections", action="store_true",
                      help="Exercise scoped stock Movie and Series Collection collapsing inside their exact iPhone Genres.")
    mode.add_argument("--tv-library-collections", action="store_true",
                      help="Exercise opt-in, stock Collection collapsing for local Apple TV Movie and Series Browse.")
    mode.add_argument("--iphone-library-collections", action="store_true",
                      help="Exercise opt-in, stock Collection collapsing for local iPhone Movie and Series Browse.")
    mode.add_argument("--tv-library-collection-default", action="store_true",
                      help="Exercise the scoped Apple TV Settings Collection default and independent library overrides.")
    mode.add_argument("--iphone-library-collection-default", action="store_true",
                      help="Exercise the scoped iPhone Settings Collection default and independent library overrides.")
    mode.add_argument("--iphone-library-groups", action="store_true", help="Exercise iPhone Movie and Series grouping by all stock metadata.")
    mode.add_argument("--tv-library-series-groups", action="store_true", help="Exercise Apple TV Series grouping by all stock metadata.")
    mode.add_argument("--iphone-info-touch", choices=("moving", "paused"),
                      help="Verify native iPhone touch controls after Playback Info closes.")
    mode.add_argument("--iphone-library-movie-actions", action="store_true", help="Exercise local iPhone Movie cards in Library grid and list.")
    mode.add_argument("--iphone-search-movie-context", action="store_true", help="Exercise local iPhone Search Movie Play and Resume.")
    mode.add_argument("--tv-library-card-watched", action="store_true", help="Exercise Apple TV Movie card watched state.")
    mode.add_argument("--tv-library-card-favorite", action="store_true", help="Exercise Apple TV Movie card Favorites.")
    mode.add_argument("--tv-library-card-playlist", action="store_true", help="Exercise Apple TV Movie card Add to Playlist.")
    mode.add_argument("--tv-playlist-row-play", action="store_true", help="Exercise Apple TV playlist row playback and queue.")
    mode.add_argument("--tv-playlist-next", choices=("held", "rejected"),
                      help="Exercise real Apple TV playlist Next through stock chapters and exact old Stop.")
    mode.add_argument("--tv-playlist-previous", choices=("held", "rejected"),
                      help="Exercise real Apple TV playlist Previous through stock chapters and the exact prior occurrence.")
    mode.add_argument("--tv-playlist-terminal-next", choices=("chapter-close", "chapter-finish", "chapterless"),
                      help="Exercise the authorized last Apple TV playlist video and its ordinary completion.")
    options = parser.parse_args()
    if options.seed_ipad_viewer and not options.ipad_letter_index:
        parser.error("--seed-ipad-viewer requires --ipad-letter-index.")
    seeds_ipad_viewer = options.ipad_movie_folder_view or options.seed_ipad_viewer
    options.tv_clear_filters = options.tv_clear_filters or options.tv_facet_search
    tv_library_collections = options.tv_library_collections or options.tv_library_collection_default or options.tv_genre_collections
    collection_default = options.iphone_library_collection_default or options.tv_library_collection_default
    genre_collections = options.iphone_genre_collections or options.tv_genre_collections
    movie_genre_queue = options.iphone_movie_genre_collection_queue or options.tv_movie_genre_collection_queue
    if options.tv_movie_genre_collection_queue and (options.plugin_build is None or
            not (options.plugin_build / "Jellyfin.Plugin.Edl.dll").is_file()):
        parser.error("--tv-movie-genre-collection-queue requires a valid --plugin-build.")
    library_collections = options.iphone_library_collections or tv_library_collections or collection_default or genre_collections
    iphone_genre_library_filter = options.iphone_genre_library_filter or options.iphone_home_genre_library_filter
    tv_genre_library_filter = options.tv_genre_library_filter or options.tv_home_genre_library_filter
    home_genre_library_filter = options.iphone_home_genre_library_filter or options.tv_home_genre_library_filter
    genre_library_filter = iphone_genre_library_filter or tv_genre_library_filter
    genre_groups = options.iphone_library_genre_groups or options.tv_library_genre_groups or genre_library_filter
    iphone_groups = (options.iphone_library_groups or options.iphone_library_genre_groups or
                     iphone_genre_library_filter or (library_collections and not tv_library_collections))
    series_groups = (iphone_groups or options.tv_library_series_groups or options.tv_library_genre_groups or
                     tv_genre_library_filter or tv_library_collections)
    favorite_rail_removal = options.tv_library_grouped_favorite_rail_removal
    grouped_favorite = options.tv_library_grouped_favorite_focus or favorite_rail_removal
    grouped_movies = (options.tv_library_decade or options.tv_library_ratings or options.tv_library_metadata_groups
                      or grouped_favorite or series_groups or movie_genre_queue)
    playlist_stop_mode = options.tv_playlist_next or options.tv_playlist_previous
    observes_playlist_steps = bool(playlist_stop_mode or options.tv_playlist_terminal_next)
    uses_row_playlist = bool(options.tv_playlist_row_play or observes_playlist_steps)
    card_mutation = options.tv_library_card_watched or options.tv_library_card_favorite
    uses_playlist_movies = (options.tv_library_card_play or options.tv_library_card_playlist
                            or uses_row_playlist or card_mutation)
    search_movie_context = options.iphone_search_movie_context or options.tv_search_movie_context
    iphone_library_movie_actions = options.iphone_library_movie_actions
    uses_playback_movies = uses_playlist_movies or options.iphone_info_touch or search_movie_context or iphone_library_movie_actions
    result = options.result_bundle.resolve()
    if result.exists():
        parser.error("--result-bundle must point to a new .xcresult path.")

    if options.ipad_letter_index:
        fixture, test, handler = "ipad-letter-index", IPAD_LETTER_INDEX_TEST, IPadAlphabetRelay
    elif options.tv_letter_index:
        fixture, test, handler = "tv-letter-index", TV_LETTER_INDEX_TEST, TVAlphabetRelay
    elif options.tv_library_search:
        fixture, test, handler = "tv-library-search", TV_LIBRARY_SEARCH_TEST, TVAlphabetRelay
    elif options.tv_facet_search:
        fixture, test, handler = "tv-facet-search", TV_FACET_SEARCH_TEST, TVFacetSearchRelay
    elif options.tv_clear_filters:
        fixture, test, handler = "tv-clear-filters", TV_CLEAR_FILTERS_TEST, FilterRelay
    elif options.clear_filters:
        fixture, test, handler = "library-clear-filters", CLEAR_FILTERS_TEST, FilterRelay
    elif options.tv_library_card_play:
        fixture, test, handler = "tv-library-card-play", TV_LIBRARY_CARD_PLAY_TEST, TVLibraryCardPlaybackRelay
    elif home_genre_library_filter:
        if options.tv_home_genre_library_filter:
            fixture, test = "tv-home-genre-library-filter", TV_HOME_GENRE_LIBRARY_FILTER_TEST
        else:
            fixture, test = "iphone-home-genre-library-filter", IPHONE_HOME_GENRE_LIBRARY_FILTER_TEST
        handler = HomeGenreLibraryFilterRelay
    elif genre_library_filter:
        fixture = "tv-genre-library-filter" if options.tv_genre_library_filter else "iphone-genre-library-filter"
        test = TV_GENRE_LIBRARY_FILTER_TEST if options.tv_genre_library_filter else IPHONE_GENRE_LIBRARY_FILTER_TEST
        handler = GenreLibraryFilterRelay
    elif genre_groups:
        fixture = "tv-library-genre-groups" if options.tv_library_genre_groups else "iphone-library-genre-groups"
        test = TV_LIBRARY_GENRE_GROUPS_TEST if options.tv_library_genre_groups else IPHONE_LIBRARY_GENRE_GROUPS_TEST
        handler = TypedLibraryGenreGroupingRelay
    elif movie_genre_queue:
        if options.tv_movie_genre_collection_queue:
            fixture, test = "tv-movie-genre-collection-queue", TV_MOVIE_GENRE_QUEUE_TEST
        else:
            fixture, test = "iphone-movie-genre-collection-queue", IPHONE_MOVIE_GENRE_QUEUE_TEST
        handler = LibraryCollectionBrowseRelay
    elif library_collections:
        if options.tv_genre_collections:
            fixture, test = "tv-genre-collections", TV_GENRE_COLLECTIONS_TEST
        elif options.iphone_genre_collections:
            fixture, test = "iphone-genre-collections", IPHONE_GENRE_COLLECTIONS_TEST
        elif options.tv_library_collection_default:
            fixture, test = "tv-library-collection-default", TV_LIBRARY_COLLECTION_DEFAULT_TEST
        elif options.tv_library_collections:
            fixture, test = "tv-library-collections", TV_LIBRARY_COLLECTIONS_TEST
        elif options.iphone_library_collection_default:
            fixture, test = "iphone-library-collection-default", IPHONE_LIBRARY_COLLECTION_DEFAULT_TEST
        else:
            fixture, test = "iphone-library-collections", IPHONE_LIBRARY_COLLECTIONS_TEST
        handler = LibraryCollectionBrowseRelay
    elif options.iphone_library_groups:
        fixture, test, handler = "iphone-library-groups", IPHONE_LIBRARY_GROUPS_TEST, TVLibraryDecadeRelay
    elif options.tv_library_series_groups:
        fixture, test, handler = "tv-library-series-groups", TV_LIBRARY_SERIES_GROUPS_TEST, TVLibraryDecadeRelay
    elif grouped_favorite:
        if favorite_rail_removal:
            fixture, test = "tv-library-grouped-favorite-rail-removal", TV_LIBRARY_GROUPED_FAVORITE_RAIL_TEST
        else:
            fixture, test = "tv-library-grouped-favorite-focus", TV_LIBRARY_GROUPED_FAVORITE_TEST
        handler = TVGroupedFavoriteRelay
    elif options.tv_library_metadata_groups:
        fixture, test, handler = "tv-library-metadata-groups", TV_LIBRARY_METADATA_GROUPS_TEST, TVLibraryDecadeRelay
    elif options.tv_search_movie_context:
        fixture, test, handler = "tv-search-movie-context", TV_SEARCH_MOVIE_TEST, SearchMoviePlaybackRelay
    elif options.tv_library_ratings:
        fixture, test, handler = "tv-library-ratings", TV_LIBRARY_RATINGS_TEST, TVLibraryDecadeRelay
    elif options.tv_library_decade:
        fixture, test, handler = "tv-library-decade", TV_LIBRARY_DECADE_TEST, TVLibraryDecadeRelay
    elif options.iphone_info_touch:
        fixture, test, handler = "iphone-info-touch", IPHONE_INFO_TOUCH_TEST, TVLibraryCardPlaybackRelay
    elif iphone_library_movie_actions:
        fixture, test, handler = "iphone-library-movie-actions", IPHONE_LIBRARY_MOVIE_ACTIONS_TEST, IPhoneLibraryMovieActionsRelay
    elif options.iphone_search_movie_context:
        fixture, test, handler = "iphone-search-movie-context", IPHONE_SEARCH_MOVIE_TEST, SearchMoviePlaybackRelay
    elif options.tv_playlist_next:
        fixture, test, handler = "tv-playlist-next", TV_PLAYLIST_NEXT_TEST, TVPlaylistStepRelay
    elif options.tv_playlist_previous:
        fixture, test, handler = "tv-playlist-previous", TV_PLAYLIST_PREVIOUS_TEST, TVPlaylistStepRelay
    elif options.tv_playlist_terminal_next:
        fixture, test, handler = "tv-playlist-terminal-next", TV_PLAYLIST_TERMINAL_NEXT_TEST, TVPlaylistStepRelay
    elif options.tv_playlist_row_play:
        fixture, test, handler = "tv-playlist-row-play", TV_PLAYLIST_ROW_PLAY_TEST, TVPlaylistRowPlayRelay
    elif options.tv_library_card_playlist:
        fixture, test, handler = "tv-library-card-playlist", TV_LIBRARY_CARD_PLAYLIST_TEST, TVLibraryCardPlaylistRelay
    elif options.tv_library_card_watched:
        fixture, test, handler = "tv-library-card-watched", TV_LIBRARY_CARD_WATCHED_TEST, TVLibraryCardMutationRelay
    elif options.tv_library_card_favorite:
        fixture, test, handler = "tv-library-card-favorite", TV_LIBRARY_CARD_FAVORITE_TEST, TVLibraryCardMutationRelay
    elif options.tv_typed_folder_defaults:
        fixture, test, handler = "tv-typed-folder-defaults", TV_TYPED_FOLDER_DEFAULTS_TEST, FolderRelay
    elif options.tv_folder_view:
        fixture, test, handler = "tv-folder-view", TV_FOLDER_VIEW_TEST, FolderRelay
    elif options.ipad_movie_folder_view:
        fixture, test, handler = "ipad-movie-folder-view", IPAD_MOVIE_FOLDER_VIEW_TEST, IPadMovieFolderRelay
    elif options.folder_view:
        fixture, test, handler = "folder-view", FOLDER_VIEW_TEST, FolderRelay
    elif options.tv_folders:
        fixture, test, handler = "tv-folder-browse", TV_FOLDER_TEST, FolderRelay
    elif options.folders:
        fixture, test, handler = "folder-browse", FOLDER_TEST, FolderRelay
    else:
        fixture, test, handler = "library-browse-search", TEST, LibraryRelay
    alphabet_catalog = options.ipad_letter_index or options.tv_letter_index or options.tv_library_search
    folder_view = options.folder_view or options.ipad_movie_folder_view or options.tv_folder_view or options.tv_typed_folder_defaults
    with tempfile.TemporaryDirectory(prefix=f"moonfin-live-{fixture}-") as temporary:
        root = Path(temporary)
        for folder in ("media", "config", "cache"):
            (root / folder).mkdir()
        if options.tv_movie_genre_collection_queue:
            plugin = root / "config" / "plugins" / "Edl"
            plugin.mkdir(parents=True)
            shutil.copyfile(options.plugin_build / "Jellyfin.Plugin.Edl.dll", plugin / "Jellyfin.Plugin.Edl.dll")
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            port = subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            address = "http://" + port
            if options.ipad_letter_index:
                print(f"Owned iPad alphabet fixture container {container}, stock port {urlsplit(address).port}.", flush=True)
            administrator = DVR["Jellyfin"](address)
            DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
            if grouped_movies or search_movie_context:
                configuration = administrator.request("/System/Configuration")
                configuration["MinResumeDurationSeconds"] = 0
                administrator.request("/System/Configuration", "POST", configuration)
            username = (f"library-viewer-{secrets.token_hex(4)}" if grouped_movies or search_movie_context
                        else USERNAME)
            password = secrets.token_urlsafe(18)
            administrator.request("/Users/New", "POST", {"Name": username, "Password": password})
            viewer = DVR["Jellyfin"](address)
            if grouped_movies:
                viewer.authorization = viewer.authorization.replace('DeviceId="moonfin-fixture"', 'DeviceId="moonfin-decade-stock-owner"')
            login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": username, "Pw": password})
            if login["User"]["Policy"]["IsAdministrator"]:
                raise RuntimeError("This fixture requires an ordinary Jellyfin viewer.")
            viewer.authorization += ', Token="' + login["AccessToken"] + '"'
            viewer_id = login["User"]["Id"]
            if alphabet_catalog:
                fixture_values = arrange_catalog(root, administrator, viewer, viewer_id, alphabet=True)
            elif grouped_movies:
                metadata_groups = options.tv_library_metadata_groups or grouped_favorite or series_groups or movie_genre_queue
                fixture_values, decade_initial, decade_snapshot = arrange_grouped_movies(
                    root, address, administrator, viewer, viewer_id,
                    parental_ratings=options.tv_library_ratings or metadata_groups, metadata_groups=metadata_groups,
                    stable_favorite_focus=grouped_favorite, filter_genre=genre_groups or genre_collections or movie_genre_queue)
                if series_groups:
                    fixture_values.update(arrange_grouped_series(root, administrator, viewer, viewer_id,
                                                                 filter_genre=genre_groups or genre_collections))
                if movie_genre_queue:
                    genre_queue_fixture, queue_ids, queue_sources = arrange_movie_genre_queue(
                        root, administrator, viewer, viewer_id, fixture_values)
                    fixture_values.update(genre_queue_fixture)
                    if options.tv_movie_genre_collection_queue:
                        write_movie_genre_queue_edl(root, viewer, queue_ids, queue_sources)
                elif genre_collections:
                    fixture_values.update(arrange_genre_collections(root, administrator, viewer, viewer_id, fixture_values,
                                          includes_cross_library_members=options.tv_genre_collections))
                elif library_collections:
                    fixture_values.update(arrange_library_collections(administrator, viewer, viewer_id, fixture_values))
                if genre_groups:
                    for key, parent, kind, first, excluded, tail in (
                        ("MOVIE_GENRE", "OWNED", "Movie", "NEWEST", "UNKNOWN", "RESUME"),
                        ("SERIES_GENRE", "SERIES", "Series", "SERIES_NEWEST", "SERIES_UNKNOWN", "SERIES_LATE"),
                    ):
                        fixture_values[key] = exact_grouping_genre(viewer, viewer_id, fixture_values[parent], kind,
                            fixture_values[first], fixture_values[excluded], fixture_values[tail])
                if grouped_favorite:
                    selections = ["NEWEST", "MIDDLE", "OLDER"] if favorite_rail_removal else ["NEWEST"]
                    owner_favorites = selections + ["DECOY"] if favorite_rail_removal else ["NEWEST", "OLDER", "RESUME", "MIDDLE"]
                    for name in owner_favorites:
                        viewer.request(f"/UserFavoriteItems/{fixture_values[name]}", "POST")
                    peer = DVR["Jellyfin"](address)
                    peer.authorization = peer.authorization.replace('DeviceId="moonfin-fixture"', 'DeviceId="moonfin-grouped-favorite-peer"')
                    peer_login = peer.request("/Users/AuthenticateByName", "POST", {
                        "Username": fixture_values["DECADE_PEER_NAME"], "Pw": fixture_values["DECADE_PEER_PASSWORD"],
                    })
                    assert peer_login["User"]["Id"] == fixture_values["DECADE_PEER_ID"]
                    peer.authorization += ', Token="' + peer_login["AccessToken"] + '"'
                    for name in selections:
                        peer.request(f"/UserFavoriteItems/{fixture_values[name]}", "POST")

                    def grouped_favorites():
                        if favorite_rail_removal:
                            def is_favorite(client, name):
                                return client.request(f"/UserItems/{fixture_values[name]}/UserData")["IsFavorite"]
                            return dict(owner={name: is_favorite(viewer, name) for name in owner_favorites + ["RESUME"]},
                                        peer={name: is_favorite(peer, name) for name in selections})
                        target, companion, retained = (f"/UserItems/{fixture_values[name]}/UserData"
                                                       for name in ("NEWEST", "OLDER", "MIDDLE"))
                        return dict(ownerTarget=viewer.request(target)["IsFavorite"],
                                    ownerCompanion=viewer.request(companion)["IsFavorite"],
                                    ownerRetained=viewer.request(retained)["IsFavorite"],
                                    peerTarget=peer.request(target)["IsFavorite"])

                    favorite_initial = grouped_favorites()
                    if favorite_rail_removal:
                        assert favorite_initial == dict(owner={name: name != "RESUME" for name in owner_favorites + ["RESUME"]},
                                                        peer=dict.fromkeys(selections, True))
                    else:
                        assert favorite_initial == dict(ownerTarget=True, ownerCompanion=True, ownerRetained=True, peerTarget=True)
            elif uses_playback_movies:
                chapter_title_key = None
                if options.tv_playlist_next:
                    chapter_title_key = "resume"
                elif options.tv_playlist_previous:
                    chapter_title_key = "preview"
                elif options.tv_playlist_terminal_next in {"chapter-close", "chapter-finish"}:
                    chapter_title_key = "finale"
                fixture_values = arrange_library_card_play(root, administrator, viewer, viewer_id,
                                                           chapter_title_key=chapter_title_key,
                                                           search_person=options.tv_search_movie_context)
                if search_movie_context:
                    peer_user, peer_password = "search-peer-" + secrets.token_hex(4), secrets.token_urlsafe(18)
                    administrator.request("/Users/New", "POST", {"Name": peer_user, "Password": peer_password})
                    peer = DVR["Jellyfin"](address)
                    peer.authorization = peer.authorization.replace('DeviceId="moonfin-fixture"', 'DeviceId="moonfin-search-stock-peer"')
                    peer_login = peer.request("/Users/AuthenticateByName", "POST", {"Username": peer_user, "Pw": peer_password})
                    assert not peer_login["User"]["Policy"]["IsAdministrator"] and peer_login["User"]["Id"] != viewer_id
                    peer.authorization += ', Token="' + peer_login["AccessToken"] + '"'
                    peer_bookmark_path = f"/UserItems/{fixture_values['RESUME']}/UserData"
                    peer.request(peer_bookmark_path, "POST", {"PlaybackPositionTicks": 310_000_000})
                    assert peer.request(peer_bookmark_path)["PlaybackPositionTicks"] == 310_000_000
                if uses_row_playlist:
                    playlist, row_order = arrange_playlist_row_play(viewer, viewer_id, fixture_values,
                                                                    only_finale=options.tv_playlist_terminal_next == "chapterless")
                    fixture_values.update(playlist)
                if options.tv_playlist_terminal_next:
                    terminal = viewer.request(f"/Users/{viewer_id}/Items/{fixture_values['DECOY']}?Fields=MediaSources,Chapters")
                    chapters = [row["StartPositionTicks"] for row in terminal.get("Chapters", [])]
                    expected_chapters = [] if options.tv_playlist_terminal_next == "chapterless" else [0, PLAYLIST_CHAPTER_TICKS]
                    duration = terminal["MediaSources"][0]["RunTimeTicks"]
                    if chapters != expected_chapters or duration < 50_000_000:
                        raise RuntimeError("Stock Jellyfin did not expose the terminal movie's exact chapter layout and runtime.")
                    fixture_values.update(PLAYLIST_TERMINAL_NEXT=options.tv_playlist_terminal_next, PLAYLIST_RUNTIME_TICKS=str(duration))
                if observes_playlist_steps:
                    if playlist_stop_mode:
                        direction = "PREVIOUS" if options.tv_playlist_previous else "NEXT"
                        fixture_values[f"PLAYLIST_{direction}_STOP"] = playlist_stop_mode
                    fixture_values["PLAYLIST_CHAPTER_TICKS"] = str(PLAYLIST_CHAPTER_TICKS)
                    playlist_items_path = f"/Playlists/{fixture_values['PLAYBACK_PLAYLIST']}/Items?" + urlencode({"UserId": viewer_id})
                    def playlist_occurrences():
                        return [[entry["Id"], entry["PlaylistItemId"]] for entry in viewer.request(playlist_items_path)["Items"]]
                    initial_occurrences = playlist_occurrences()
                if iphone_library_movie_actions:
                    playlist_peer = ordinary_peer(address, administrator, viewer_id)
                if options.tv_library_card_playlist or iphone_library_movie_actions:
                    playlists, initial_membership, playlist_readback = arrange_library_card_playlists(
                        address, administrator, viewer, viewer_id, fixture_values,
                        peer_account=playlist_peer if iphone_library_movie_actions else None)
                    fixture_values.update(playlists)
                if iphone_library_movie_actions:
                    action_peer, _ = playlist_peer
                    action_peer.request(f"/UserFavoriteItems/{fixture_values['RESUME']}", "POST")
                    viewer.request(f"/UserFavoriteItems/{fixture_values['DECOY']}", "POST")

                    def action_readback():
                        def read(account, name):
                            status = account.request(f"/UserItems/{fixture_values[name]}/UserData")
                            return {key: status[key] for key in ("IsFavorite", "Played", "PlaybackPositionTicks")}
                        return dict(resume=read(viewer, "RESUME"), fresh=read(viewer, "FRESH"), outside=read(viewer, "DECOY"),
                                    peerResume=read(action_peer, "RESUME"), peerFresh=read(action_peer, "FRESH"))

                    initial_actions = action_readback()
                    assert initial_actions["resume"] == dict(IsFavorite=False, Played=False, PlaybackPositionTicks=180_000_000)
                    assert initial_actions["fresh"] == dict(IsFavorite=False, Played=False, PlaybackPositionTicks=0)
                    assert initial_actions["outside"]["IsFavorite"] and initial_actions["peerResume"]["IsFavorite"]
                if card_mutation:
                    peer, _ = ordinary_peer(address, administrator, viewer_id)
                    target = f"/UserItems/{fixture_values['RESUME']}/UserData"
                    sibling = f"/UserItems/{fixture_values['FRESH']}/UserData"
                    outside_title = f"/UserItems/{fixture_values['DECOY']}/UserData"
                    state_field = "Played" if options.tv_library_card_watched else "IsFavorite"
                    endpoint = "/UserPlayedItems" if options.tv_library_card_watched else "/UserFavoriteItems"
                    viewer.request(f"{endpoint}/{fixture_values['FRESH']}", "POST")

                    def mutation_readback():
                        return dict(ownerTarget=viewer.request(target)[state_field], ownerSibling=viewer.request(sibling)[state_field],
                                    ownerOutside=viewer.request(outside_title)[state_field], peerTarget=peer.request(target)[state_field],
                                    peerSibling=peer.request(sibling)[state_field])

                    def source_readback():
                        current = viewer.request(target)
                        return dict(played=current["Played"], position=current["PlaybackPositionTicks"])

                    initial_state = mutation_readback()
                    initial_source = source_readback()
                    if initial_state != dict(ownerTarget=False, ownerSibling=True, ownerOutside=False,
                                              peerTarget=False, peerSibling=False):
                        raise RuntimeError("Stock Jellyfin did not provide the exact initial viewer and sibling states.")
            elif options.tv_facet_search:
                filter_ids = arrange_tv_facet_search(root, administrator, viewer, viewer_id)
                fixture_values = {"TV_CLEAR_" + key: value for key, value in filter_ids.items()}
            elif options.tv_clear_filters:
                filter_ids = arrange_tv_clear_filters(root, administrator, viewer, viewer_id)
                fixture_values = {"TV_CLEAR_" + key: value for key, value in filter_ids.items()}
            elif options.clear_filters:
                filter_ids = arrange_clear_filters(root, administrator, viewer, viewer_id)
                fixture_values = {"CLEAR_" + key: value for key, value in filter_ids.items()}
            elif folder_view:
                folder_ids = arrange_folder_view(root, administrator, viewer, viewer_id,
                                                with_movie_peer=options.tv_folder_view or options.ipad_movie_folder_view,
                                                with_typed_children=options.tv_typed_folder_defaults)
                fixture_values = {"PREFERENCE_" + key: value for key, value in folder_ids.items()}
            elif options.folders or options.tv_folders:
                folder_ids = arrange_folders(root, administrator, viewer, viewer_id, with_ancestors=options.tv_folders)
                fixture_values = {"FOLDER_" + key: value for key, value in folder_ids.items()}
            else:
                owned, other, first, early, late, decoy = arrange_catalog(root, administrator, viewer, viewer_id)
                fixture_values = dict(OWNED=owned, OTHER=other, FIRST=first, EARLY=early, LATE=late, DECOY=decoy)

            with ThreadingHTTPServer(("127.0.0.1", 0), handler) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = viewer_id
                relay.lock = Lock()
                relay.released = Event()
                relay.tokens = set()
                relay.receipt = dict(pages=[], heldPages=0, outsidePages=0, serverSearches=0, wrongViewer=0)
                relay.tracks_folder_navigation_writes = options.tv_folders
                if options.tv_folders:
                    relay.receipt["folderNavigationWrites"] = []
                if options.tv_facet_search:
                    relay.receipt.update(facets=[], facetWrites=[])
                if alphabet_catalog:
                    relay.owned, relay.other = fixture_values["OWNED"], fixture_values["OTHER"]
                    relay.receipt["letterPages"] = []
                    if not options.tv_library_search:
                        relay.released.set()
                    if options.ipad_letter_index:
                        relay.content_size_device = options.device
                        relay.receipt.update(details=[], activityRequests=[], ipadContentSizes=[], fixtureContainer=container,
                                             fixtureStockPort=urlsplit(address).port, fixtureRelayPort=relay.server_port)
                        print(f"Owned iPad alphabet relay port {relay.server_port}.", flush=True)
                elif grouped_movies:
                    relay.roles = {viewer_id: "owner", fixture_values["DECADE_PEER_ID"]: "peer"}
                    relay.token_viewers = {}
                    relay.parents = {fixture_values[name]: name.lower() for name in ("OWNED", "OTHER", "FOLDER")}
                    if series_groups:
                        relay.parents[fixture_values["SERIES"]] = "series"
                    relay.receipt.update(transport=[], details=[], writes=[], facets=[], initial=decade_initial)
                    if movie_genre_queue:
                        relay.collection_libraries = {fixture_values["OWNED"]}
                        relay.collection_members = {fixture_values["MOVIE_COLLECTION"]}
                        relay.records_queue_edl = options.tv_movie_genre_collection_queue
                        relay.receipt.update(collectionPages=[], collectionMembers=[], queueIDs=queue_ids,
                                             queueSources=queue_sources, queueEDL=[])
                    elif library_collections:
                        relay.collection_libraries = {fixture_values["OWNED"], fixture_values["SERIES"]}
                        relay.collection_members = {fixture_values["MOVIE_COLLECTION"], fixture_values["SERIES_COLLECTION"]}
                        if genre_collections:
                            relay.collection_members.update(fixture_values[key] for key in (
                                "MOVIE_MIXED_COLLECTION", "SERIES_MIXED_COLLECTION"))
                        relay.receipt.update(collectionPages=[], collectionMembers=[])
                    if genre_groups:
                        relay.grouping_genres = {fixture_values["OWNED"]: (fixture_values["MOVIE_GENRE"], "Movie"),
                                                fixture_values["SERIES"]: (fixture_values["SERIES_GENRE"], "Series")}
                        relay.receipt["genrePages"] = []
                        if genre_library_filter:
                            assert fixture_values["MOVIE_GENRE"] == fixture_values["SERIES_GENRE"]
                            relay.global_genre = fixture_values["MOVIE_GENRE"]
                            relay.held_movie_parent = fixture_values["OWNED"]
                            relay.receipt.update(heldGenrePages=[], genreReplies=[])
                            if home_genre_library_filter:
                                relay.receipt.update(homeGenres=[], homeLibraryViews=[])
                    if grouped_favorite:
                        relay.favorite_items = [fixture_values[name] for name in selections]
                        relay.receipt.update(heldFavorite=None, favoriteDeletes=[], unexpectedFavoriteDeletes=[],
                                             favoriteInitial=favorite_initial)
                elif uses_playback_movies:
                    relay.owned, relay.other = fixture_values["OWNED"], fixture_values["OTHER"]
                    relay.receipt["transport"] = []
                    relay.released.set()
                    if search_movie_context:
                        relay.movie_ids = {fixture_values[name] for name in ("FRESH", "RESUME", "DECOY")}
                        relay.receipt.update(details=[], peerInitialBookmark=310_000_000)
                    if uses_row_playlist:
                        relay.receipt.update(playlistRequests=[], displayedOrder=row_order)
                    if observes_playlist_steps:
                        relay.stop_mode = playlist_stop_mode
                        relay.receipt.update(playlistWrites=[], initialOccurrences=initial_occurrences,
                                             chapterTicks=PLAYLIST_CHAPTER_TICKS)
                        if playlist_stop_mode:
                            relay.released.clear()
                            item_key = "FRESH" if options.tv_playlist_previous else "RESUME"
                            relay.stop_item = fixture_values[item_key]
                            relay.stop_source = fixture_values[item_key + "_SOURCE"]
                            relay.intercepted = False
                        else:
                            relay.receipt.update(chapters=chapters, runtimeTicks=duration)
                    if options.tv_library_card_playlist or iphone_library_movie_actions:
                        relay.playlist_readback = playlist_readback
                        relay.receipt.update(writes=[], lists=[], playlistReads=[], initialMembership=initial_membership)
                    if iphone_library_movie_actions:
                        relay.movie_ids = {fixture_values[name] for name in ("RESUME", "FRESH", "DECOY")}
                        relay.resume_id, relay.fresh_id = fixture_values["RESUME"], fixture_values["FRESH"]
                        relay.private_playlist = fixture_values["PLAYLIST"]
                        relay.action_readback = action_readback
                        relay.receipt.update(details=[], mutationWrites=[], initialActions=initial_actions)
                    if card_mutation:
                        relay.mutation_readback = mutation_readback
                        relay.source_readback = source_readback
                        relay.receipt.update(writes=[], scopedPages=[], initialState=initial_state, initialSource=initial_source)
                elif options.clear_filters or options.tv_clear_filters:
                    relay.known_parents = {filter_ids[key]: key.lower() for key in ("SELECTED", "OUTSIDE")}
                elif folder_view:
                    relay.known_parents = {folder_ids[key]: key.lower() for key in folder_ids if not key.endswith("_TITLE")}
                    if options.ipad_movie_folder_view:
                        resources = dict(container=container, stockPort=urlsplit(address).port, relayPort=relay.server_port,
                                         directory=str(root))
                        relay.receipt.update(details=[], activityRequests=[], resources=resources)
                        print("Owned iPad Movie Folder View fixture " + json.dumps(resources), flush=True)
                elif options.folders or options.tv_folders:
                    parents = ("LIBRARY", "TARGET", "NESTED", "OTHER", "INNER", "APPENDIX")
                    relay.known_parents = {folder_ids[key]: key.lower() for key in parents if key in folder_ids}
                else:
                    relay.owned, relay.other = owned, other
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                print("Stock Jellyfin " + administrator.request("/System/Info/Public")["Version"], flush=True)
                if alphabet_catalog:
                    print("Stock ordinary-viewer browse proved two full pages and the eligible Zulu title at offset 120.", flush=True)
                elif playlist_stop_mode:
                    print("Stock Jellyfin verified the 64-second chapter, repeated movie occurrences, and the exact 18-second bookmark.", flush=True)
                elif options.tv_playlist_terminal_next:
                    print(f"Stock Jellyfin verified the final movie's real chapters {chapters} and {duration} runtime ticks.", flush=True)
                elif options.tv_playlist_row_play:
                    print("Stock Jellyfin verified both repeated occurrences, their order, and the original bookmark.", flush=True)
                elif options.tv_library_card_playlist or iphone_library_movie_actions:
                    print("Stock Jellyfin verified private playlist ownership, the public decoy, and exact initial membership.", flush=True)
                elif card_mutation:
                    print(f"Stock Jellyfin verified both ordinary viewers and their exact {state_field} states.", flush=True)
                elif options.tv_library_card_play:
                    print("Stock ordinary viewer verified the two exact playable Movies and the persisted 18-second bookmark.", flush=True)
                elif genre_groups:
                    print("Stock Jellyfin verified exact viewer, parent, genre and typed offsets 0/60 for Movies and Series.", flush=True)
                elif series_groups:
                    print("Stock Jellyfin verified exact Movie and Series ratings, years, genres and studios on both authorized pages.", flush=True)
                elif options.tv_library_metadata_groups:
                    print("Stock ordinary viewers verified exact Genres and Studios, multi-membership, missing metadata, and two scoped pages.", flush=True)
                elif options.tv_library_ratings:
                    print("Stock ordinary viewers verified exact OfficialRatings, a missing rating, and the two scoped pages.", flush=True)
                elif grouped_movies:
                    print("Stock ordinary viewers verified genuine known and missing ProductionYears, two pages, and separate bookmarks.", flush=True)
                elif options.iphone_info_touch:
                    print(f"Stock ordinary viewer verified the exact fresh movie source for {options.iphone_info_touch} iPhone playback.", flush=True)
                elif search_movie_context:
                    print("Stock Jellyfin verified exact Movie sources and independent 18-second and 31-second bookmarks.", flush=True)
                elif options.tv_clear_filters:
                    print("Stock viewer verified Year 2024, an empty Year plus Tags combination, and an outside decoy.", flush=True)
                elif options.clear_filters:
                    print("Stock ordinary-viewer browse proved the populated library and an empty Played + Subtitles + tag result.", flush=True)
                elif folder_view:
                    print("Stock ordinary-viewer browse proved alternate direct and recursive results in mixed, home-video and movie libraries.", flush=True)
                elif options.folders or options.tv_folders:
                    print("Stock ordinary-viewer browse proved the exact folder, real directory, and 60+1 direct media.", flush=True)
                else:
                    print("Stock ordinary-viewer browse proved the first 60 records and the exact SortName match at offset 60.", flush=True)
                environment = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": username,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_SEEDED_IPAD": "1" if seeds_ipad_viewer else "",
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_VIEWER_ID": viewer_id if seeds_ipad_viewer else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_HOME_GENRE_LIBRARY_FILTER":
                        "1" if options.iphone_home_genre_library_filter else "",
                    "TEST_RUNNER_MOONFIN_TV_HOME_GENRE_LIBRARY_FILTER":
                        "1" if options.tv_home_genre_library_filter else "",
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_IPHONE_LIBRARY_COLLECTION_DEFAULT":
                        "1" if options.iphone_library_collection_default else "",
                    "TEST_RUNNER_MOONFIN_TV_LIBRARY_COLLECTION_DEFAULT":
                        "1" if options.tv_library_collection_default else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_GENRE_COLLECTIONS": "1" if options.iphone_genre_collections else "",
                    "TEST_RUNNER_MOONFIN_TV_GENRE_COLLECTIONS": "1" if options.tv_genre_collections else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_MOVIE_GENRE_COLLECTION_QUEUE":
                        "1" if options.iphone_movie_genre_collection_queue else "",
                    "TEST_RUNNER_MOONFIN_TV_LIBRARY_GROUPED_FAVORITE_RAIL_REMOVAL": "1" if favorite_rail_removal else "",
                    "TEST_RUNNER_MOONFIN_TV_MOVIE_GENRE_COLLECTION_QUEUE":
                        "1" if options.tv_movie_genre_collection_queue else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_INFO_TOUCH": options.iphone_info_touch or "",
                    "TEST_RUNNER_MOONFIN_IPHONE_LIBRARY_MOVIE_ACTIONS": "1" if iphone_library_movie_actions else "",
                    "TEST_RUNNER_MOONFIN_IPHONE_SEARCH_MOVIE_CONTEXT": "1" if options.iphone_search_movie_context else "",
                    "TEST_RUNNER_MOONFIN_TV_SEARCH_MOVIE_CONTEXT": "1" if options.tv_search_movie_context else "",
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_CARD_MUTATION":
                        "favorite" if options.tv_library_card_favorite else "watched" if card_mutation else "",
                    **{"TEST_RUNNER_MOONFIN_BROWSE_SEARCH_" + key: value for key, value in fixture_values.items()},
                })
                tv = any((options.tv_letter_index, options.tv_clear_filters, options.tv_library_search,
                          options.tv_folders, options.tv_folder_view, options.tv_typed_folder_defaults,
                          grouped_movies and not iphone_groups and not options.iphone_movie_genre_collection_queue, uses_playlist_movies,
                          options.tv_search_movie_context))
                scheme = "MoonfinNativeTV" if tv else "MoonfinNative"
                tests = [test]
                if seeds_ipad_viewer:
                    tests.append(IPAD_MOVIE_VIEWER_SEED)
                if options.iphone_search_movie_context:
                    tests.append(IPHONE_SEARCH_MOVIE_SCOPE_TEST)
                if options.tv_letter_index or options.tv_library_search:
                    tests.append(TV_LETTER_INDEX_SEED)
                if options.tv_clear_filters:
                    tests.append(TV_CLEAR_FILTERS_SEED)
                if options.tv_folders:
                    tests.append(TV_FOLDER_SEED)
                if options.tv_folder_view:
                    tests.append(TV_FOLDER_VIEW_SEED)
                if options.tv_typed_folder_defaults:
                    tests.append(TV_TYPED_FOLDER_DEFAULTS_SEED)
                if uses_playlist_movies or options.tv_search_movie_context:
                    tests.append(TV_LIBRARY_CARD_PLAY_SEED)
                if grouped_movies and not iphone_groups and not movie_genre_queue:
                    tests.append(TV_LIBRARY_GROUPED_FAVORITE_SEED if grouped_favorite else TV_LIBRARY_DECADE_SEED)
                if movie_genre_queue:
                    if tv:
                        tests.append(TV_LIBRARY_DECADE_SEED)
                    else:
                        tests.extend(("MoonfinNativeTests/LibraryBrowsingPreferencesTests/testSeedStockIPhoneLibraryGroupingViewers",
                                      "MoonfinNativeTests/" + MOVIE_GENRE_QUEUE_CONTRACT))
                elif library_collections:
                    if not tv:
                        tests.append("MoonfinNativeTests/LibraryBrowsingPreferencesTests/testSeedStockIPhoneLibraryGroupingViewers")
                        if not genre_collections:
                            tests.append(IPHONE_LIBRARY_COLLECTIONS_CONTRACT)
                    if genre_collections:
                        tests.append(("MoonfinNativeTVTests/" if tv else "MoonfinNativeTests/") + GENRE_COLLECTIONS_CONTRACT)
                    if collection_default:
                        tests.append(("MoonfinNativeTVTests/" if tv else "MoonfinNativeTests/") + LIBRARY_COLLECTION_DEFAULT_CONTRACT)
                elif genre_groups:
                    if not tv:
                        preferences = "MoonfinNativeTests/LibraryBrowsingPreferencesTests/"
                        tests.append(preferences + "testSeedStockIPhoneLibraryGroupingViewers")
                        if not genre_library_filter:
                            tests.append(preferences + "testGenreGroupingAddsStudiosOnlyToExactTypedJellyfinLibraryRequests")
                elif series_groups:
                    preferences = ("MoonfinNativeTVTests/" if tv else "MoonfinNativeTests/") + "LibraryBrowsingPreferencesTests/"
                    tests.extend(preferences + case for case in (
                        "testTitleGroupingRequestsOnlyScopedFlatMovieAndSeriesMetadata",
                        "testSeriesGroupingReusesStableIDsAndTrimsRatings",
                        "testMovieGroupingReadsLegacyDecadeAndKeepsEachPreferenceScoped",
                    ))
                    if options.iphone_library_groups:
                        tests.append(preferences + "testSeedStockIPhoneLibraryGroupingViewers")
                if options.tv_library_ratings or options.tv_library_metadata_groups:
                    preferences = "MoonfinNativeTVTests/LibraryBrowsingPreferencesTests/"
                    tests.extend(preferences + case for case in (
                        "testMovieGroupingReadsLegacyDecadeAndKeepsEachPreferenceScoped",
                        "testMovieGroupingRanksKnownAndRegionalRatingsBeforeUnrated",
                    ))
                    if options.tv_library_metadata_groups:
                        tests.extend(preferences + case for case in (
                            "testMovieGenreGroupingKeepsEveryMembershipAndOtherLast",
                            "testMovieStudioGroupingKeepsEveryMembershipAndIgnoresBlankNames",
                            "testMovieGenreAndStudioPreferencesStayScopedAfterReload",
                            "testMovieGroupingMetadataIsRequestedOnlyOnFlatMoviePages",
                        ))
                if options.xctestrun:
                    command = ["xcodebuild", "test-without-building", "-xctestrun", str(options.xctestrun.resolve())]
                else:
                    command = ["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                               "-derivedDataPath", str(options.derived_data or root / "DerivedData"),
                               "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO"]
                try:
                    subprocess.run(command + [
                        "-destination", "id=" + options.device, "-parallel-testing-enabled", "NO",
                        *("-only-testing:" + target for target in tests), "-resultBundlePath", str(result),
                    ], env=environment, check=True)
                    summary = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result),
                    ]))
                    if (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) != (len(tests), 0, 0):
                        raise RuntimeError("The signed stock browse test did not execute and pass.")
                    if options.ipad_letter_index:
                        assert relay.receipt["ipadContentSizes"] == ["accessibility-extra-extra-extra-large", "large"]
                        assert not relay.receipt["activityRequests"]
                    if grouped_movies:
                        final = decade_snapshot()
                        relay.receipt["final"] = final
                        if movie_genre_queue:
                            transport = relay.receipt["transport"]
                            starts = [event for event in transport if event["event"] == "start"]
                            stops = [event for event in transport if event["event"] == "stop"]
                            assert len(starts) == len(stops) == 2 and {event["session"] for event in starts} == {event["session"] for event in stops}
                            assert starts[0]["item"] == fixture_values["NEWEST"] and starts[0]["position"] == 180_000_000
                            shuffle_start = 40_000_000 if options.tv_movie_genre_collection_queue else 0
                            assert starts[1]["position"] == shuffle_start and starts[1]["item"] in queue_ids
                            if options.tv_movie_genre_collection_queue:
                                edl = relay.receipt["queueEDL"]
                                assert [(event["item"], event["source"]) for event in edl] == [
                                    (event["item"], event["source"]) for event in starts]
                                assert all(event["authorized"] and event["status"] == 200 and
                                           event["lines"] == MOVIE_GENRE_QUEUE_EDL.splitlines() for event in edl)
                            assert all(event["authorized"] and event["status"] == 204 and
                                       event["source"] == queue_sources[event["item"]] for event in starts + stops)
                            assert all(event["authorized"] and event["item"] in {start["item"] for start in starts}
                                       for event in transport)
                            assert not relay.receipt["writes"]
                        elif options.tv_library_ratings or options.tv_library_metadata_groups or grouped_favorite or series_groups:
                            assert final == decade_initial and not relay.receipt["transport"], (decade_initial, final)
                        else:
                            assert final["ownerBookmark"] > decade_initial["ownerBookmark"], (decade_initial, final)
                            assert {key: value for key, value in final.items() if key != "ownerBookmark"} == {
                                key: value for key, value in decade_initial.items() if key != "ownerBookmark"
                            }
                    if movie_genre_queue:
                        reads = [read for read in relay.receipt["collectionMembers"] if read["includesAllMovies"]]
                        assert len(reads) == 2 and all(read["authorized"] and read["status"] == 200 and
                            read["parent"] == fixture_values["MOVIE_COLLECTION"] and read["genre"] == fixture_values["COLLECTION_GENRE"] and
                            read["recursive"] == "false" and read["types"] == "Movie" and read["ids"] == queue_ids for read in reads)
                    elif genre_collections:
                        genre = fixture_values["COLLECTION_GENRE"]
                        for label, root_key, kind in (("MOVIE", "OWNED", "Movie"), ("SERIES", "SERIES", "Series")):
                            parent = fixture_values[root_key]
                            pages = [page for page in relay.receipt["collectionPages"] if page["parent"] == parent and
                                     page["genre"] == genre and page["collapse"] == "true"]
                            assert [page["offset"] for page in pages] == [0, 60]
                            assert [page["count"] for page in pages] == [60, 3]
                            assert all(page["authorized"] and page["status"] == 200 and page["total"] == 63 and
                                       page["role"] == "owner" and page["types"] == kind + ",BoxSet" for page in pages)
                            assert [box for page in pages for box in page["boxes"]] == [
                                fixture_values[f"{label}_COLLECTION"], fixture_values[f"{label}_MIXED_COLLECTION"]]
                            reads = [read for read in relay.receipt["collectionMembers"]
                                     if read["parent"] == fixture_values[f"{label}_MIXED_COLLECTION"] and read["genre"]]
                            member, = reads
                            expected_members = {fixture_values[f"{label}_MIXED_MEMBER"]}
                            if options.tv_genre_collections:
                                expected_members.add(fixture_values[f"{label}_OUTSIDE_MEMBER"])
                            assert (member["authorized"] and member["status"] == 200 and member["genre"] == genre and
                                    member["recursive"] == "false" and member["types"] == kind and
                                    set(member["ids"]) == expected_members)
                        uncollapsed_role = "owner" if options.tv_genre_collections else "peer"
                        assert any(page["parent"] == fixture_values["OWNED"] and page["genre"] == genre and
                                   page["role"] == uncollapsed_role and page["authorized"] and page["types"] == "Movie" and
                                   page["collapse"] != "true" and not page["boxes"] for page in relay.receipt["collectionPages"])
                        assert not relay.receipt["writes"] and not relay.receipt["transport"]
                    elif collection_default:
                        pages = relay.receipt["collectionPages"]
                        movie, series = (fixture_values[key] for key in ("OWNED", "SERIES"))
                        collapsed = [page for page in pages if page["collapse"] == "true"]
                        assert [page["parent"] for page in collapsed] == [movie, series, movie]
                        for page in collapsed:
                            kind = "MOVIE" if page["parent"] == movie else "SERIES"
                            item_type = "Movie" if kind == "MOVIE" else "Series"
                            assert (page["role"] == "owner" and page["authorized"] and page["status"] == 200 and
                                    page["offset"] == 0 and page["count"] == 60 and page["total"] == 61 and
                                    page["recursive"] == "true" and not page["excluded"] and
                                    page["types"] == item_type + ",BoxSet" and
                                    page["boxes"] == [fixture_values[kind + "_COLLECTION"]])
                        uncollapsed = [page for page in pages if page["parent"] == movie and page["collapse"] == "false"]
                        expected = [("owner", "true", "Movie", 62)] if options.tv_library_collection_default else []
                        expected += [("owner", "true", "Movie", 62), ("peer", "true", "Movie", 62), ("owner", "true", "Movie", 62),
                                     ("owner", "false", "Folder,CollectionFolder,UserView,PhotoAlbum", 1), ("owner", "false", "", 60)]
                        assert [(page["role"], page["recursive"], page["types"], page["total"]) for page in uncollapsed] == expected
                        assert all(page["status"] == 200 and page["authorized"] and page["offset"] == 0 and
                                   not page["boxes"] for page in uncollapsed)
                        assert not relay.receipt["writes"] and not relay.receipt["transport"]
                    elif library_collections:
                        for key, parent, kind in (("MOVIE", fixture_values["OWNED"], "Movie"),
                                                  ("SERIES", fixture_values["SERIES"], "Series")):
                            collection = fixture_values[f"{key}_COLLECTION"]
                            collapsed = [page for page in relay.receipt["collectionPages"]
                                         if page["parent"] == parent and page["collapse"] == "true"]
                            assert [page["offset"] for page in collapsed] == [0, 60]
                            assert [page["count"] for page in collapsed] == [60, 1]
                            assert all(page["authorized"] and page["status"] == 200 and page["total"] == 61 and
                                       page["types"] == kind + ",BoxSet" and not page["excluded"] for page in collapsed)
                            assert [box for page in collapsed for box in page["boxes"]] == [collection]
                            assert any(read["parent"] == collection and read["status"] == 200 and read["authorized"]
                                       for read in relay.receipt["collectionMembers"])
                        assert not relay.receipt["writes"] and not relay.receipt["transport"]
                    if genre_groups:
                        for parent in relay.grouping_genres:
                            pages = [page for page in relay.receipt["genrePages"] if page["parent"] == parent]
                            expected = [0, 0, 60] if genre_library_filter and parent == relay.held_movie_parent else [0, 60, 0, 60]
                            assert [page["offset"] for page in pages] == expected
                            assert all(page["authorized"] and {"Genres", "Studios"}.issubset(page["fields"].split(","))
                                       for page in pages)
                        if genre_library_filter:
                            broad = [page for page in relay.receipt["genrePages"] if page["parent"] is None]
                            assert [page["offset"] for page in broad] == [0, 0]
                            assert all(page["authorized"] and "Studios" not in page["fields"].split(",") for page in broad)
                            assert relay.receipt["heldGenrePages"] == [dict(parent=relay.held_movie_parent, offset=0)]
                            if home_genre_library_filter:
                                assert relay.receipt["homeGenres"] and all(page["authorized"] for page in relay.receipt["homeGenres"])
                                assert relay.receipt["homeLibraryViews"] and all(view["authorized"] for view in relay.receipt["homeLibraryViews"])
                    if grouped_favorite:
                        if favorite_rail_removal:
                            assert grouped_favorites() == dict(owner={name: name == "DECOY" for name in owner_favorites + ["RESUME"]},
                                                               peer=favorite_initial["peer"])
                        else:
                            assert grouped_favorites() == dict(ownerTarget=False, ownerCompanion=True, ownerRetained=True, peerTarget=True)
                        assert relay.receipt["favoriteDeletes"] == [dict(item=item, role="owner", status=200)
                                                                     for item in relay.favorite_items]
                        assert relay.receipt["writes"] == ["DELETE"] * len(selections)
                        assert not relay.receipt["unexpectedFavoriteDeletes"] and not relay.receipt["transport"]
                    if iphone_library_movie_actions:
                        resume, fresh = fixture_values["RESUME"], fixture_values["FRESH"]
                        changes = relay.receipt["mutationWrites"]
                        assert [(event["method"], event["endpoint"], event["item"]) for event in changes] == [
                            ("POST", "/UserFavoriteItems", resume), ("DELETE", "/UserFavoriteItems", resume),
                            ("POST", "/UserPlayedItems", fresh), ("DELETE", "/UserPlayedItems", fresh)]
                        expected_changes = [("resume", "IsFavorite", True), ("resume", "IsFavorite", False),
                                            ("fresh", "Played", True), ("fresh", "Played", False)]
                        for event, (item, field, desired) in zip(changes, expected_changes):
                            assert event["authorized"] and 200 <= event["status"] < 300 and event["readback"][item][field] == desired
                            assert all(event["readback"][key] == initial_actions[key] for key in ("outside", "peerResume", "peerFresh"))
                        final_actions, final_lists = action_readback(), playlist_readback()
                        relay.receipt.update(finalActions=final_actions, finalMembership=final_lists)
                        assert all(final_actions[key] == initial_actions[key] for key in ("outside", "peerResume", "peerFresh"))
                        assert final_lists["selected"] == initial_membership["selected"] + [resume]
                        assert all(final_lists[key] == initial_membership[key] for key in ("other", "public", "peer"))
                        write, = relay.receipt["writes"]
                        assert write["authorized"] and 200 <= write["status"] < 300 and write["item"] == resume
                        assert write["method"] == "POST" and write["path"] == f"/Playlists/{fixture_values['PLAYLIST']}/Items"
                        starts = [event for event in relay.receipt["transport"] if event["event"] == "start"]
                        stops = [event for event in relay.receipt["transport"] if event["event"] == "stop"]
                        assert [(event["item"], event["position"], event["source"]) for event in starts] == [
                            (resume, 180_000_000, fixture_values["RESUME_SOURCE"]), (fresh, 0, fixture_values["FRESH_SOURCE"])]
                        assert len(stops) == 2 and [event["session"] for event in stops] == [event["session"] for event in starts]
                        assert all(event["authorized"] and event["status"] == 204 and event["method"] == "DirectPlay"
                                   for event in starts + stops)
                    if search_movie_context:
                        final = peer.request(peer_bookmark_path)["PlaybackPositionTicks"]
                        relay.receipt["peerFinalBookmark"] = final
                        assert final == relay.receipt["peerInitialBookmark"], "Search Movie playback changed another viewer's bookmark."
                finally:
                    relay.released.set()
                    relay.shutdown()
                    thread.join()
                    if observes_playlist_steps:
                        relay.receipt["finalOccurrences"] = playlist_occurrences()
                    if grouped_favorite:
                        relay.receipt["favoriteFinal"] = grouped_favorites()
                    snapshot = json.dumps(relay.receipt, sort_keys=True)
                    if options.receipt:
                        options.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
                    print(snapshot, flush=True)
                    if observes_playlist_steps and relay.receipt["finalOccurrences"] != initial_occurrences:
                        raise RuntimeError("In-player playlist transport must leave every stock playlist occurrence unchanged.")
        finally:
            try:
                if options.ipad_letter_index:
                    subprocess.run(["xcrun", "simctl", "ui", options.device, "content_size", "large"],
                                   check=True, stdout=subprocess.DEVNULL)
            finally:
                subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
