#!/usr/bin/env python3
"""Verify the Apple TV Home Favorites gate with ordinary stock Jellyfin viewers."""

import argparse
from datetime import date, timedelta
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
from urllib.parse import parse_qs, urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
STUDIOS = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-studio-row.py"))
GENRES = STUDIOS["GENRES"]
JELLYFIN = STUDIOS["DVR"]["Jellyfin"]
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinFavoriteRowViewers"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoriteRowsGateKeepsTheSavedShelvesAndLibrary"
SORT_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoriteRowsSortBothTypedShelves"
MOVIE_PLAY_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoriteMovieContextPlaysOnlyItsExactOriginal"
PAGING_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoriteRowsPageAtTheFocusedTail"
TYPED_LIBRARY_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinAppleTVTypesAndPagesTheFavoritesLibrary"
REMOVAL_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinLocalFavoriteMovieRemovalKeepsOwnerAndFocus"
EPISODE_REMOVAL_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinLocalFavoriteEpisodeRemovalKeepsOwnerAndFocus"
SHOW_REMOVAL_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinLocalFavoriteShowRemovalKeepsOwnerAndFocus"
HELD_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoriteRowsDiscardHeldPageAfterSortChange"
EPISODE_PLAY_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoriteEpisodeContextPlaysOnlyItsExactOriginal"
EPISODE_SERIES_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoriteEpisodeOpensOnlyItsExactSeries"
EPISODES_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoriteEpisodesKeepExactEpisodeAndViewer"
PEOPLE_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoritePeopleKeepPersonAndAppearanceScope"
SONGS_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoriteSongsContinueToExactDetailsAndTrack"
ALBUMS_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoriteAlbumsContinueToExactAlbumAndTrack"
ARTISTS_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoriteArtistsKeepArtistAlbumAndAudioScope"
MUSIC_VIDEOS_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoriteMusicVideosKeepExactTypeAndMovingPlayback"
ANCHOR_GENRE = "Quiet Anchor Fiction"
ACTOR_SERIES = "Paging Next Up Series 00"
PEER_SERIES = "Peer Shore Series"
SHARED_EPISODE_TITLE = "Z Shared Premiere"
ACTOR_EPISODE_OVERVIEW = "This synopsis belongs to the exact saved episode in the primary viewer’s series."
FAVORITE_EPISODE_SERIES_OVERVIEW = "This is the parent of the exact paged Favorite Episode."
FAVORITE_PEER_SERIES_OVERVIEW = "This is the different parent of the separate same-named Favorite Episode."
PEER_EPISODE_OVERVIEW = "This is the separate same-named episode from the peer viewer’s series."
FAVORITE_EPISODE_SIBLING_TICKS = 120_000_000
PEER_EPISODE_TICKS = 140_000_000
SHARED_EPISODE_NUMBER = 19
LAST_REMOVAL_EPISODE_NUMBER = 35
SHARED_MUSIC_VIDEO_TITLE = "Z Silent Test Pattern"
MUSIC_VIDEO_TITLES = tuple(f"Silent Favorite Pattern {index:02}" for index in range(16)) + (SHARED_MUSIC_VIDEO_TITLE,)
MUSIC_VIDEO_NONFAVORITE = "Z Unselected Test Pattern"
ACTOR_VIDEO_OVERVIEW = "The primary viewer’s synthetic blue and green test video."
PEER_VIDEO_OVERVIEW = "The peer viewer’s separate synthetic purple test video."
PEER_MUSIC_VIDEO_TICKS = 140_000_000
ACTOR_ARTIST = "Aster Calibration Ensemble"
PEER_ARTIST = "Harbor Calibration Quartet"
NON_FAVORITE_ARTIST = "Cobalt Calibration Collective"
ARTIST_NAMES = tuple(f"Silent Calibration Artist {i:02}" for i in reversed(range(16))) + (ACTOR_ARTIST,)
ALBUM_ARTISTS = ARTIST_NAMES + tuple(f"Silent Calibration Artist {i:02}" for i in range(16, 20))
SHARED_ALBUM = "Calibration Reference"
SHARED_TRACK = "Unmodulated Silence"
SONG_TRACK = "Aster Silent Track"
ACTOR_PEOPLE = tuple(f"Favorite Performer {index:02}" for index in range(16)) + ("Z Avery Cove",)
PEER_PERSON = "Z Avery Coast"
NON_FAVORITE_PERSON = "Z Avery Cobalt"
PAGING_MOVIES = tuple(f"Favorite Paging Movie {i:02}" for i in range(31)) + (STUDIOS["TARGET"],)
PAGING_SERIES = tuple(f"Favorite Paging Series {i:02}" for i in range(18)) + (ACTOR_SERIES,)
SHOW_REMOVAL_TITLES = tuple(f"Favorite Paging Series {i:02}" for i in range(32)) + (ACTOR_SERIES,)
SHOW_SURVIVOR_OVERVIEW = "This is the original surviving series that keeps its saved episode."
SHOW_PEER_OVERVIEW = "This separate series belongs to the peer's Favorite Shows."
REMOVAL_INDEX = 16
SHOW_REMOVAL_TITLE = SHOW_REMOVAL_TITLES[REMOVAL_INDEX]
REMOVAL_TITLE = PAGING_MOVIES[REMOVAL_INDEX]
REMOVAL_BOOKMARK = 260_000_000
FAVORITE_MOVIE_PLAY_OVERVIEW = "The exact Movie reached on the second local Favorite Movies page."
FAVORITE_MOVIE_PLAY_BOOKMARK = 260_000_000
FAVORITE_MOVIE_PEER_BOOKMARK = 140_000_000
PEER_REMOVAL_BOOKMARK = 140_000_000
MOVIE_DATES = {
    "Paging Resume Movie 01": "2020-01-01",
    "Paging Resume Movie 03": "2022-01-01",
    "Paging Resume Movie 04": "2018-01-01",
}
SERIES_DATES = {
    "Alder Shore Series": "2022-01-01",
    ACTOR_SERIES: "2018-01-01",
    "Zephyr Shore Series": "2020-01-01",
}


class FavoritesRelay(STUDIOS["StudioRelay"]):
    def request_rejection(self, path, query, body):
        if self.server.refuse_first_removal and self.command == "DELETE" and path == self.server.removal_path:
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            with self.server.lock:
                if token and self.server.viewer_tokens.get(token[1]) == self.server.viewer_id:
                    self.server.refuse_first_removal = False
                    self.server.receipt["writes"].append(
                        dict(event="writes", item=path.rsplit("/", 1)[-1], authorized=True, status=403)
                    )
                    return 403
        series = self.server.episode_series
        if (series and series["denied"] and self.command == "GET"
                and path == f"/Users/{self.server.viewer_id}/Items/{series['id']}"):
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            if token and self.server.viewer_tokens.get(token[1]) == self.server.viewer_id:
                return 403
        return super().request_rejection(path, query, body)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        hold = False
        route = urlsplit(self.path)
        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
        item = self.server.removal_item
        if item:
            read = self.command == "GET" and route.path.endswith(f"/Items/{item}")
            write = self.command == "DELETE" and route.path == self.server.removal_path
            if read or write:
                token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
                with self.server.lock:
                    user = self.server.viewer_tokens.get(token[1]) if token else None
                    authorized = user == self.server.viewer_id and (write or route.path == f"/Users/{user}/Items/{item}")
                    event = dict(method=self.command, status=status, authorized=authorized)
                    if read and status == 200:
                        response = json.loads(body)
                        assert response["Id"] == item and response["Type"] == self.server.removal_type
                        event["favorite"] = response["UserData"]["IsFavorite"]
                    self.server.receipt["removalFlow"].append(event)
        if self.command == "GET" and route.path.endswith("/Items") and (
            query.get("isfavorite", "").lower() == "true" or "IsFavorite" in query.get("filters", "").split(",")
        ):
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            with self.server.lock:
                user = self.server.viewer_tokens.get(token[1]) if token else None
                role = "primary" if user == self.server.viewer_id else "peer" if user == self.server.peer_id else "unknown"
                limit = int(query.get("limit", "0"))
                offset = int(query.get("startindex", "0"))
                authorized = user is not None and route.path == f"/Users/{user}/Items"
                response = json.loads(body) if status == 200 else {}
                types = query.get("includeitemtypes")
                self.server.receipt["favorites"].append({
                    "role": role,
                    "event": "shelf" if limit in {15, 18} and types in {"Movie", "Series", "Episode", "Person", "MusicArtist", "MusicVideo", "MusicAlbum", "Audio"} else "library",
                    "authorized": authorized, "status": status, "types": types, "limit": limit, "offset": offset,
                    "sort": query.get("sortby"), "direction": query.get("sortorder"),
                    "recursive": query.get("recursive"), "total": response.get("TotalRecordCount"),
                    "ids": [item["Id"] for item in response.get("Items", [])],
                })
                hold = (self.server.holds_page and not self.server.receipt["held"] and role == "primary"
                        and authorized and status == 200 and limit == offset == self.server.held_page_offset and types == "Movie"
                        and query.get("sortby") == "SortName" and query.get("sortorder") == "Ascending")
                if hold:
                    self.server.receipt["held"] = True
        if self.command == "GET":
            if self.server.removal_type == "Series" or self.server.episode_series:
                self.record_show_hierarchy(route.path, query, body, status)
            if self.server.episode_series:
                self.record_episode_series(route.path, status)
        if self.server.records_people and self.command == "GET" and status == 200 and content_type.startswith("application/json"):
            self.record_people_response(route.path, query, body)
        if self.server.records_artists and self.command == "GET":
            self.record_artist_response(route.path, query, body, status)
        if hold:
            try:
                return GENRES["GenreRelay"].send_held_page(self, body, content_type)
            except (BrokenPipeError, ConnectionResetError):
                with self.server.lock:
                    self.server.receipt["heldConnectionClosed"] = True
                return
        return super().reply(status, body, content_type, headers)

    def record_episode_series(self, path, status):
        series = self.server.episode_series
        match = re.fullmatch(r"/Users/([^/]+)/Items/([^/]+)", path)
        if not match or match[2] not in {series["id"], series["peer"]}:
            return
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            user = self.server.viewer_tokens.get(token[1]) if token else None
            self.server.receipt["episodeSeries"].append(dict(
                item=match[2], status=status, authorized=user == self.server.viewer_id and match[1] == user,
            ))

    def record_show_hierarchy(self, path, query, body, status):
        match = re.fullmatch(r"/Shows/([^/]+)/(Seasons|Episodes)", path)
        if not match:
            return
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        response = json.loads(body) if status == 200 else {}
        with self.server.lock:
            user = self.server.viewer_tokens.get(token[1]) if token else None
            self.server.receipt["showHierarchy"].append({
                "series": match[1], "event": match[2], "season": query.get("seasonid"), "status": status,
                "authorized": user == self.server.viewer_id and query.get("userid") == user,
                "ids": [item["Id"] for item in response.get("Items", [])],
            })

    def record_people_response(self, path, query, body):
        parts = path.strip("/").split("/")
        if len(parts) not in {3, 4} or parts[0] != "Users" or parts[2] != "Items":
            return
        if len(parts) == 3 and query.get("personids"):
            event, person = "appearances", query["personids"]
            ids = [item["Id"] for item in json.loads(body)["Items"]]
        elif len(parts) == 4 and re.fullmatch(r"[a-fA-F0-9]{32}", parts[3]):
            person_item = json.loads(body)
            if not isinstance(person_item, dict) or person_item.get("Type") != "Person":
                return
            event, person, ids = "details", parts[3], [person_item["Id"]]
        else:
            return
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            user = self.server.viewer_tokens.get(token[1]) if token else None
            role = "primary" if user == self.server.viewer_id else "peer" if user == self.server.peer_id else "unknown"
            self.server.receipt["people"].append({"event": event, "person": person, "ids": ids, "role": role,
                                                  "authorized": user is not None and user == parts[1]})

    def record_artist_response(self, path, query, body, status):
        parts = path.strip("/").split("/")
        account = None
        if len(parts) >= 3 and parts[0].lower() == "audio":
            event, item, ids = "audio", parts[1], []
        elif len(parts) in {3, 4} and parts[0] == "Users" and parts[2] == "Items":
            account = parts[1]
            response = json.loads(body) if status == 200 else {}
            types = query.get("includeitemtypes")
            if len(parts) == 3 and types == "MusicAlbum" and query.get("artistids"):
                event, item = "albums", query["artistids"]
            elif len(parts) == 3 and types == "Audio" and query.get("parentid"):
                event, item = "tracks", query["parentid"]
            elif len(parts) == 4 and isinstance(response, dict) and response.get("Type") in {"MusicArtist", "MusicAlbum", "Audio"}:
                event, item = "details", parts[3]
            else:
                return
            ids = [response["Id"]] if event == "details" else [entry["Id"] for entry in response.get("Items", [])]
        else:
            return
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            user = self.server.viewer_tokens.get(token[1] if token else query.get("api_key"))
            role = "primary" if user == self.server.viewer_id else "peer" if user == self.server.peer_id else "unknown"
            authorized = user is not None and (account is None or user == account)
            self.server.receipt["artists"].append({"event": event, "item": item, "ids": ids, "role": role,
                                                   "authorized": authorized, "status": status})


def make_media(root, sorting, paging, episodes, people, music_videos, music_artists, music_albums, music_songs,
               removal=False, episode_removal=False, show_removal=False, episode_series=False, movie_play=False):
    STUDIOS["make_media"](root, selection=False)
    anchor, = root.glob("media/manual/Paging Resume Movie 00 (2025)/*.nfo")
    anchor.write_text(anchor.read_text().replace("</movie>", f"<genre>{ANCHOR_GENRE}</genre></movie>"))
    source, = root.glob("media/shows/Paging Next Up Series 00 (2025)/Season 01/*S01E01.mp4")
    shows = [PEER_SERIES]
    if sorting:
        shows.extend(name for name in SERIES_DATES if name != ACTOR_SERIES)
    if show_removal:
        shows.extend(SHOW_REMOVAL_TITLES[:-1])
    if paging:
        shows.extend(PAGING_SERIES[:-1])
        movie_source, = root.glob(f"media/movies/{STUDIOS['TARGET']} (2025)/*.mp4")
        for name in PAGING_MOVIES[:-1]:
            folder = root / "media" / "movies" / f"{name} (2025)"
            folder.mkdir()
            os.link(movie_source, folder / f"{name}.mp4")
            plot = f"<plot>{FAVORITE_MOVIE_PLAY_OVERVIEW}</plot>" if movie_play and name == REMOVAL_TITLE else ""
            (folder / f"{name}.nfo").write_text(f"<movie><title>{name}</title><year>2025</year>{plot}</movie>\n")
    for name in shows:
        directory = "private_shows" if show_removal and name == PEER_SERIES else "shows"
        show = root / "media" / directory / f"{name} (2025)"
        season = show / "Season 01"
        season.mkdir(parents=True)
        show_title = SHOW_REMOVAL_TITLE if show_removal and name == PEER_SERIES else name
        synopsis = SHOW_PEER_OVERVIEW if show_title != name else ""
        if episode_series and name == PEER_SERIES:
            synopsis = FAVORITE_PEER_SERIES_OVERVIEW
        overview = f"<plot>{synopsis}</plot>" if synopsis else ""
        (show / "tvshow.nfo").write_text(f"<tvshow><title>{show_title}</title><year>2025</year>{overview}</tvshow>\n")
        target = season / f"{name} S01E01"
        os.link(source, target.with_suffix(".mp4"))
        title = SHARED_EPISODE_TITLE if episodes and name == PEER_SERIES else f"{name} Premiere"
        summary = f"<plot>{PEER_EPISODE_OVERVIEW}</plot>" if episodes and name == PEER_SERIES else ""
        target.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{title}</title>{summary}<season>1</season><episode>1</episode>"
            "<aired>2025-02-01</aired></episodedetails>\n"
        )
    if episode_series:
        parent = source.parent.parent / "tvshow.nfo"
        text = re.sub(r"<plot>.*?</plot>", "", parent.read_text(), flags=re.DOTALL)
        parent.write_text(text.replace("</tvshow>", f"<plot>{FAVORITE_EPISODE_SERIES_OVERVIEW}</plot></tvshow>"))
    if show_removal:
        survivor_nfo = source.parent.parent / "tvshow.nfo"
        original_episode, = source.parent.glob("*S01E02.nfo")
        original_episode.write_text(
            "<episodedetails><title>Paging Next Up Episode 00</title><plot>This is the exact surviving episode bookmark.</plot>"
            "<season>1</season><episode>2</episode><aired>2025-01-02</aired></episodedetails>\n"
        )
        survivor_text = re.sub(r"<plot>.*?</plot>", "", survivor_nfo.read_text(), flags=re.DOTALL)
        survivor_nfo.write_text(survivor_text.replace("</tvshow>", f"<plot>{SHOW_SURVIVOR_OVERVIEW}</plot></tvshow>"))
        second = root / "media" / "shows" / f"{SHOW_REMOVAL_TITLE} (2025)" / "Season 01" / f"{SHOW_REMOVAL_TITLE} S01E02"
        os.link(source, second.with_suffix(".mp4"))
        second.with_suffix(".nfo").write_text(
            "<episodedetails><title>Separate Unfavorited Sibling</title><season>1</season>"
            "<episode>2</episode></episodedetails>\n"
        )
    if removal:
        peer_movie = root / "media" / "private" / f"{REMOVAL_TITLE} Peer (2025)"
        peer_movie.mkdir()
        peer_stem = peer_movie / peer_movie.name
        os.link(source, peer_stem.with_suffix(".mp4"))
        peer_stem.with_suffix(".nfo").write_text(
            f"<movie><title>{REMOVAL_TITLE}</title><year>2025</year><plot>The peer’s separate movie.</plot></movie>\n"
        )
        same_named = root / "media" / "shows" / f"{REMOVAL_TITLE} Series (2025)"
        season = same_named / "Season 01"
        season.mkdir(parents=True)
        (same_named / "tvshow.nfo").write_text(f"<tvshow><title>{REMOVAL_TITLE}</title><year>2025</year></tvshow>\n")
        episode = season / f"{REMOVAL_TITLE} S01E01"
        os.link(source, episode.with_suffix(".mp4"))
        episode.with_suffix(".nfo").write_text(
            "<episodedetails><title>Separate Same-name Series Premiere</title><season>1</season>"
            "<episode>1</episode></episodedetails>\n"
        )
    if people:
        for directory, title, cast in (("movies", STUDIOS["TARGET"], ACTOR_PEOPLE),
                                       ("private", STUDIOS["PEER_PRIVATE"], [PEER_PERSON]),
                                       ("manual", "Paging Resume Movie 03", [NON_FAVORITE_PERSON])):
            nfo, = root.glob(f"media/{directory}/{title} (2025)/*.nfo")
            credits = "".join(f"<actor><name>{person}</name><role>Cast member</role></actor>" for person in cast)
            nfo.write_text(nfo.read_text().replace("</movie>", credits + "</movie>"))
    if episodes:
        last = LAST_REMOVAL_EPISODE_NUMBER if episode_removal else SHARED_EPISODE_NUMBER
        for index in range(3, last + 1):
            title = SHARED_EPISODE_TITLE if index == SHARED_EPISODE_NUMBER else f"Favorite Episode {index:02}"
            overview = ACTOR_EPISODE_OVERVIEW if index == last else f"The authorized favorite at episode {index}."
            aired = date(2025, 1, 1) + timedelta(days=index - 1)
            added = date(2024, 1, 1) + timedelta(days=index - 1)
            target = source.parent / f"{ACTOR_SERIES} S01E{index:02}"
            os.link(source, target.with_suffix(".mp4"))
            target.with_suffix(".nfo").write_text(
                f"<episodedetails><title>{title}</title><plot>{overview}</plot><season>1</season><episode>{index}</episode>"
                f"<aired>{aired}</aired><dateadded>{added} 12:00:00</dateadded></episodedetails>\n"
            )
    if music_videos:
        make_silent_music_videos(root)
    if music_artists or music_albums or music_songs:
        groups = ALBUM_ARTISTS if music_albums or music_songs else ARTIST_NAMES
        make_silent_artist_tracks(root, groups, SONG_TRACK if music_songs else SHARED_TRACK)
    movie_dates = MOVIE_DATES if sorting else reverse_dates(PAGING_MOVIES) if paging else {}
    series_dates = SERIES_DATES if sorting else reverse_dates(PAGING_SERIES) if paging else {}
    for title, added in movie_dates.items():
        nfo, = root.glob(f"media/*/{title} (2025)/*.nfo")
        nfo.write_text(nfo.read_text().replace("</movie>", f"<dateadded>{added} 12:00:00</dateadded></movie>"))
    for title, added in series_dates.items():
        nfo = root / "media" / "shows" / f"{title} (2025)" / "tvshow.nfo"
        nfo.write_text(nfo.read_text().replace("</tvshow>", f"<dateadded>{added} 12:00:00</dateadded></tvshow>"))


def make_silent_music_videos(root):
    primary_clip = root / "primary-silent-pattern.mp4"
    peer_clip = root / "peer-silent-pattern.mp4"
    moving_pattern = ("testsrc2=size=320x180:rate=24:duration=90,"
                      "drawbox=x=118:y=58:w=84:h=64:color=blue:t=fill:enable='lt(mod(t,2),1)',"
                      "drawbox=x=118:y=58:w=84:h=64:color=lime:t=fill:enable='gte(mod(t,2),1)'")
    for output, pattern in ((primary_clip, moving_pattern),
                            (peer_clip, "color=c=purple:size=320x180:rate=24:duration=90")):
        subprocess.run([
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", pattern,
            "-an", "-threads", "2", "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
            "-movflags", "+faststart", str(output),
        ], check=True)
    libraries = (
        ("musicvideos", primary_clip, MUSIC_VIDEO_TITLES + (MUSIC_VIDEO_NONFAVORITE,), ACTOR_VIDEO_OVERVIEW),
        ("private_musicvideos", peer_clip, (SHARED_MUSIC_VIDEO_TITLE,), PEER_VIDEO_OVERVIEW),
    )
    for directory, clip, titles, overview in libraries:
        for index, title in enumerate(titles, start=1):
            folder = root / "media" / directory / title
            folder.mkdir(parents=True)
            media = folder / title
            os.link(clip, media.with_suffix(".mp4"))
            media.with_suffix(".nfo").write_text(
                f"<musicvideo><title>{title}</title><plot>{overview}</plot>"
                f"<dateadded>2024-01-{index:02} 12:00:00</dateadded></musicvideo>\n"
            )


def make_silent_artist_tracks(root, primary_artists, shared_track):
    silence = root / "silence.m4a"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "anullsrc=r=44100:cl=stereo",
        "-t", "90", "-c:a", "aac", "-movflags", "+faststart", str(silence),
    ], check=True)
    for directory, artists in (("music", (*primary_artists, NON_FAVORITE_ARTIST)), ("private_music", (PEER_ARTIST,))):
        for artist in artists:
            album = SHARED_ALBUM if artist in {ACTOR_ARTIST, PEER_ARTIST} else f"{artist} Reference"
            track = shared_track if artist in {ACTOR_ARTIST, PEER_ARTIST} else f"{artist} Silence"
            folder = root / "media" / directory / artist / album
            folder.mkdir(parents=True)
            subprocess.run([
                "ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(silence),
                "-metadata", f"artist={artist}", "-metadata", f"album_artist={artist}", "-metadata", f"album={album}",
                "-metadata", f"title={track}", "-metadata", "track=1", "-c", "copy", "-movflags", "+faststart",
                str(folder / f"01 - {track}.m4a"),
            ], check=True)


def reverse_dates(titles):
    return {name: (date(2020, 6, 1) - timedelta(days=index)).isoformat() for index, name in enumerate(titles)}


def seed(address, sorting, paging, hold, episodes, people, music_videos, music_artists, music_albums, music_songs,
         removal=None, episode_removal=None, show_removal=None, episode_series=None, movie_play=None, episode_play=None,
         typed_library=False):
    stock, password, peer_password, read_bookmark = STUDIOS["seed"](
        address, selection=False, music_videos=music_videos, music_artists=music_artists or music_albums or music_songs,
        private_shows=bool(show_removal),
    )

    def sign_in(name, password, viewer, role):
        client = JELLYFIN(address)
        # Keep the seed client’s server-issued token valid for its independent bookmark readback.
        client.authorization = client.authorization.replace('DeviceId="moonfin-fixture"',
                                                            f'DeviceId="moonfin-favorite-proof-{role}"')
        login = client.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
        assert login["User"]["Id"] == viewer and not login["User"]["Policy"]["IsAdministrator"]
        client.authorization += ', Token="' + login["AccessToken"] + '"'
        return client

    primary = sign_in(stock["username"], password, stock["viewer"], "primary")
    peer = sign_in(stock["peerName"], peer_password, stock["peer"], "peer")
    query_items = GENRES["query_items"]
    for _ in range(25):
        actor_items = {item["Name"]: item["Id"] for item in
                       query_items(primary, stock["viewer"], IncludeItemTypes="Movie,Series")
                       if not (removal and item["Name"] == REMOVAL_TITLE and item["Type"] == "Series")}
        peer_items = {item["Name"]: item["Id"] for item in query_items(peer, stock["peer"], IncludeItemTypes="Movie,Series")}
        if show_removal and SHOW_REMOVAL_TITLE in peer_items:
            peer_items[PEER_SERIES] = peer_items.pop(SHOW_REMOVAL_TITLE)
        actor_titles = (set(SHOW_REMOVAL_TITLES) if show_removal else set(PAGING_MOVIES + PAGING_SERIES)
                        if paging else set(SERIES_DATES) if sorting else {ACTOR_SERIES})
        if actor_titles <= actor_items.keys() and PEER_SERIES in peer_items:
            break
        time.sleep(1)
    else:
        raise RuntimeError(f"The disposable Favorites did not index expected titles: "
                           f"actor missing {sorted(actor_titles - actor_items.keys())}, "
                           f"peer Series indexed {PEER_SERIES in peer_items}.")
    actor_favorites = ((STUDIOS["TARGET"],) + SHOW_REMOVAL_TITLES if show_removal else PAGING_MOVIES + PAGING_SERIES
                       if paging else (*MOVIE_DATES, *SERIES_DATES) if sorting else (STUDIOS["TARGET"], ACTOR_SERIES))
    primary_favorites = [actor_items[title] for title in actor_favorites]
    peer_favorites = [stock["deniedItem"], peer_items[PEER_SERIES]]
    assert set(primary_favorites).isdisjoint(peer_favorites)
    assert stock["deniedItem"] not in actor_items.values() and stock["target"] not in peer_items.values()
    for client, viewer_id, ids in ((primary, stock["viewer"], primary_favorites), (peer, stock["peer"], peer_favorites)):
        for item in ids:
            client.request(f"/UserFavoriteItems/{item}", "POST")
        assert {item["Id"] for item in query_items(client, viewer_id, Filters="IsFavorite",
                                               IncludeItemTypes="Movie,Series")} == set(ids)

    primary_genre = next(genre["Id"] for genre in GENRES["query_genres"](primary, stock["viewer"], "Movie")
                         if genre["Name"] == ANCHOR_GENRE)
    peer_genre = next(genre["Id"] for genre in GENRES["query_genres"](peer, stock["peer"], "Movie")
                      if genre["Name"] == ANCHOR_GENRE)
    stock.update(genre=primary_genre, peerGenre=peer_genre, actorSeries=actor_items[ACTOR_SERIES],
                 peerSeries=peer_favorites[1], primaryFavorites=primary_favorites, peerFavorites=peer_favorites,
                 anchorID=actor_items["Paging Resume Movie 00"])
    assert stock["anchorID"] == peer_items["Paging Resume Movie 00"]

    if episodes:
        actor_series = actor_items[ACTOR_SERIES]
        peer_series = peer_items[PEER_SERIES]
        last = LAST_REMOVAL_EPISODE_NUMBER if episode_removal else SHARED_EPISODE_NUMBER
        for _ in range(35):
            children = {item["IndexNumber"]: item for item in query_items(
                primary, stock["viewer"], IncludeItemTypes="Episode", ParentId=actor_series
            )}
            peer_children = query_items(peer, stock["peer"], IncludeItemTypes="Episode", ParentId=peer_series)
            if set(range(1, last + 1)) <= children.keys() and len(peer_children) == 1:
                break
            time.sleep(1)
        else:
            raise RuntimeError("Stock Jellyfin did not index the separate Favorite Episodes editions.")
        episode_ids = [children[index]["Id"] for index in range(3, last + 1)]
        peer_item, = peer_children
        target, peer_episode = episode_ids[-1], peer_item["Id"]
        shared_episode = children[SHARED_EPISODE_NUMBER]
        assert shared_episode["Id"] != peer_episode and shared_episode["Name"] == peer_item["Name"] == SHARED_EPISODE_TITLE
        assert shared_episode["SeriesId"] == actor_series and peer_item["SeriesId"] == peer_series
        actor_ticks = 0 if episode_play == "play" else stock["ticks"]
        for client, viewer_id, ids, bookmark in ((primary, stock["viewer"], episode_ids, actor_ticks),
                                                  (peer, stock["peer"], [peer_episode], PEER_EPISODE_TICKS)):
            for item in ids:
                client.request(f"/UserFavoriteItems/{item}", "POST")
            if bookmark:
                client.request(f"/UserItems/{ids[-1]}/UserData", "POST", {
                    "PlaybackPositionTicks": bookmark, "LastPlayedDate": "2026-01-10T12:00:00Z",
                })
            active = query_items(client, viewer_id, IncludeItemTypes="Episode", Filters="IsFavorite",
                                 SortBy="DateCreated,SortName", SortOrder="Ascending")
            assert [item["Id"] for item in active] == ids
        actor_details = primary.request(f"/Users/{stock['viewer']}/Items/{target}")
        peer_details = peer.request(f"/Users/{stock['peer']}/Items/{peer_episode}")
        actor_source, = actor_details["MediaSources"]
        peer_source, = peer_details["MediaSources"]
        assert actor_source["Id"] != peer_source["Id"]
        assert actor_details["Overview"] == ACTOR_EPISODE_OVERVIEW and peer_details["Overview"] == PEER_EPISODE_OVERVIEW
        primary_favorites.extend(episode_ids)
        peer_favorites.append(peer_episode)
        stock["episodes"] = {
            "ids": episode_ids, "target": target, "source": actor_source["Id"], "overview": actor_details["Overview"],
            "peer": peer_episode, "peerSource": peer_source["Id"], "peerOverview": peer_details["Overview"],
            "peerTicks": PEER_EPISODE_TICKS, "nonFavorite": children[1]["Id"],
        }
        if episode_play:
            assert actor_details["Type"] == "Episode" and actor_details["SeriesId"] == actor_series
            sibling = episode_ids[-2]
            primary.request(f"/UserItems/{sibling}/UserData", "POST", {
                "PlaybackPositionTicks": FAVORITE_EPISODE_SIBLING_TICKS, "LastPlayedDate": "2026-01-10T12:00:00Z",
            })
            exact = primary.request(f"/UserItems/{target}/UserData")
            sibling_state = primary.request(f"/UserItems/{sibling}/UserData")
            assert exact["IsFavorite"] and not exact["Played"] and exact["PlaybackPositionTicks"] == actor_ticks
            assert sibling_state["IsFavorite"] and not sibling_state["Played"]
            assert sibling_state["PlaybackPositionTicks"] == FAVORITE_EPISODE_SIBLING_TICKS
            stock["episodePlayback"] = {"mode": episode_play, "ticks": actor_ticks, "sibling": sibling}
        if episode_series:
            parent = primary.request(f"/Users/{stock['viewer']}/Items/{actor_series}?Fields=Overview")
            other = peer.request(f"/Users/{stock['peer']}/Items/{peer_series}?Fields=Overview")
            season, children = stock_show_hierarchy(primary, stock["viewer"], actor_series)
            assert parent["Id"] == actor_series and parent["Name"] == ACTOR_SERIES and parent["Type"] == "Series"
            assert other["Id"] == peer_series and other["Name"] == PEER_SERIES and other["Type"] == "Series"
            assert parent["Overview"] == FAVORITE_EPISODE_SERIES_OVERVIEW and other["Overview"] == FAVORITE_PEER_SERIES_OVERVIEW
            assert target in {child["Id"] for child in children}
            stock["episodeSeries"] = {"id": actor_series, "name": ACTOR_SERIES, "overview": parent["Overview"],
                                      "season": season, "peer": peer_series, "denied": episode_series == "denied"}
        if episode_removal:
            selected = shared_episode["Id"]
            neighbor = children[SHARED_EPISODE_NUMBER + 1]["Id"]
            for item, ticks in ((selected, REMOVAL_BOOKMARK), (neighbor, 180_000_000)):
                primary.request(f"/UserItems/{item}/UserData", "POST", {
                    "PlaybackPositionTicks": ticks, "LastPlayedDate": "2026-01-10T12:00:00Z",
                })
            assert episode_ids[REMOVAL_INDEX] == selected
            stock["removal"] = {
                "type": "Episode", "target": selected, "peer": peer_episode, "series": actor_series,
                "name": SHARED_EPISODE_TITLE, "neighbor": neighbor, "refused": episode_removal == "refused",
            }
    if people:
        def indexed_people(client, user, expected):
            for _ in range(35):
                listing = client.request("/Persons?" + urlencode({"UserId": user, "Limit": 100}))
                names = {item["Name"]: item["Id"] for item in listing["Items"]}
                if set(expected) <= names.keys():
                    return names
                time.sleep(1)
            raise RuntimeError("Stock Jellyfin did not index the synthetic authorized cast.")

        actors = indexed_people(primary, stock["viewer"], (*ACTOR_PEOPLE, NON_FAVORITE_PERSON))
        peer_people = indexed_people(peer, stock["peer"], [PEER_PERSON])
        actor_ids = [actors[name] for name in ACTOR_PEOPLE]
        target_person, peer_person = actor_ids[-1], peer_people[PEER_PERSON]
        assert peer_person not in actor_ids
        for client, user, ids, movie in ((primary, stock["viewer"], actor_ids, stock["target"]),
                                        (peer, stock["peer"], [peer_person], stock["deniedItem"])):
            for person in ids:
                client.request(f"/UserFavoriteItems/{person}", "POST")
            scoped = query_items(client, user, Filters="IsFavorite", IncludeItemTypes="Person",
                                 SortBy="SortName", SortOrder="Ascending", Limit=60)
            assert [item["Id"] for item in scoped] == ids
            detail = client.request(f"/Users/{user}/Items/{ids[-1]}")
            assert detail["Id"] == ids[-1] and detail["Type"] == "Person"
            assert [item["Id"] for item in query_items(client, user, PersonIds=ids[-1], Limit=60)] == [movie]
        stock["people"] = {
            "ids": actor_ids, "target": target_person, "name": ACTOR_PEOPLE[-1],
            "peer": peer_person, "peerName": PEER_PERSON, "nonFavorite": actors[NON_FAVORITE_PERSON],
        }

    if music_artists or music_albums or music_songs:
        music_key = "songs" if music_songs else "albums" if music_albums else "artists"
        if music_artists:
            stock[music_key] = seed_artist_favorites(primary, peer, stock)
        else:
            stock[music_key] = seed_paged_audio_favorites(primary, peer, stock, songs=music_songs)
        for client, user, scope in ((primary, stock["viewer"], "primaryLibrary"),
                                    (peer, stock["peer"], "peerLibrary")):
            stock[music_key][scope] = [entry["Id"] for entry in query_items(client, user, Filters="IsFavorite", Limit=60)]

    if music_videos:
        stock["musicVideos"] = seed_music_video_favorites(primary, peer, stock)
        primary_favorites.extend(stock["musicVideos"]["ids"])
        peer_favorites.append(stock["musicVideos"]["peer"])
        for account, user, scope, expected, media in (
            (primary, stock["viewer"], "primaryLibrary", primary_favorites, primary_favorites[:2]),
            (peer, stock["peer"], "peerLibrary", peer_favorites, peer_favorites[:2]),
        ):
            ordinary = query_items(account, user, Filters="IsFavorite", Limit=60)
            ids = [item["Id"] for item in ordinary]
            assert set(ids) in (set(expected), set(media)), (scope, ids)
            stock["musicVideos"][scope] = ids

    if sorting:
        orders = {}
        for kind, dates in (("Movie", MOVIE_DATES), ("Series", SERIES_DATES)):
            expected_names = {
                "name": sorted(dates),
                "oldest": sorted(dates, key=dates.get),
                "newest": sorted(dates, key=dates.get, reverse=True),
            }
            assert len({tuple(titles) for titles in expected_names.values()}) == 3
            orders[kind] = {}
            for name, direction, field in (("name", "Ascending", "SortName"),
                                            ("oldest", "Ascending", "DateCreated,SortName"),
                                            ("newest", "Descending", "DateCreated,SortName")):
                items = query_items(primary, stock["viewer"], Filters="IsFavorite", IncludeItemTypes=kind,
                                    SortBy=field, SortOrder=direction, Limit=18, Fields="DateCreated")
                assert [item["Name"] for item in items] == expected_names[name], (kind, name, items)
                orders[kind][name] = [item["Id"] for item in items]
        stock["orders"] = orders

    if show_removal:
        seed_show_removal(primary, peer, stock, actor_items[SHOW_REMOVAL_TITLE], show_removal)
    if paging:
        pages = {}
        for kind, titles in (("Movie", PAGING_MOVIES), ("Series", PAGING_SERIES)):
            pages[kind] = {}
            for mode, sort, expected in (("name", "SortName", titles),
                                          ("oldest", "DateCreated,SortName", tuple(reversed(titles)))):
                items = query_items(primary, stock["viewer"], Filters="IsFavorite", IncludeItemTypes=kind,
                                    SortBy=sort, SortOrder="Ascending", Limit=60)
                assert tuple(item["Name"] for item in items) == expected, (kind, mode, items)
                pages[kind][mode] = [item["Id"] for item in items]
        stock["pages"] = pages

    if typed_library:
        stock["typedLibrary"] = {
            kind: {
                mode: [item["Id"] for item in query_items(primary, stock["viewer"], Filters="IsFavorite",
                                                           IncludeItemTypes=kind, SortBy=sort, SortOrder=direction, Limit=120)]
                for mode, sort, direction in (("title", "SortName", "Ascending"), ("added", "DateCreated", "Descending"))
            }
            for kind in ("Movie", "Series", "Episode")
        }
        assert len(stock["typedLibrary"]["Movie"]["title"]) > 30
        assert all(stock["typedLibrary"][kind]["title"] for kind in ("Series", "Episode"))
        assert set(stock["typedLibrary"]["Episode"]["title"]) == set(stock["episodes"]["ids"])

    if movie_play:
        target = actor_items[REMOVAL_TITLE]
        assert stock["pages"]["Movie"]["name"][REMOVAL_INDEX] == target != stock["target"]
        peer_target = stock["deniedItem"]
        ticks = FAVORITE_MOVIE_PLAY_BOOKMARK if movie_play == "resume" else 0
        for client, item, bookmark in ((primary, target, ticks), (peer, peer_target, FAVORITE_MOVIE_PEER_BOOKMARK)):
            if bookmark:
                client.request(f"/UserItems/{item}/UserData", "POST", {
                    "PlaybackPositionTicks": bookmark, "LastPlayedDate": "2026-01-10T12:00:00Z",
                })
            state = client.request(f"/UserItems/{item}/UserData")
            assert state["IsFavorite"] and not state["Played"] and state["PlaybackPositionTicks"] == bookmark
        details = primary.request(f"/Users/{stock['viewer']}/Items/{target}")
        source, = details["MediaSources"]
        assert details["Type"] == "Movie" and details["Overview"] == FAVORITE_MOVIE_PLAY_OVERVIEW
        stock["moviePlayback"] = {"mode": movie_play, "target": target, "source": source["Id"],
                                  "overview": details["Overview"], "ticks": ticks,
                                  "peerTicks": FAVORITE_MOVIE_PEER_BOOKMARK}

    if removal:
        target = actor_items[REMOVAL_TITLE]
        peer_movie, = [item for item in query_items(peer, stock["peer"], IncludeItemTypes="Movie")
                       if item["Name"] == REMOVAL_TITLE]
        actor_series, = [item for item in query_items(primary, stock["viewer"], IncludeItemTypes="Series")
                         if item["Name"] == REMOVAL_TITLE]
        peer_target = peer_movie["Id"]
        series_id = actor_series["Id"]
        assert len({target, peer_target, series_id}) == 3
        assert target != stock["target"]
        for client, item, bookmark in ((primary, target, REMOVAL_BOOKMARK), (peer, peer_target, PEER_REMOVAL_BOOKMARK)):
            client.request(f"/UserItems/{item}/UserData", "POST", {
                "PlaybackPositionTicks": bookmark, "LastPlayedDate": "2026-01-10T12:00:00Z",
            })
        primary.request(f"/UserFavoriteItems/{series_id}", "POST")
        peer.request(f"/UserFavoriteItems/{peer_target}", "POST")
        primary_favorites.append(series_id)
        peer_favorites.append(peer_target)
        stock["removal"] = {
            "type": "Movie", "target": target, "peer": peer_target, "series": series_id, "name": REMOVAL_TITLE,
            "ticks": REMOVAL_BOOKMARK, "peerTicks": PEER_REMOVAL_BOOKMARK, "refused": removal == "refused",
        }
        assert stock["pages"]["Movie"]["name"][REMOVAL_INDEX] == target

    def verify():
        item_types = "Movie,Series,Episode" if episodes or show_removal else "Movie,Series,MusicVideo" if music_videos else "Movie,Series"
        if music_artists or music_albums or music_songs:
            music = stock[music_key]
            actor_track = primary.request(f"/UserItems/{music['track']}/UserData")
            peer_track = peer.request(f"/UserItems/{music['peerTrack']}/UserData")
            prior_movie = primary.request(f"/UserItems/{stock['target']}/UserData")
            # Stock Music records a play on session start and keeps a zero resume position for tracks.
            assert actor_track["Played"] and actor_track["PlayCount"] == 1 and actor_track["PlaybackPositionTicks"] == 0
            assert not peer_track["Played"] and peer_track["PlayCount"] == 0 and peer_track["PlaybackPositionTicks"] == 0
            assert prior_movie["PlaybackPositionTicks"] == stock["ticks"]
            kind = {"songs": "Audio", "albums": "MusicAlbum", "artists": "MusicArtist"}[music_key]
            for client, user, ids in ((primary, stock["viewer"], music["ids"]), (peer, stock["peer"], [music["peer"]])):
                actual = query_items(client, user, Filters="IsFavorite", IncludeItemTypes=kind, Limit=60)
                assert {entry["Id"] for entry in actual} == set(ids)
            check = {"trackPlayCount": actor_track["PlayCount"], "storedTrackTicks": actor_track["PlaybackPositionTicks"],
                     "peerTrackPlayCount": peer_track["PlayCount"], "peerTrackTicks": peer_track["PlaybackPositionTicks"],
                     "movieUntouched": True}
            check[{"songs": "songFavoritesUnchanged", "albums": "albumFavoritesUnchanged",
                   "artists": "artistFavoritesUnchanged"}[music_key]] = True
        elif music_videos:
            videos = stock["musicVideos"]
            own = primary.request(f"/UserItems/{videos['target']}/UserData")
            other = peer.request(f"/UserItems/{videos['peer']}/UserData")
            excluded = primary.request(f"/UserItems/{videos['nonFavorite']}/UserData")
            movie = primary.request(f"/UserItems/{stock['target']}/UserData")
            assert not own["Played"] and own["PlaybackPositionTicks"] > stock["ticks"]
            assert not other["Played"] and other["PlaybackPositionTicks"] == PEER_MUSIC_VIDEO_TICKS
            assert not excluded["Played"] and excluded["PlaybackPositionTicks"] == 0
            assert not movie["Played"] and movie["PlaybackPositionTicks"] == stock["ticks"]
            check = {"storedTicks": own["PlaybackPositionTicks"], "peerMusicVideoTicks": other["PlaybackPositionTicks"],
                     "nonFavoriteUntouched": True, "movieUntouched": True}
        elif episodes:
            actor_episode = stock["episodes"]["target"]
            peer_episode = stock["episodes"]["peer"]
            own = primary.request(f"/UserItems/{actor_episode}/UserData")
            peer_progress = peer.request(f"/UserItems/{peer_episode}/UserData")
            cross_actor = primary.request(f"/UserItems/{peer_episode}/UserData")
            cross_peer = peer.request(f"/UserItems/{actor_episode}/UserData")
            excluded = primary.request(f"/UserItems/{stock['episodes']['nonFavorite']}/UserData")
            movie = primary.request(f"/UserItems/{stock['target']}/UserData")
            starting_ticks = stock["episodePlayback"]["ticks"] if episode_play else stock["ticks"]
            assert not own["Played"]
            if typed_library:
                assert own["PlaybackPositionTicks"] == starting_ticks
            else:
                assert own["PlaybackPositionTicks"] > starting_ticks
            assert not peer_progress["Played"] and peer_progress["PlaybackPositionTicks"] == PEER_EPISODE_TICKS
            assert all(not entry["Played"] and entry["PlaybackPositionTicks"] == 0
                       for entry in (cross_actor, cross_peer, excluded))
            assert not movie["Played"] and movie["PlaybackPositionTicks"] == stock["ticks"]
            assert own["IsFavorite"] and peer_progress["IsFavorite"] and not excluded["IsFavorite"]
            check = {"storedTicks": own["PlaybackPositionTicks"], "peerEpisodeTicks": peer_progress["PlaybackPositionTicks"],
                     "crossViewerUntouched": True, "nonFavoriteUntouched": True, "movieUntouched": True}
            if episode_play:
                sibling = primary.request(f"/UserItems/{stock['episodePlayback']['sibling']}/UserData")
                parent = primary.request(f"/UserItems/{stock['actorSeries']}/UserData")
                peer_parent = peer.request(f"/UserItems/{stock['peerSeries']}/UserData")
                assert sibling["IsFavorite"] and not sibling["Played"] and sibling["PlaybackPositionTicks"] == FAVORITE_EPISODE_SIBLING_TICKS
                assert all(entry["IsFavorite"] and not entry["Played"] and entry["PlaybackPositionTicks"] == 0
                           for entry in (parent, peer_parent))
                check.update(siblingTicks=sibling["PlaybackPositionTicks"], parentsUntouched=True)
        elif movie_play:
            picked = stock["moviePlayback"]
            selected = primary.request(f"/UserItems/{picked['target']}/UserData")
            other_movie = primary.request(f"/UserItems/{stock['target']}/UserData")
            show = primary.request(f"/UserItems/{stock['actorSeries']}/UserData")
            peer_title = peer.request(f"/UserItems/{stock['deniedItem']}/UserData")
            assert selected["IsFavorite"] and not selected["Played"] and selected["PlaybackPositionTicks"] > picked["ticks"]
            assert other_movie["IsFavorite"] and not other_movie["Played"] and other_movie["PlaybackPositionTicks"] == stock["ticks"]
            assert show["IsFavorite"] and not show["Played"] and show["PlaybackPositionTicks"] == 0
            assert peer_title["IsFavorite"] and not peer_title["Played"] and peer_title["PlaybackPositionTicks"] == picked["peerTicks"]
            check = {"storedTicks": selected["PlaybackPositionTicks"], "peerMovieTicks": peer_title["PlaybackPositionTicks"],
                     "otherMovieUntouched": True, "otherTypeUntouched": True}
        elif show_removal:
            check = verify_show_removal(primary, peer, stock)
        elif hold:
            target = primary.request(f"/UserItems/{stock['target']}/UserData")
            assert not target["Played"] and target["PlaybackPositionTicks"] == stock["ticks"]
            check = {"storedTicks": target["PlaybackPositionTicks"]}
        else:
            check = read_bookmark()
        if people:
            for client, viewer_id, ids in ((primary, stock["viewer"], stock["people"]["ids"]),
                                           (peer, stock["peer"], [stock["people"]["peer"]])):
                favorites = query_items(client, viewer_id, Filters="IsFavorite", IncludeItemTypes="Person",
                                        SortBy="SortName", SortOrder="Ascending", Limit=60)
                assert [item["Id"] for item in favorites] == ids
                ordinary = query_items(client, viewer_id, Filters="IsFavorite", Limit=60)
                assert all(item["Type"] != "Person" for item in ordinary)
            check["personFavoritesUnchanged"] = True
        for client, viewer_id, ids in ((primary, stock["viewer"], primary_favorites), (peer, stock["peer"], peer_favorites)):
            data = query_items(client, viewer_id, Filters="IsFavorite", IncludeItemTypes=item_types,
                               **({"Limit": 120} if typed_library else {}))
            removed = {stock["removal"]["target"]} if (removal or episode_removal or show_removal) and viewer_id == stock["viewer"] else set()
            assert {item["Id"] for item in data} == set(ids) - removed
        if episode_removal:
            operation = stock["removal"]
            removed = primary.request(f"/UserItems/{operation['target']}/UserData")
            parent = primary.request(f"/UserItems/{operation['series']}/UserData")
            neighbor = primary.request(f"/UserItems/{operation['neighbor']}/UserData")
            cross_viewer = peer.request(f"/UserItems/{operation['target']}/UserData")
            assert not removed["IsFavorite"] and not removed["Played"] and removed["PlaybackPositionTicks"] == REMOVAL_BOOKMARK
            assert parent["IsFavorite"] and not parent["Played"] and parent["PlaybackPositionTicks"] == 0
            assert neighbor["IsFavorite"] and not neighbor["Played"] and neighbor["PlaybackPositionTicks"] == 180_000_000
            assert not cross_viewer["IsFavorite"] and not cross_viewer["Played"] and cross_viewer["PlaybackPositionTicks"] == 0
            assert peer_progress["IsFavorite"]
            return {**check, "removedFavorite": removed["IsFavorite"], "removedEpisodeTicks": removed["PlaybackPositionTicks"],
                    "removedEpisodePlayed": removed["Played"], "parentFavorite": parent["IsFavorite"],
                    "neighborFavorite": neighbor["IsFavorite"], "neighborTicks": neighbor["PlaybackPositionTicks"],
                    "sameNamePeerFavorite": peer_progress["IsFavorite"]}
        if removal:
            operation = stock["removal"]
            removed = primary.request(f"/UserItems/{operation['target']}/UserData")
            neighbor = peer.request(f"/UserItems/{operation['peer']}/UserData")
            same_named = primary.request(f"/UserItems/{operation['series']}/UserData")
            assert not removed["IsFavorite"] and not removed["Played"] and removed["PlaybackPositionTicks"] == REMOVAL_BOOKMARK
            assert neighbor["IsFavorite"] and not neighbor["Played"] and neighbor["PlaybackPositionTicks"] == PEER_REMOVAL_BOOKMARK
            assert same_named["IsFavorite"] and not same_named["Played"] and same_named["PlaybackPositionTicks"] == 0
            return {**check, "removedFavorite": removed["IsFavorite"], "removedMovieTicks": removed["PlaybackPositionTicks"],
                    "removedMoviePlayed": removed["Played"], "peerFavorite": neighbor["IsFavorite"],
                    "peerTicks": neighbor["PlaybackPositionTicks"], "sameNameSeriesFavorite": same_named["IsFavorite"]}
        return {**check, "primaryFavoritesUnchanged": not show_removal, "peerFavoritesUnchanged": True}

    return stock, password, peer_password, verify


def stock_show_hierarchy(client, viewer, show):
    seasons = client.request(f"/Shows/{show}/Seasons?" + urlencode({"UserId": viewer}))["Items"]
    season, = seasons
    episodes = client.request(f"/Shows/{show}/Episodes?" +
                              urlencode({"UserId": viewer, "SeasonId": season["Id"], "Fields": "Overview"}))["Items"]
    return season["Id"], episodes


def seed_show_removal(primary, peer, stock, selected, mode):
    viewer, peer_viewer = stock["viewer"], stock["peer"]
    survivor, peer_show = stock["actorSeries"], stock["peerSeries"]
    assert len({selected, survivor, peer_show}) == 3
    actor_titles = GENRES["query_items"](primary, viewer, IncludeItemTypes="Series", Filters="IsFavorite",
                                       SortBy="SortName", SortOrder="Ascending", Limit=60)
    assert tuple(item["Name"] for item in actor_titles) == SHOW_REMOVAL_TITLES
    assert actor_titles[REMOVAL_INDEX]["Id"] == selected and actor_titles[-1]["Id"] == survivor
    stock["pages"] = {"Series": {"name": [item["Id"] for item in actor_titles]}}
    peer_shows = GENRES["query_items"](peer, peer_viewer, IncludeItemTypes="Series")
    assert [(item["Id"], item["Name"]) for item in peer_shows] == [(peer_show, SHOW_REMOVAL_TITLE)]
    assert peer_show not in {item["Id"] for item in GENRES["query_items"](primary, viewer, IncludeItemTypes="Series")}

    _, removed_children = stock_show_hierarchy(primary, viewer, selected)
    _, peer_children = stock_show_hierarchy(peer, peer_viewer, peer_show)
    season, surviving_children = stock_show_hierarchy(primary, viewer, survivor)
    saved_child, unstarred_child = removed_children
    peer_child, = peer_children
    _, original = surviving_children
    for client, episode, ticks in ((primary, saved_child, REMOVAL_BOOKMARK), (primary, unstarred_child, 180_000_000),
                                    (peer, peer_child, PEER_REMOVAL_BOOKMARK), (primary, original, stock["ticks"])):
        client.request(f"/UserItems/{episode['Id']}/UserData", "POST", {
            "PlaybackPositionTicks": ticks, "LastPlayedDate": "2026-01-10T12:00:00Z",
        })
    for client, episode, account in ((primary, saved_child, "primaryFavorites"), (peer, peer_child, "peerFavorites")):
        client.request(f"/UserFavoriteItems/{episode['Id']}", "POST")
        stock[account].append(episode["Id"])
    detail = primary.request(f"/Users/{viewer}/Items/{original['Id']}?Fields=MediaSources,Overview")
    source, = detail["MediaSources"]
    stock["showRemoval"] = {
        "show": survivor, "showOverview": SHOW_SURVIVOR_OVERVIEW, "season": season,
        "episodes": [episode["Id"] for episode in surviving_children], "episode": original["Id"],
        "episodeOverview": detail["Overview"], "source": source["Id"],
        "savedChild": saved_child["Id"], "unstarredChild": unstarred_child["Id"], "peerChild": peer_child["Id"],
    }
    stock["removal"] = {
        "type": "Series", "target": selected, "peer": peer_show, "series": survivor, "name": SHOW_REMOVAL_TITLE,
        "refused": mode == "refused",
    }


def verify_show_removal(primary, peer, stock):
    operation, hierarchy = stock["removal"], stock["showRemoval"]
    expected = (
        (primary, operation["target"], False, 0),
        (primary, hierarchy["savedChild"], True, REMOVAL_BOOKMARK),
        (primary, hierarchy["unstarredChild"], False, 180_000_000),
        (primary, stock["target"], True, stock["ticks"]),
        (peer, operation["peer"], True, 0),
        (peer, hierarchy["peerChild"], True, PEER_REMOVAL_BOOKMARK),
    )
    for client, item, favorite, ticks in expected:
        data = client.request(f"/UserItems/{item}/UserData")
        assert data["IsFavorite"] == favorite and not data["Played"] and data["PlaybackPositionTicks"] == ticks
    original = primary.request(f"/UserItems/{hierarchy['episode']}/UserData")
    assert not original["Played"] and original["PlaybackPositionTicks"] > stock["ticks"]
    return {"storedTicks": original["PlaybackPositionTicks"], "savedChildFavorite": True,
            "savedChildTicks": REMOVAL_BOOKMARK, "unstarredChildTicks": 180_000_000, "sameNamePeerFavorite": True,
            "peerChildTicks": PEER_REMOVAL_BOOKMARK, "otherTypesAndViewerUnchanged": True}


def seed_music_video_favorites(primary, peer, stock):
    listing = GENRES["query_items"]
    actor_user, peer_user = stock["viewer"], stock["peer"]
    expected = set(MUSIC_VIDEO_TITLES) | {MUSIC_VIDEO_NONFAVORITE}
    for _ in range(35):
        actor_videos = {item["Name"]: item for item in listing(primary, actor_user, IncludeItemTypes="MusicVideo")}
        peer_videos = {item["Name"]: item for item in listing(peer, peer_user, IncludeItemTypes="MusicVideo")}
        if actor_videos.keys() == expected and peer_videos.keys() == {SHARED_MUSIC_VIDEO_TITLE}:
            break
        time.sleep(1)
    else:
        raise RuntimeError(f"Stock MusicVideo indexing did not match the isolated libraries: "
                           f"{list(actor_videos)} and {list(peer_videos)}")
    actor = actor_videos[SHARED_MUSIC_VIDEO_TITLE]
    other = peer_videos[SHARED_MUSIC_VIDEO_TITLE]
    assert actor["Type"] == other["Type"] == "MusicVideo" and actor["Id"] != other["Id"]
    actor_ids = [actor_videos[title]["Id"] for title in MUSIC_VIDEO_TITLES]
    assert other["Id"] not in {item["Id"] for item in actor_videos.values()}
    for account, user, ids, order, ticks in ((primary, actor_user, actor_ids, "DateCreated,SortName", stock["ticks"]),
                                             (peer, peer_user, [other["Id"]], "SortName", PEER_MUSIC_VIDEO_TICKS)):
        for item in ids:
            account.request(f"/UserFavoriteItems/{item}", "POST")
        account.request(f"/UserItems/{ids[-1]}/UserData", "POST",
                        {"PlaybackPositionTicks": ticks, "LastPlayedDate": "2026-01-10T12:00:00Z"})
        favorites = listing(account, user, Filters="IsFavorite", IncludeItemTypes="MusicVideo",
                            SortBy=order, SortOrder="Ascending", Limit=60)
        assert [item["Id"] for item in favorites] == ids
    actor_details = primary.request(f"/Users/{actor_user}/Items/{actor['Id']}")
    peer_details = peer.request(f"/Users/{peer_user}/Items/{other['Id']}")
    actor_source, = actor_details["MediaSources"]
    peer_source, = peer_details["MediaSources"]
    assert actor_source["Id"] != peer_source["Id"]
    assert actor_details["Overview"] == ACTOR_VIDEO_OVERVIEW and peer_details["Overview"] == PEER_VIDEO_OVERVIEW
    for source in (actor_source, peer_source):
        assert [stream["Type"] for stream in source["MediaStreams"]] == ["Video"]
    return {
        "ids": actor_ids, "target": actor["Id"], "source": actor_source["Id"], "overview": actor_details["Overview"],
        "peer": other["Id"], "peerSource": peer_source["Id"], "peerOverview": peer_details["Overview"],
        "nonFavorite": actor_videos[MUSIC_VIDEO_NONFAVORITE]["Id"],
    }


def seed_artist_favorites(primary, peer, stock):
    listing = GENRES["query_items"]
    actor_user, peer_user = stock["viewer"], stock["peer"]
    for _ in range(45):
        actor_artists = {item["Name"]: item for item in listing(primary, actor_user, IncludeItemTypes="MusicArtist")}
        peer_artists = {item["Name"]: item for item in listing(peer, peer_user, IncludeItemTypes="MusicArtist")}
        if actor_artists.keys() == {*ARTIST_NAMES, NON_FAVORITE_ARTIST} and peer_artists.keys() == {PEER_ARTIST}:
            break
        time.sleep(1)
    else:
        raise RuntimeError(f"Stock typed MusicArtist results differ: {list(actor_artists)} and {list(peer_artists)}")
    ids = [actor_artists[name]["Id"] for name in ARTIST_NAMES]
    other = peer_artists[PEER_ARTIST]["Id"]
    assert other not in {artist["Id"] for artist in actor_artists.values()}
    found = []
    for client, user, favorites, direction in ((primary, actor_user, ids, "Descending"),
                                               (peer, peer_user, [other], "Ascending")):
        for item in favorites:
            client.request(f"/UserFavoriteItems/{item}", "POST")
        artists = listing(client, user, IncludeItemTypes="MusicArtist", Filters="IsFavorite",
                          SortBy="SortName", SortOrder=direction, Limit=60)
        assert [entry["Id"] for entry in artists] == favorites
        artist = client.request(f"/Users/{user}/Items/{favorites[-1]}")
        assert artist["Id"] == favorites[-1] and artist["Type"] == "MusicArtist"
        album, = listing(client, user, IncludeItemTypes="MusicAlbum", ArtistIds=artist["Id"])
        track, = listing(client, user, IncludeItemTypes="Audio", ParentId=album["Id"], Fields="MediaSources")
        assert album["Name"] == SHARED_ALBUM and track["Name"] == SHARED_TRACK
        source, = track["MediaSources"]
        assert [stream["Type"] for stream in source["MediaStreams"]] == ["Audio"]
        found.append((album["Id"], track["Id"], source["Id"]))
    (album, track, source), (peer_album, peer_track, peer_source) = found
    assert album != peer_album and track != peer_track and source != peer_source
    return {"ids": ids, "target": ids[-1], "name": ACTOR_ARTIST, "peer": other, "peerName": PEER_ARTIST,
            "album": album, "track": track, "source": source, "peerAlbum": peer_album, "peerTrack": peer_track,
            "albumName": SHARED_ALBUM, "trackName": SHARED_TRACK, "nonFavorite": actor_artists[NON_FAVORITE_ARTIST]["Id"]}


def seed_paged_audio_favorites(primary, peer, stock, *, songs):
    listing = GENRES["query_items"]
    actor_user, peer_user = stock["viewer"], stock["peer"]
    kind, target_name, suffix = ("Audio", SONG_TRACK, "Silence") if songs else ("MusicAlbum", SHARED_ALBUM, "Reference")
    favorite_names = sorted([target_name, *(f"{artist} {suffix}" for artist in ALBUM_ARTISTS if artist != ACTOR_ARTIST)],
                            reverse=True)
    excluded = f"{NON_FAVORITE_ARTIST} {suffix}"
    for _ in range(45):
        actor_items = {item["Name"]: item for item in listing(primary, actor_user, IncludeItemTypes=kind)}
        peer_items = {item["Name"]: item for item in listing(peer, peer_user, IncludeItemTypes=kind)}
        if actor_items.keys() == {*favorite_names, excluded} and peer_items.keys() == {target_name}:
            break
        time.sleep(1)
    else:
        raise RuntimeError(f"Stock typed {kind} results differ: {list(actor_items)} and {list(peer_items)}")
    ids = [actor_items[name]["Id"] for name in favorite_names]
    target, other = actor_items[target_name]["Id"], peer_items[target_name]["Id"]
    assert ids[-1] == target and other not in {item["Id"] for item in actor_items.values()}
    selected = []
    for client, user, favorites, direction in ((primary, actor_user, ids, "Descending"),
                                               (peer, peer_user, [other], "Ascending")):
        for item in favorites:
            client.request(f"/UserFavoriteItems/{item}", "POST")
        items = listing(client, user, IncludeItemTypes=kind, Filters="IsFavorite",
                        SortBy="SortName", SortOrder=direction, Limit=60)
        assert [entry["Id"] for entry in items] == favorites
        entry = client.request(f"/Users/{user}/Items/{favorites[-1]}?Fields=MediaSources")
        assert entry["Type"] == kind and entry["Name"] == target_name
        if songs:
            track = entry
        else:
            track, = listing(client, user, IncludeItemTypes="Audio", ParentId=entry["Id"], Fields="MediaSources")
        source, = track["MediaSources"]
        assert track["Type"] == "Audio" and track["Name"] == (SONG_TRACK if songs else SHARED_TRACK)
        assert [stream["Type"] for stream in source["MediaStreams"]] == ["Audio"]
        selected.append((track["Id"], source["Id"]))
    (track, source), (peer_track, peer_source) = selected
    assert track != peer_track and source != peer_source
    return {"ids": ids, "target": target, "peer": other, "albumName": SHARED_ALBUM,
            "trackName": SONG_TRACK if songs else SHARED_TRACK, "name": ACTOR_ARTIST,
            "peerName": PEER_ARTIST, "track": track, "peerTrack": peer_track, "source": source,
            "nonFavorite": actor_items[excluded]["Id"]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated Apple TV simulator ID.")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--sort", action="store_true", help="Verify native Favorites row field and direction.")
    modes.add_argument("--paging", action="store_true", help="Verify the focus-triggered typed Favorites continuation.")
    modes.add_argument("--library-types", action="store_true", help="Verify Siri media types and stale paging in the Favorites library.")
    modes.add_argument("--movie-play", choices=("resume", "play"), help="Verify exact contextual playback on a paged Favorite Movie.")
    modes.add_argument("--remove", choices=("accept", "refused"), help="Verify the exact local Favorite Movies removal.")
    modes.add_argument("--show-remove", choices=("accept", "refused"), help="Verify the exact local Favorite Shows removal.")
    modes.add_argument("--episode-remove", choices=("accept", "refused"), help="Verify the exact local Favorite Episodes removal.")
    modes.add_argument("--episodes", action="store_true", help="Verify exact Favorite Episodes and same-title viewer isolation.")
    modes.add_argument("--episode-play", choices=("resume", "play"), help="Verify exact contextual playback on a paged Favorite Episode.")
    modes.add_argument("--episode-series", choices=("accept", "denied"), help="Verify the exact Series route from a paged Favorite Episode.")
    modes.add_argument("--people", action="store_true", help="Verify exact Favorite People and authorized filmography.")
    modes.add_argument("--songs", action="store_true", help="Verify Favorite Songs continuation and exact silent playback.")
    modes.add_argument("--albums", action="store_true", help="Verify Favorite Albums continuation and scoped silent audio.")
    modes.add_argument("--artists", action="store_true", help="Verify exact Favorite Artists and authorized silent audio.")
    modes.add_argument("--music-videos", action="store_true", help="Verify exact Favorite Music Videos and silent moving playback.")
    parser.add_argument("--hold", action="store_true", help="Hold the first genuine Movie continuation while changing sort.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.hold and not args.paging:
        parser.error("--hold requires --paging.")
    paging = bool(args.paging or args.remove or args.movie_play or args.library_types)
    episode_series = args.episode_series or ("accept" if args.episode_play else None)
    episodes = args.episodes or args.library_types or bool(args.episode_remove or episode_series)
    hold = args.hold or args.library_types
    test = (TYPED_LIBRARY_UI if args.library_types else MOVIE_PLAY_UI if args.movie_play else EPISODE_PLAY_UI if args.episode_play else EPISODE_SERIES_UI if args.episode_series else SHOW_REMOVAL_UI if args.show_remove else REMOVAL_UI if args.remove else EPISODE_REMOVAL_UI if args.episode_remove else SONGS_UI if args.songs else ALBUMS_UI if args.albums else ARTISTS_UI if args.artists else MUSIC_VIDEOS_UI if args.music_videos else PEOPLE_UI if args.people else EPISODES_UI if args.episodes else HELD_UI if args.hold
            else PAGING_UI if args.paging else SORT_UI if args.sort else UI)
    with TemporaryDirectory(prefix="moonfin-stock-jellyfin-favorite-rows-") as temporary:
        root = Path(temporary)
        for part in ("media", "config", "cache"):
            (root / part).mkdir()
        make_media(root, args.sort, paging, episodes, args.people, args.music_videos, args.artists, args.albums, args.songs,
                   removal=bool(args.remove), episode_removal=bool(args.episode_remove), show_removal=bool(args.show_remove),
                   episode_series=bool(episode_series), movie_play=bool(args.movie_play))
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-tv-favorite-rows",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            if args.library_types:
                print(f"Favorites fixture container={container} stockPort={urlsplit(address).port}", flush=True)
            stock, password, peer_password, verify = seed(address, args.sort, paging, hold, episodes, args.people,
                                                          args.music_videos, args.artists, args.albums, args.songs,
                                                          removal=args.remove, episode_removal=args.episode_remove, show_removal=args.show_remove,
                                                          episode_series=episode_series, movie_play=args.movie_play,
                                                          episode_play=args.episode_play, typed_library=args.library_types)
            with ThreadingHTTPServer(("127.0.0.1", 0), FavoritesRelay) as relay:
                if args.library_types:
                    print(f"Favorites fixture relayPort={relay.server_port}", flush=True)
                relay.upstream, relay.fixture_key = urlsplit(address), secrets.token_urlsafe(24)
                relay.viewer_id, relay.peer_id = stock["viewer"], stock["peer"]
                relay.tokens, relay.viewer_tokens = set(), {}
                relay.lock = Lock()
                relay.released = Event()
                relay.holds_page = hold
                relay.held_page_offset = 30 if args.library_types else 15
                removal = stock.get("removal", {})
                relay.refuse_first_removal = removal.get("refused", False)
                relay.removal_item = removal.get("target")
                relay.removal_type = removal.get("type")
                relay.removal_path = f"/UserFavoriteItems/{relay.removal_item}" if relay.removal_item else None
                relay.episode_series = stock.get("episodeSeries")
                relay.records_people = args.people
                relay.records_artists = args.artists or args.albums or args.songs
                relay.receipt = {key: [] for key in ("catalog", "favorites", "people", "artists", "transport",
                                                        "edl", "details", "shelves", "writes", "removalFlow", "showHierarchy", "episodeSeries")}
                relay.receipt.update(held=False, heldChunks=0, released=False, heldConnectionClosed=False)
                if args.library_types:
                    relay.receipt.update(fixtureContainer=container, fixtureStockPort=urlsplit(address).port,
                                         fixtureRelayPort=relay.server_port)
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                values = {
                    "URL": f"http://127.0.0.1:{relay.server_port}", "KEY": relay.fixture_key,
                    "PASSWORD": password, "PEER_PASSWORD": peer_password, "STOCK": json.dumps(stock),
                    "TYPED_LIBRARY": "1" if args.library_types else "",
                }
                environment = dict(os.environ, **{f"TEST_RUNNER_MOONFIN_TV_FAVORITE_ROWS_{key}": value for key, value in values.items()})
                readback = {}
                try:
                    status = subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNativeTV",
                        "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data.resolve()),
                        "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO",
                        "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                        "-only-testing:" + HOST, "-only-testing:" + test,
                    ], env=environment).returncode
                    if status == 0:
                        report = json.loads(subprocess.check_output([
                            "xcrun", "xcresulttool", "get", "test-results", "summary",
                            "--path", str(args.result_bundle.resolve()),
                        ]))
                        assert (report["passedTests"], report["failedTests"], report["skippedTests"]) == (2, 0, 0)
                        readback = verify()
                finally:
                    with relay.lock:
                        args.receipt.write_text(json.dumps({"stock": stock, "readback": readback, **relay.receipt}, indent=2) + "\n")
                    relay.released.set()
                    relay.shutdown()
                    thread.join()
        finally:
            subprocess.check_output(["docker", "stop", container])
    return status


if __name__ == "__main__":
    raise SystemExit(main())
