#!/usr/bin/env python3
"""Serve authenticated Jellyfin-compatible federated and library search fixtures."""

import argparse
import base64
import json
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Event, Lock
from urllib.parse import parse_qs, urlsplit


class FixtureHandler(BaseHTTPRequestHandler):
    people_ready = Event()
    latest_paging = False
    latest_visibility = False
    library_navigation = False
    latest_visibility_lock = Lock()
    latest_visibility_config = {
        "LatestItemsExcludes": [], "MyMediaExcludes": ["archive"],
        "OrderedViews": ["primary", "secondary", "archive", "playlists"],
        "FutureSetting": {"retain": True},
    }
    home_genres = False
    home_studios = False
    title_studios = False
    recently_released = False
    home_genre_artwork = False
    genre_artwork_requests = set()
    genre_artwork_lock = Lock()
    genre_png = base64.b64decode(
        "iVBORw0KGgoAAAANSUhEUgAAACAAAAAwCAIAAAD/zu84AAAAL0lEQVR4nO3NQQkAAAgEsGtlGBua0hQ+hMH+S/WcikAgEAgEAoFAIBAIBAKB4FOwEoVoagzW84YAAAAASUVORK5CYII="
    )
    library_filters = False
    library_alphabet = False
    merged_library_alphabet = False
    merged_alphabet_pending = Event()
    merged_alphabet_released = Event()
    year_facets = False
    content_rating_facets = False
    language_facets = False
    tag_facets = False
    genre_facets = False
    quality_filters = False
    feature_filters = False
    video_source_filters = False
    series_status_filter = False
    my_rating_filter = False
    last_played_sort = False
    runtime_sort = False
    critic_sort = False
    trailer_fallback = False
    personal_rating = False
    search_games = False
    requests_first_search = False
    combined_home_activity = False
    home_activity_paging = False
    home_next_up_cutoff = False
    next_up_cutoff_requests = []
    next_up_cutoff_lock = Lock()
    next_up_cutoff_hold = Event()
    next_up_cutoff_held = Event()
    next_up_cutoff_release = Event()
    next_up_cutoff_finished = Event()
    activity_paging_lock = Lock()
    activity_paging_requests = []
    activity_paging_pending = Event()
    activity_paging_release = Event()
    requests_first_lock = Lock()
    requests_first_pending = {key: Event() for key in ("request", "manual", "stale")}
    requests_first_release = {key: Event() for key in ("request", "manual", "stale")}
    requests_first_searches = []
    requests_first_details = []
    requests_first_mutations = []
    jellyfin_search_groups = False
    search_group_requests = []
    search_group_lock = Lock()
    search_group_pending = {name: Event() for name in ("stale", "profile")}
    search_group_release = {name: Event() for name in ("stale", "profile")}
    seasonal_home = False
    seasonal_suggestions = False
    seasonal_legacy_imdb = False
    media_bar_logo = False
    media_bar_layout = False
    media_bar_sources = False
    home_row_images = False
    home_row_image_sync = False
    home_row_image_sync_lock = Lock()
    home_row_image_settings = {
        "lastUpdated": 11,
        "global": {"homeRowImageTypes": "latestmedia:thumb,nextup:poster,otherrow:future"},
        "mobile": {"homeSections": [{"id": "preserve-home-row", "enabled": False}],
                   "homeImageTypeContinueWatching": "poster"},
        "tv": {"homeRowImageTypes": "latestmedia:poster"}
    }
    seasonal_seerr_authorized = False
    seasonal_seerr_blocked = False
    seasonal_seerr_details = []
    seasonal_imdb_queries = []
    seasonal_movie_requests = []
    rating = None

    def do_GET(self):
        if self.home_next_up_cutoff and self.path.startswith("/next-up-cutoff/"):
            control = self.path.rsplit("/", 1)[-1]
            if control == "state":
                with self.next_up_cutoff_lock:
                    self.reply({"requests": self.next_up_cutoff_requests, "held": self.next_up_cutoff_held.is_set(),
                                "finished": self.next_up_cutoff_finished.is_set()})
            elif control == "hold":
                self.next_up_cutoff_hold.set()
                self.reply({})
            elif control == "release":
                self.next_up_cutoff_release.set()
                self.reply({})
            else:
                self.send_error(404)
            return
        if self.home_activity_paging and self.path.startswith("/activity-paging/"):
            tail = self.path.split("/")[-1]
            if tail == "state":
                with self.activity_paging_lock:
                    self.reply({"requests": self.activity_paging_requests, "held": self.activity_paging_pending.is_set()})
            elif tail == "release":
                self.activity_paging_release.set()
                self.reply({"released": True})
            else:
                self.send_error(404)
            return
        if self.requests_first_search and self.path.startswith("/requests-first/"):
            self.requests_first_control()
            return
        if self.jellyfin_search_groups and self.path.startswith("/group-search/"):
            self.search_group_control()
            return
        if self.merged_library_alphabet and self.path == "/merged-alphabet/pending":
            self.reply(self.merged_alphabet_pending.is_set())
            return
        if self.merged_library_alphabet and self.path == "/merged-alphabet/release":
            self.merged_alphabet_released.set()
            self.reply({})
            return
        if self.path == "/release-people":
            self.people_ready.set()
            self.reply({})
            return
        if self.seasonal_suggestions and self.path == "/seasonal-fixture/state":
            self.reply({"details": self.seasonal_seerr_details, "requests": self.seasonal_movie_requests,
                        "searches": self.seasonal_imdb_queries})
            return
        if self.home_genre_artwork and self.path == "/genre-artwork-requests":
            with self.genre_artwork_lock:
                self.reply(sorted(self.genre_artwork_requests))
            return
        target = self.target()
        if target is None:
            return
        server, path, query = target
        if path == "/System/Info/Public":
            self.reply({"ServerName": f"{server.title()} Fixture"})
            return
        if (self.language_facets or self.combined_home_activity) and server in ("alpha", "beta") and path == "/Users/Public":
            self.reply([{"Id": "fixture", "Name": "fixture-viewer", "HasPassword": False}])
            return
        if self.home_row_images and server == "scope" and path.startswith("/Items/row-art/Images/"):
            image_type = path.rsplit("/", 1)[1]
            tag = {"Primary": "row-poster", "Banner": "row-banner", "Thumb": "row-thumb"}.get(image_type)
            if not tag or query.get("ApiKey") != ["scope-fixture-token"] or query.get("tag") != [tag]:
                self.send_error(422)
                return
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(self.genre_png)))
            self.end_headers()
            self.wfile.write(self.genre_png)
            return
        if (self.media_bar_sources and server == "scope" and path.startswith("/Items/media-source-")
                and "/Images/" in path):
            item_id = path.split("/")[2]
            if (not path.endswith("/Images/Backdrop/0") or query.get("ApiKey") != ["scope-fixture-token"]
                    or query.get("tag") != [f"{item_id}-art"] or query.get("maxWidth") != ["1200"]):
                self.send_error(422)
                return
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(self.genre_png)))
            self.end_headers()
            self.wfile.write(self.genre_png)
            return
        if self.media_bar_layout and server == "scope" and path in (
                "/Items/gallery-first/Images/Backdrop/0", "/Items/gallery-next/Images/Backdrop/0"):
            item_id = path.split("/")[2]
            if (query.get("ApiKey") != ["scope-fixture-token"] or query.get("tag") != [f"{item_id}-art"]
                    or query.get("maxWidth") != ["1200"]):
                self.send_error(422)
                return
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(self.genre_png)))
            self.end_headers()
            self.wfile.write(self.genre_png)
            return
        if self.media_bar_logo and server == "scope" and path == "/Items/regular-home/Images/Logo":
            if (query.get("ApiKey") != ["scope-fixture-token"] or query.get("tag") != ["fixture-title-logo"]
                    or query.get("maxWidth") != ["600"]):
                self.send_error(422)
                return
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(self.genre_png)))
            self.end_headers()
            self.wfile.write(self.genre_png)
            return
        if self.home_genre_artwork and path.endswith("/Images/Primary"):
            if self.serve_genre_artwork(server, path, query):
                return
        if self.home_studios and path.startswith("/Items/orion-studio/Images/"):
            image_type = "Thumb" if server == "alpha" else "Primary"
            if (server not in ("alpha", "beta") or path != f"/Items/orion-studio/Images/{image_type}"
                    or query.get("ApiKey") != [f"{server}-fixture-token"]
                    or query.get("tag") != [f"{server}-studio-art"]):
                self.send_error(422)
            else:
                self.send_response(200)
                self.send_header("Content-Type", "image/png")
                self.send_header("Content-Length", str(len(self.genre_png)))
                self.end_headers()
                self.wfile.write(self.genre_png)
            return
        if not self.authorized(server):
            return
        if self.home_next_up_cutoff and self.serve_home_next_up_cutoff(server, path, query):
            return
        if self.media_bar_sources and server == "scope" and self.serve_media_bar_source(path, query):
            return
        if self.home_activity_paging and self.serve_home_activity_paging(server, path, query):
            return
        if self.combined_home_activity and self.serve_combined_home_activity(server, path):
            return
        if path == "/Moonfin/Pin":
            self.reply({"enabled": server == "alpha"})
        elif self.home_row_image_sync and server == "scope" and path == "/Moonfin/Ping":
            self.reply({"installed": True, "settingsSyncEnabled": True})
        elif self.home_row_image_sync and server == "scope" and path == "/Moonfin/Settings":
            with self.home_row_image_sync_lock:
                self.reply(self.home_row_image_settings)
        elif self.home_row_image_sync and server == "scope" and path == "/Moonfin/Settings/Resolved/mobile":
            with self.home_row_image_sync_lock:
                settings = self.home_row_image_settings
                self.reply({**settings["global"], **settings["mobile"]})
        elif self.seasonal_home and server == "scope" and path == "/Moonfin/Ping":
            self.reply({"installed": True, "settingsSyncEnabled": True})
        elif self.seasonal_home and server == "scope" and path == "/Moonfin/Seasonal/Row":
            if query == {"country": ["ZZ"], "allYear": ["true"]}:
                self.send_error(404)
            elif query == {"country": ["CA"], "allYear": ["true"]}:
                suggestions = [{"id": 91, "name": "Wrong External Title", "providerIds": {"Tmdb": "91"}}]
                if self.seasonal_legacy_imdb:
                    suggestions.append({"name": "Seasonal Request Film", "productionYear": 2004, "officialRating": "PG",
                                        "providerIds": {"Imdb": "tt7654321"}})
                elif self.seasonal_suggestions:
                    suggestions.extend([
                        {"id": 901, "name": "Seasonal Request Film", "productionYear": 2004, "officialRating": "PG",
                         "providerIds": {"Tmdb": "730", "Imdb": "tt730"}},
                        {"name": "Invalid IMDb", "providerIds": {"Imdb": "bad-id"}},
                    ])
                self.reply({"holiday": "christmas", "country": "CA", "items": [
                    {"Id": "owned-seasonal", "Name": "Scope Seasonal Film", "Type": "Movie", "OfficialRating": "PG",
                     "ProviderIds": {"Tmdb": "91"}, "UserData": {"Played": True}},
                    {"Id": "owned-seasonal", "Name": "Duplicate Seasonal Film", "Type": "Movie"},
                    {"Name": "Malformed Seasonal Film", "Type": "Movie"}
                ], "suggestions": suggestions})
            elif query == {"country": ["CA"]}:
                self.reply({"holiday": None, "country": "CA", "items": []})
            else:
                self.send_error(422)
        elif self.seasonal_home and server == "scope" and path == "/Users/fixture/Items/owned-seasonal":
            self.reply({"Id": "owned-seasonal", "Name": "Scope Seasonal Film", "Type": "Movie", "OfficialRating": "PG",
                        "Overview": "Exact Seasonal Library Details", "ProviderIds": {"Tmdb": "91"}})
        elif self.seasonal_suggestions and server == "scope" and path == "/Moonfin/Seerr/Status":
            self.reply({"enabled": True, "authenticated": self.seasonal_seerr_authorized, "seerrUserId": 13})
        elif self.seasonal_suggestions and server == "scope" and path.startswith("/Moonfin/Seerr/Api/"):
            self.seasonal_seerr_api(path.removeprefix("/Moonfin/Seerr/Api/"), query)
        elif self.home_row_images and server == "scope" and path == "/Users/fixture/Items/Latest":
            self.page([] if "ParentId" in query else [self.row_artwork_film()])
        elif self.home_row_images and server == "scope" and path == "/Users/fixture/Items/row-art":
            self.reply(self.row_artwork_film())
        elif self.media_bar_layout and server == "scope" and path == "/Users/fixture/Items/Latest":
            self.page([self.gallery_film("first"), self.gallery_film("next")])
        elif self.media_bar_layout and server == "scope" and path in (
                "/Users/fixture/Items/gallery-first", "/Users/fixture/Items/gallery-next"):
            self.reply(self.gallery_film(path.rsplit("-", 1)[1]))
        elif self.media_bar_logo and server == "scope" and path == "/Users/fixture/Items/Latest":
            self.page([{"Id": "regular-home", "Name": "Regular Home Film", "Type": "Movie",
                        "ImageTags": {"Logo": "fixture-title-logo"}}])
        elif self.media_bar_logo and server == "scope" and path == "/Users/fixture/Items/regular-home":
            self.reply({"Id": "regular-home", "Name": "Regular Home Film", "Type": "Movie",
                        "ImageTags": {"Logo": "fixture-title-logo"}})
        elif self.seasonal_suggestions and server == "scope" and path == "/Users/fixture/Items/Latest":
            self.page([{"Id": "regular-home", "Name": "Regular Home Film", "Type": "Movie"}])
        elif self.requests_first_search and server == "signedout" and path == "/Moonfin/Seerr/Status":
            self.reply({"enabled": True, "authenticated": False})
        elif self.requests_first_search and server == "seerr" and path == "/Moonfin/Seerr/Api/discover/trending":
            self.reply({"page": 1, "totalPages": 1, "results": []})
        elif (self.requests_first_search and server == "seerr" and path == "/Moonfin/Seerr/Api/search"
              and query.get("query", [""])[0] in self.requests_first_titles):
            self.requests_first_results(server, query)
        elif self.requests_first_search and server == "seerr" and path == "/Moonfin/Seerr/Api/movie/5511":
            with self.requests_first_lock:
                self.requests_first_details.append("movie/5511")
            self.reply({"id": 5511, "title": "Typed Request Movie", "overview": "Authenticated Requests-first Details"})
        elif server == "seerr" and path == "/Moonfin/Seerr/Status":
            self.reply({"enabled": True, "authenticated": True, "displayName": "Fixture Viewer", "seerrUserId": 13})
        elif server == "seerr" and path == "/Moonfin/Ping":
            self.reply({"installed": True, "smartSearchEnabled": False})
        elif server == "seerr" and path == "/Moonfin/Seerr/Api/search":
            if query != {"query": ["Arrival"], "page": ["1"]}:
                self.reply({"page": 1, "results": []})
                return
            self.reply({"page": 1, "results": [
                {"id": 4242, "mediaType": "movie", "title": "Arrival Request"},
                {"id": 4243, "mediaType": "movie", "title": "Arrival Blocklisted", "mediaInfo": {"status": 6}}
            ]})
        elif server == "seerr" and path == "/Moonfin/Seerr/Api/movie/4242":
            self.reply({"id": 4242, "title": "Arrival Request", "overview": "Authenticated request details"})
        elif self.trailer_fallback and server == "scope" and path == "/Moonfin/Tmdb/Details":
            if query != {"type": ["movie"], "tmdbId": ["4422"]}:
                self.send_error(422)
                return
            self.reply({"trailerUrl": "https://www.youtube.com/watch?v=JtqIas3bYhg"})
        elif self.search_games and server in ("alpha", "beta") and path == "/Moonfin/Games/Libraries":
            self.reply([{"id": f"{server}-arcade", "name": f"{server.title()} Arcade"}])
        elif self.search_games and server in ("alpha", "beta") and path == f"/Moonfin/Games/{server}-arcade/Games":
            if query:
                self.send_error(422)
                return
            self.reply([self.arcade_game(server)])
        elif self.search_games and server in ("alpha", "beta") and path == f"/Moonfin/Games/{server}-arcade/Games/shared":
            self.reply(self.arcade_game(server))
        elif (self.latest_visibility or self.library_navigation) and server == "scope" and path == "/Users/fixture/Views":
            libraries = [
                ("primary", "Primary Cinema", "movies"), ("secondary", "Secondary Cinema", "movies"),
                ("archive", "Hidden Archive", "movies"), ("playlists", "Playlists", "playlists"),
            ]
            self.page([{"Id": identifier, "Name": name, "Type": "CollectionFolder", "CollectionType": kind}
                       for identifier, name, kind in libraries
                       if self.library_navigation or identifier != "archive" or query.get("IncludeHidden") == ["true"]])
        elif (self.latest_visibility or self.library_navigation) and server == "scope" and path == "/Users/Me":
            with self.latest_visibility_lock:
                self.reply({"Id": "fixture", "Name": "Fixture Viewer", "Policy": {"IsAdministrator": False},
                            "Configuration": self.latest_visibility_config})
        elif (self.latest_visibility or self.library_navigation) and server == "scope" and (
                path == "/Users/fixture/Items/Latest" or
                path == "/Users/fixture/Items" and query.get("SortBy") == ["PremiereDate"]):
            names = {"primary": "Primary Cinema", "secondary": "Secondary Cinema", "archive": "Hidden Archive"}
            parent = query.get("ParentId", [None])[0]
            ids = [parent] if parent else list(names)
            with self.latest_visibility_lock:
                excluded = self.latest_visibility_config["LatestItemsExcludes"]
                if parent in excluded:
                    self.send_error(422, "Excluded library was queried for recents")
                    return
                suffix = "Added" if path.endswith("/Latest") else "Released"
                self.page([{"Id": f"{identifier}-{suffix.lower()}", "Name": f"{names[identifier]} Recently {suffix}",
                            "Type": "Movie", "DateCreated": "2026-11-30T00:00:00Z",
                            "PremiereDate": "2026-11-29T00:00:00Z"}
                           for identifier in ids if identifier in names and identifier not in excluded])
        elif path == "/Users/fixture/Views":
            views = [{"Id": "movies", "Name": f"{server.title()} Movies", "Type": "CollectionFolder", "CollectionType": "movies"},
                     {"Id": "books", "Name": f"{server.title()} Reading Room", "Type": "CollectionFolder", "CollectionType": "books"}]
            if server == "alpha" or self.recently_released and server == "scope":
                views.append({"Id": "excluded", "Name": "Excluded Shelf", "Type": "CollectionFolder", "CollectionType": "movies"})
            if self.series_status_filter and server in ("alpha", "beta"):
                views.append({"Id": "series", "Name": f"{server.title()} Series", "Type": "CollectionFolder", "CollectionType": "tvshows"})
            if self.recently_released and server == "scope":
                views += [{"Id": "premiere", "Name": "Premiere Cinema", "Type": "CollectionFolder", "CollectionType": "movies"},
                          {"Id": "series", "Name": "New Shows", "Type": "CollectionFolder", "CollectionType": "tvshows"}]
            self.page(views)
        elif self.recently_released and path == "/Users/fixture/Items" and query.get("SortBy") == ["PremiereDate"]:
            self.recent_release_items(server, query)
        elif (self.series_status_filter and path in ("/Items/Filters", "/Items/Filters2")
              and query.get("ParentId") == ["series"] and server in ("alpha", "beta")):
            if query != {"UserId": ["fixture"], "ParentId": ["series"], "IncludeItemTypes": ["Series"]}:
                self.send_error(422)
                return
            self.reply({})
        elif self.language_facets and path == "/Items/Filters2" and server in ("alpha", "beta"):
            if query.get("ParentId") == ["excluded"] and server == "alpha":
                self.send_error(404)
                return
            if query != {"UserId": ["fixture"], "ParentId": ["movies"], "IncludeItemTypes": ["Movie"]}:
                self.send_error(422)
                return
            if server == "alpha":
                self.reply({"AudioLanguages": [{"Value": "eng", "Name": "English"}, {"Value": "jpn", "Name": "Japanese"}],
                            "SubtitleLanguages": [{"Value": "spa", "Name": "Spanish"}, {"Value": "fra", "Name": "French"}],
                            "Tags": ["Ignored Modern Alpha"] if self.tag_facets else [],
                            "Genres": [{"Name": "Ignored Modern Genre"}] if self.genre_facets else []})
            else:
                self.reply({"AudioLanguages": [{"Value": "eng", "Name": "English"}],
                            "SubtitleLanguages": [{"Value": "spa", "Name": "Spanish"}],
                            "Tags": ["Festival"] if self.tag_facets else [],
                            "Genres": [{"Name": "Drama", "Id": "beta-drama"}] if self.genre_facets else []})
        elif self.content_rating_facets and path == "/Items/Filters" and server in ("alpha", "beta"):
            if query.get("ParentId") == ["excluded"] and server == "alpha":
                self.send_error(503)
                return
            if query != {"UserId": ["fixture"], "ParentId": ["movies"], "IncludeItemTypes": ["Movie"]}:
                self.send_error(422)
                return
            if server == "alpha":
                self.reply({"Years": [2019, 2024], "OfficialRatings": ["G", "PG"],
                            "Tags": ["Classic, Restored", "Archive"] if self.tag_facets else [],
                            "Genres": ["Action, Adventure", "Mystery"] if self.genre_facets else []})
            else:
                self.reply({"Years": [2024, 2026], "OfficialRatings": ["PG", "R"]})
        elif self.year_facets and path == "/Items/Filters" and server in ("alpha", "beta"):
            if query.get("UserId") != ["fixture"] or query.get("ParentId") != ["movies"] or query.get("IncludeItemTypes") != ["Movie"]:
                self.send_error(422)
                return
            years = [2019, 2024] if server == "alpha" else [2024, 2026]
            self.reply({"Years": years})
        elif self.home_studios and server in ("alpha", "beta") and path == "/Moonfin/Tmdb/StudioLogos":
            self.reply({"success": True, "companies": []})
        elif self.home_studios and server in ("alpha", "beta") and path == "/Studios":
            if query.get("UserId") != ["fixture"] or query.get("Recursive") != ["true"]:
                self.send_error(422)
                return
            image_type = "Thumb" if server == "alpha" else "Primary"
            self.page([{"Id": "orion-studio", "Name": "Orion Studio", "Type": "Studio",
                        "ImageTags": {image_type: f"{server}-studio-art"}}])
        elif self.home_studios and path == "/Users/fixture/Items" and query.get("Studios") == ["Orion Studio"]:
            if (server not in ("alpha", "beta") or query.get("IncludeItemTypes") != ["Movie,Series"]
                    or query.get("Recursive") != ["true"]):
                self.send_error(422)
                return
            title = server.title()
            first = {"Id": "studio-film-1", "Name": f"{title} Studio First", "Type": "Movie"}
            second = {"Id": "studio-film-2", "Name": f"{title} Studio Second", "Type": "Movie"}
            third = {"Id": "studio-film-3", "Name": f"{title} Studio Third", "Type": "Series"}
            items = [second, third] if query.get("StartIndex") == ["2"] else [first, second]
            self.reply({"Items": items, "TotalRecordCount": 3})
        elif self.title_studios and path == "/Users/fixture/Items" and "Studios" in query:
            if (server not in ("alpha", "scope") or query["Studios"] != ["Orion & Sons"]
                    or query.get("IncludeItemTypes") != ["Movie,Series"] or query.get("Recursive") != ["true"]):
                self.send_error(422)
                return
            owner = server.title()
            first = {"Id": "title-studio-film-1", "Name": f"{owner} Studio First", "Type": "Movie"}
            second = {"Id": "title-studio-film-2", "Name": f"{owner} Studio Second", "Type": "Movie"}
            third = {"Id": "title-studio-film-3", "Name": f"{owner} Studio Third", "Type": "Series"}
            items = [second, third] if query.get("StartIndex") == ["2"] else [first, second]
            self.reply({"Items": items, "TotalRecordCount": 3})
        elif self.home_genres and path == "/Genres" and server in ("alpha", "beta"):
            if query.get("IncludeItemTypes") != ["Movie,Series"] or query.get("UserId") != ["fixture"]:
                self.send_error(422)
                return
            adventure = {"Id": "adventure", "Name": "Adventure", "MovieCount": 2, "SeriesCount": 1}
            empty = {"Id": "empty", "Name": "Empty", "MovieCount": 0, "SeriesCount": 0}
            genres = [adventure, empty]
            if self.home_genre_artwork:
                if server == "beta":
                    adventure.update({"ImageTags": {"Primary": "beta-stored"},
                                      "PrimaryImageAspectRatio": 0.67})
                genres.append({"Id": "no-art", "Name": "Without Artwork", "MovieCount": 1, "SeriesCount": 0})
            self.page(genres)
        elif self.home_genre_artwork and path == "/Users/fixture/Items" and query.get("SortBy") == ["Random"]:
            genre = query.get("GenreIds", [""])[0]
            required = {"GenreIds": [genre], "IncludeItemTypes": ["Movie,Series"], "ExcludeItemTypes": ["Episode"],
                        "Recursive": ["true"], "SortBy": ["Random"], "SortOrder": ["Ascending"],
                        "Limit": ["10"], "EnableImageTypes": ["Primary"], "ImageTypeLimit": ["1"]}
            if server not in ("alpha", "beta") or genre not in ("adventure", "no-art") or query != required:
                self.send_error(422)
                return
            self.record_genre_artwork(f"{server}:sample:{genre}")
            if genre == "no-art":
                self.page([{"Id": "no-poster", "Type": "Movie", "Name": "Sample Without a Poster"}])
            else:
                self.page([{"Id": "representative", "Type": "Movie", "Name": "Artwork Sample",
                            "ImageTags": {"Primary": "alpha-sample"}}]
                          if server == "alpha" else [])
        elif self.home_genres and path == "/Users/fixture/Items" and query.get("GenreIds") == ["adventure"]:
            if query.get("IncludeItemTypes") != ["Movie,Series"] or query.get("Recursive") != ["true"]:
                self.send_error(422)
                return
            title = server.title()
            first = {"Id": "adventure-1", "Name": f"{title} Adventure First", "Type": "Movie"}
            second = {"Id": "adventure-2", "Name": f"{title} Adventure Second", "Type": "Movie"}
            third = {"Id": "adventure-3", "Name": f"{title} Adventure Third", "Type": "Series"}
            if query.get("StartIndex") == ["2"]:
                self.reply({"Items": [second, third], "TotalRecordCount": 3})
            else:
                self.reply({"Items": [first, second], "TotalRecordCount": 3})
        elif path == "/Persons":
            if query.get("SearchTerm", [""])[0].casefold() == "alice":
                self.people_ready.wait(timeout=30)
                self.page([{"Id": "alice-person", "Name": "Alice Actor"}])
            elif query.get("SearchTerm", [""])[0].casefold() == "orion":
                self.page([{"Id": "orion-person", "Name": "Orion Person"}])
            elif query.get("SearchTerm", [""])[0].casefold() == "arrival":
                self.page([{"Id": "arrival-person", "Name": "Arrival Actor"}])
            else:
                self.page([])
        elif path == "/LiveTv/Channels":
            self.page([{"Id": "fixture-channel", "Name": "Télé Culture", "ChannelNumber": "7"},
                       {"Id": "orion-channel", "Name": "Orion Broadcast", "ChannelNumber": "8"},
                       {"Id": "arrival-channel", "Name": "Arrival Channel", "ChannelNumber": "9"}])
        elif server in ("alpha", "beta") and path == "/UserItems/Resume":
            recent = "2026-12-02T20:00:00Z" if server == "alpha" else "2026-12-01T20:00:00Z"
            item = {"Id": "resume-shared", "Name": f"{server.title()} Resume Film", "Type": "Movie",
                    "ProviderIds": {"Tmdb": "42"}, "RunTimeTicks": 36000000000,
                    "UserData": {"LastPlayedDate": recent, "PlaybackPositionTicks": 600000000}}
            self.page([item, {**item, "Name": "Alpha Old Duplicate", "UserData": {"LastPlayedDate": "2026-11-01T12:00:00Z"}}]
                      if server == "alpha" and query.get("Limit") == ["45"] else [item])
        elif server in ("alpha", "beta") and path == "/Shows/NextUp" and query.get("Limit") == ["45"]:
            if query.get("EnableResumable") != ["false"] or "NextUpDateCutoff" not in query:
                self.send_error(422)
                return
            created = "2026-12-01T20:00:00Z" if server == "alpha" else "2026-12-02T20:00:00Z"
            self.page([{"Id": "next-shared", "Name": f"{server.title()} Next Episode", "Type": "Episode",
                        "SeriesId": "next-series", "DateCreated": created}])
        elif server in ("alpha", "beta") and path == "/Users/fixture/Items" and query.get("Fields") == ["UserData,SeriesId"]:
            self.page([{"Id": "alpha-previous", "Name": "Previous Episode", "Type": "Episode", "SeriesId": "next-series",
                        "UserData": {"LastPlayedDate": "2026-12-04T20:00:00Z"}}] if server == "alpha" else [])
        elif path == "/Users/fixture/Items" and query.get("Ids") == ["next-series"]:
            self.page([{"Id": "next-series", "Name": "Beta Series", "Type": "Series",
                        "UserData": {"LastPlayedDate": "2026-12-03T20:00:00Z"}}] if server == "beta" else [])
        elif path == "/Users/fixture/Items" and query.get("Studios") == ["Moonfin Studio"] and "SearchTerm" not in query:
            self.page([{"Id": "studio-film", "Name": "Movie by Moonfin Studio", "Type": "Movie"}])
        elif self.jellyfin_search_groups and path == "/Users/fixture/Items/group-movie-recovered" and server == "scope":
            self.reply({"Id": "group-movie-recovered", "Name": "Recovered Movie Details", "Type": "Movie",
                        "Overview": "The recovered result opened on its authenticated Jellyfin server."})
        elif path == "/Users/fixture/Items" and "SearchTerm" in query:
            term = query["SearchTerm"][0].casefold()
            if self.requests_first_search:
                title = {
                    ("seerr", "request needle"): "Request Library Movie",
                    ("seerr", "manual needle"): "Manual Library Movie",
                    ("seerr", "stale request"): "Stale Library Movie",
                    ("seerr", "fresh request"): "Fresh Library Movie",
                    ("scope", "stale request"): "Current Profile Library Movie",
                }.get((server, term))
                if title:
                    self.page([{"Id": "requests-first-library", "Name": title, "Type": "Movie"}])
                    return
            if self.jellyfin_search_groups and term in (
                    "atlas needle", "short needle", "scoped needle", "stale needle", "fresh needle", "profile needle"):
                self.search_group_page(server, term, query)
                return
            item = self.movie(server, "Alien")
            if self.search_games and server in ("alpha", "beta") and term == "arcade needle":
                self.page([self.movie(server, "Arcade Film")])
            elif self.trailer_fallback and server == "scope" and term == "linked":
                self.page([{"Id": "linked", "Name": "Linked Feature", "Type": "Movie"}])
            elif term == "alice":
                self.page([{"Id": "alice-film", "Name": "Alice Film", "Type": "Movie"},
                           {"Id": "alice-show", "Name": "Alice Show", "Type": "Series"}])
            elif term == "orion" and query.get("ParentId") == ["books"]:
                media_type = query.get("IncludeItemTypes", [None])[0]
                books = {"Book": "Orion Local Book", "AudioBook": "Orion Local Audiobook"}
                if media_type not in books or query.get("Recursive") != ["true"] or query.get("Limit") != ["24"]:
                    self.send_error(422)
                    return
                self.page([{"Id": f"orion-{media_type}", "Name": books[media_type], "Type": media_type}])
            elif term == "orion" and "ParentId" not in query:
                self.page([{"Id": "orion-film", "Name": "Orion Global Film", "Type": "Movie"}])
            elif term == "arrival" and "ParentId" not in query:
                self.page([{"Id": "arrival-film", "Name": "Arrival Library Film", "Type": "Movie"}])
            else:
                self.page([item] if term in item["Name"].casefold() else [])
        elif self.series_status_filter and path == "/Users/fixture/Items" and query.get("ParentId") == ["series"]:
            self.series_status_page(server, query)
        elif path == "/Users/fixture/Items" and query.get("ParentId") == ["movies"]:
            if self.merged_library_alphabet and server in ("alpha", "beta") and query.get("IncludeItemTypes") == ["Movie"]:
                self.merged_alphabet_page(server, query)
                return
            if self.my_rating_filter and server in ("alpha", "beta"):
                self.my_rating_page(server, query)
                return
            if self.last_played_sort and server in ("alpha", "beta"):
                self.last_played_page(server, query)
                return
            if self.critic_sort and server in ("alpha", "beta"):
                self.critic_page(server, query)
                return
            if self.runtime_sort and server in ("alpha", "beta"):
                self.runtime_page(server, query)
                return
            if self.language_facets and server in ("alpha", "beta"):
                self.language_facet_page(server, query)
                return
            if self.content_rating_facets and server in ("alpha", "beta"):
                self.content_rating_page(server, query)
                return
            if self.year_facets and server in ("alpha", "beta") and "Years" in query:
                year = 2019 if server == "alpha" else 2026
                selected = query["Years"][0].split(",")
                item = {"Id": f"{server}-{year}", "Name": f"{server.title()} {year} Movie",
                        "Type": "Movie", "ProductionYear": year}
                self.page([item] if str(year) in selected else [])
                return
            if self.library_alphabet and server == "scope":
                self.alphabet_page(query)
                return
            if self.library_filters and server == "scope":
                if query.get("Filters") == ["IsResumable"] and query.get("IsFavorite") == ["true"]:
                    first = {"Id": "combined-1", "Name": "Favorite in Progress First", "Type": "Movie"}
                    second = {"Id": "combined-2", "Name": "Favorite in Progress Second", "Type": "Movie"}
                    third = {"Id": "combined-3", "Name": "Favorite in Progress Third", "Type": "Movie"}
                    self.reply({"Items": [second, third] if query.get("StartIndex") == ["2"] else [first, second],
                                "TotalRecordCount": 3})
                elif query.get("Filters") == ["IsResumable"]:
                    self.page([{"Id": "in-progress-only", "Name": "In Progress Only", "Type": "Movie"}])
                else:
                    self.page([self.movie(server, "Alien")])
                return
            if self.latest_paging and server == "alpha":
                if query.get("SortBy") == ["DateCreated"] and query.get("SortOrder") == ["Descending"] and query.get("Filters") == ["IsUnplayed"]:
                    if query.get("StartIndex") == ["2"]:
                        items = [{"Id": "filtered-2", "Name": "Alpha Filtered Second", "Type": "Movie"},
                                 {"Id": "filtered-3", "Name": "Alpha Filtered Third", "Type": "Movie"}]
                    else:
                        items = [{"Id": "filtered-1", "Name": "Alpha Filtered First", "Type": "Movie"},
                                 {"Id": "filtered-2", "Name": "Alpha Filtered Second", "Type": "Movie"}]
                    self.reply({"Items": items, "TotalRecordCount": 3})
                else:
                    self.page([{"Id": "browse-initial", "Name": "Alpha Library First Page", "Type": "Movie"}])
            else:
                self.page([self.movie(server, "Alien")])
        elif self.trailer_fallback and server == "scope" and path == "/Users/fixture/Items/linked":
            self.reply({"Id": "linked", "Name": "Linked Feature", "Type": "Movie", "ProviderIds": {"Tmdb": "5500"},
                        "RemoteTrailers": [{"Name": "Server Preview", "Url": "https://www.youtube.com/watch?v=SQsSqU2S8dk"}]})
        elif self.personal_rating and server == "scope" and path == "/Items/shared/SpecialFeatures":
            if query == {"UserId": ["fixture"]}:
                self.page([{"Id": "making-of", "Name": "Authenticated Making Of", "Type": "Video",
                            "ExtraType": "BehindTheScenes"}])
            else:
                self.send_error(403)
        elif path == "/Users/fixture/Items/shared":
            item = self.movie(server, "Feature Details")
            if self.title_studios:
                item["Studios"] = [
                    {"Id": f"{server}-studio", "Name": "Orion & Sons"},
                    {"Name": "Second Studio"}
                ]
            if self.trailer_fallback and server == "scope":
                item["ProviderIds"] = {"Tmdb": "4422"}
            if self.personal_rating and server == "scope":
                item["UserData"] = self.rated_item()
            self.reply(item)
        elif path == "/Users/fixture/Items/resume-shared":
            self.reply({"Id": "resume-shared", "Name": f"{server.title()} Resume Details", "Type": "Movie"})
        elif path == "/Users/fixture/Items/next-shared":
            self.reply({"Id": "next-shared", "Name": f"{server.title()} Next Details", "Type": "Episode"})
        elif path == "/Users/fixture/Items/Latest" and server in ("alpha", "beta"):
            if query.get("ParentId") == ["excluded"]:
                self.page([{"Id": "excluded-title", "Name": "Excluded Movie", "Type": "Movie"}])
            elif query.get("ParentId") == ["movies"]:
                if self.latest_paging and server == "alpha":
                    limit = int(query.get("Limit", ["15"])[0])
                    self.page([{"Id": f"alpha-recent-{number}", "Name": f"Alpha Recent {number}", "Type": "Movie"}
                               for number in range(1, min(limit, 22) + 1)])
                    return
                date = "2026-12-01T20:00:00Z" if server == "alpha" else "2026-12-02T20:00:00Z"
                self.page([{"Id": f"{server}-latest", "Name": f"{server.title()} Latest Copy", "Type": "Movie",
                            "ProviderIds": {"Tmdb": "3434"}, "DateCreated": date}])
            else:
                self.page([])
        elif path == "/Users/fixture/Items/alpha-latest" and server == "alpha":
            self.reply({"Id": "alpha-latest", "Name": "Alpha Latest Details", "Type": "Movie"})
        elif path == "/Users/Me":
            self.reply({"Id": "fixture", "Name": "Fixture Viewer", "Policy": {"IsAdministrator": False},
                        "Configuration": {"LatestItemsExcludes": ["excluded"]
                                          if server == "alpha" or self.recently_released and server == "scope" else []}})
        else:
            self.page([])

    def do_POST(self):
        if self.seasonal_suggestions and self.path == "/seasonal-fixture/access":
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
            type(self).seasonal_seerr_authorized = body.get("authenticated") is True
            type(self).seasonal_seerr_blocked = body.get("blocked") is True
            self.reply({"authenticated": self.seasonal_seerr_authorized})
            return
        target = self.target()
        if target is None:
            return
        server, path, query = target
        length = int(self.headers.get("Content-Length", "0"))
        body = json.loads(self.rfile.read(length) or b"{}")
        if path == "/Users/AuthenticateByName":
            expected = [{"Username": "fixture-viewer", "Pw": "fixture-password"}]
            if (server in ("scope", "seerr") or self.language_facets and server in ("alpha", "beta")
                    or self.jellyfin_search_groups and server == "beta"
                    or self.requests_first_search and server == "signedout"
                    or self.combined_home_activity and server in ("alpha", "beta")):
                expected.append({"Username": "fixture-viewer", "Pw": ""})
            if body in expected:
                self.reply({"AccessToken": f"{server}-fixture-token",
                            "User": {"Id": "fixture", "Name": "Fixture Viewer"}})
            else:
                self.send_error(401)
        elif self.authorized(server):
            if self.requests_first_search and path.startswith("/Moonfin/Seerr/Api/request"):
                with self.requests_first_lock:
                    self.requests_first_mutations.append(path)
                self.send_error(422)
                return
            if self.home_row_image_sync and server == "scope" and path == "/Moonfin/Settings/Profile/mobile":
                expected = {"profile": {"homeRowImageTypes": "nextup:poster,otherrow:future,latestmedia:banner"},
                            "clientId": "moonfin-native-apple"}
                if body != expected:
                    self.send_error(422)
                    return
                with self.home_row_image_sync_lock:
                    settings = self.home_row_image_settings
                    settings["mobile"].update(body["profile"])
                    settings["lastUpdated"] += 1
                    self.reply({"success": True, "created": False})
            elif self.seasonal_suggestions and server == "scope" and path == "/Moonfin/Seerr/Api/request":
                if not self.seasonal_seerr_authorized:
                    self.send_error(401)
                elif body == {"mediaId": 730, "mediaType": "movie", "is4k": False} and not self.seasonal_movie_requests:
                    self.seasonal_movie_requests.append(body["mediaId"])
                    self.reply({"id": 55, "status": 1})
                else:
                    self.send_error(422)
            elif (self.latest_visibility or self.library_navigation) and server == "scope" and path == "/Users/Configuration":
                with self.latest_visibility_lock:
                    current = self.latest_visibility_config
                    if self.library_navigation:
                        changes = {key for key in current if body.get(key) != current[key]}
                        known = {"primary", "secondary", "archive", "playlists"}
                        ordered = body.get("OrderedViews", [])
                        hidden = body.get("MyMediaExcludes", [])
                        if (set(body) != set(current) or changes not in ({"OrderedViews"}, {"MyMediaExcludes"})
                                or set(ordered) != known or len(ordered) != len(known) or not set(hidden) <= known):
                            self.send_error(422)
                            return
                        if ordered == ["secondary", "archive", "primary", "playlists"]:
                            self.send_error(409, "This fixture rejects moving Archive before Primary")
                            return
                        self.log_message("Saved Library Navigation %s", json.dumps({key: body[key] for key in changes}))
                    else:
                        preserved = {key: value for key, value in current.items() if key != "LatestItemsExcludes"}
                        excluded = body.get("LatestItemsExcludes")
                        if excluded not in ([], ["primary"]) or body != {**preserved, "LatestItemsExcludes": excluded}:
                            self.send_error(422)
                            return
                        self.log_message("Saved LatestItemsExcludes %s", excluded)
                    current.update(body)
                self.send_response(204)
                self.end_headers()
            elif server == "alpha" and path == "/Moonfin/Pin/Verify":
                self.reply({"valid": body.get("pin") == "4821"})
            elif self.personal_rating and server == "scope" and path == "/UserItems/shared/Rating":
                if query == {"Likes": ["true"]} and not body:
                    FixtureHandler.rating = 10
                    self.reply(self.rated_item())
                elif query == {"Likes": ["false"]} and not body:
                    self.send_error(409)
                else:
                    self.send_error(422)
            else:
                self.send_error(404)

    def do_DELETE(self):
        target = self.target()
        if target is None:
            return
        server, path, query = target
        if not self.authorized(server):
            return
        if self.personal_rating and server == "scope" and path == "/UserItems/shared/Rating" and not query:
            FixtureHandler.rating = None
            self.reply(self.rated_item())
        else:
            self.send_error(404)

    def rated_item(self):
        rating = FixtureHandler.rating
        return {"Rating": rating, "Likes": None if rating is None else rating >= 6.5,
                "IsFavorite": True, "PlaybackPositionTicks": 600000000}

    def target(self):
        address = urlsplit(self.path)
        _, server, *rest = address.path.split("/")
        if server not in ("alpha", "beta", "scope", "seerr") and not (self.requests_first_search and server == "signedout"):
            self.send_error(404)
            return None
        return server, "/" + "/".join(rest), parse_qs(address.query)

    def authorized(self, server):
        if f'Token="{server}-fixture-token"' in self.headers.get("Authorization", ""):
            return True
        self.send_error(401)
        return False

    def seasonal_seerr_api(self, route, query):
        parts = route.split("/")
        if len(parts) == 2 and parts[0] in ("movie", "tv"):
            self.seasonal_seerr_details.append(parts[1])
        if not self.seasonal_seerr_authorized:
            self.send_error(401)
            return
        if route == "search" and self.seasonal_legacy_imdb:
            term = query.get("query", [""])[0]
            if query != {"query": [term], "page": ["1"]} or term not in {"tt7654321", "Seasonal Request Film"}:
                return self.send_error(422)
            self.seasonal_imdb_queries.append(term)
            exact = {"id": 730, "title": "Seasonal Request Film", "mediaType": "movie", "releaseDate": "2004-11-24"}
            if term == "tt7654321":
                results = [{**exact, "mediaInfo": {"status": 6}}] if self.seasonal_seerr_blocked else []
            else:
                results = [{**exact, "id": 731, "releaseDate": "2023-11-24"}, exact]
            self.reply({"page": 1, "totalPages": 1, "results": results})
        elif route == "movie/730":
            self.reply({"id": 730, "title": "Seasonal Request Film", "mediaType": "movie",
                        "overview": "Exact Seasonal Seerr Details",
                        "mediaInfo": {"status": 2 if self.seasonal_movie_requests else 1}})
        elif route == "auth/me":
            self.reply({"id": 13, "displayName": "Viewer", "permissions": 262144})
        elif route == "settings/public":
            self.reply({"movie4kEnabled": False})
        elif route == "user/13/quota":
            self.reply({"movie": {"limit": 1, "remaining": 0 if self.seasonal_movie_requests else 1}})
        elif route.endswith(("/recommendations", "/similar")):
            self.reply({"page": 1, "totalPages": 1, "results": []})
        else:
            self.reply({"sections": [], "results": []})

    def recent_release_items(self, server, query):
        parent = query.get("ParentId", [""])[0]
        if server != "scope" or parent not in ("movies", "books", "premiere", "series"):
            self.send_error(422)
            return
        try:
            cutoff = datetime.fromisoformat(query["MaxPremiereDate"][0].replace("Z", "+00:00"))
            fresh = abs((datetime.now(timezone.utc) - cutoff).total_seconds()) < 180
        except (KeyError, ValueError):
            fresh = False
        item_type = {"movies": "Movie", "premiere": "Movie", "books": "Book,AudioBook", "series": "Episode"}[parent]
        if (not fresh or query.get("Recursive") != ["true"] or query.get("IncludeItemTypes") != [item_type]
                or query.get("SortOrder") != ["Descending"]):
            self.send_error(422)
            return
        if parent == "series":
            self.page([{"Id": "new-episode", "Name": "Episode Date", "Type": "Episode",
                        "SeriesName": "Scope Show With New Episode", "SeriesId": "new-show",
                        "PremiereDate": "2026-11-05T00:00:00Z"}])
            return
        if parent == "books":
            self.page([])
            return
        item = [{"Id": "watched-release", "Name": "Scope Watched Premiere", "Type": "Movie",
                 "PremiereDate": "2026-11-09T00:00:00Z", "UserData": {"Played": True}},
                {"Id": "november", "Name": "Scope November Premiere", "Type": "Movie",
                 "PremiereDate": "2026-11-07T00:00:00Z", "DateCreated": "2026-10-01T00:00:00Z"}] if parent == "premiere" else [
                {"Id": "archive", "Name": "Scope Older Release", "Type": "Movie",
                 "PremiereDate": "2026-10-05T00:00:00Z", "DateCreated": "2026-11-20T00:00:00Z"}]
        if query.get("Filters") == ["IsUnplayed"]:
            item = [entry for entry in item if not entry.get("UserData", {}).get("Played")]
        self.page(item)

    def serve_genre_artwork(self, server, path, query):
        expected = {
            ("alpha", "/Items/representative/Images/Primary"): "alpha-sample",
            ("beta", "/Items/adventure/Images/Primary"): "beta-stored",
        }.get((server, path))
        if expected is None:
            return False
        if (query.get("ApiKey") != [f"{server}-fixture-token"] or query.get("tag") != [expected]
                or query.get("maxWidth") != ["440"]):
            self.send_error(422)
            return True
        self.record_genre_artwork(f"{server}:image:{expected}")
        self.send_response(200)
        self.send_header("Content-Type", "image/png")
        self.send_header("Content-Length", str(len(self.genre_png)))
        self.end_headers()
        self.wfile.write(self.genre_png)
        return True

    def record_genre_artwork(self, name):
        with self.genre_artwork_lock:
            self.genre_artwork_requests.add(name)

    @staticmethod
    def arcade_game(server):
        return {"id": "shared", "title": "Moon Pilot" if server == "beta" else "Unrelated Cabinet",
                "fileName": "Arcadé Needle.nes", "system": "NES",
                "overview": "Beta authenticated game detail" if server == "beta" else "Alpha game detail"}

    @staticmethod
    def movie(server, suffix):
        return {"Id": "shared", "Name": f"{server.title()} {suffix}", "Type": "Movie"}

    def serve_media_bar_source(self, path, query):
        def title(key, name, item_type="Movie", has_artwork=True):
            item_id = f"media-source-{key}"
            return {"Id": item_id, "Name": name, "Type": item_type, "Overview": name,
                    "PremiereDate": "2024-04-01T00:00:00Z",
                    "BackdropImageTags": [f"{item_id}-art"] if has_artwork else []}

        existing = title("existing", "Existing Featured Film")
        premiere = title("premiere", "Selected Library Premiere")
        other = title("other", "Other Library Premiere")
        if path == "/Users/fixture/Views":
            self.page([{"Id": "primary", "Name": "First Cinema", "Type": "CollectionFolder", "CollectionType": "movies"},
                       {"Id": "secondary", "Name": "Second Cinema", "Type": "CollectionFolder", "CollectionType": "movies"},
                       {"Id": "books", "Name": "Reading Room", "Type": "CollectionFolder", "CollectionType": "books"}])
        elif path == "/Users/fixture/Items/Latest":
            self.page([existing] if "ParentId" not in query else [])
        elif path == "/Users/fixture/Items" and query.get("EnableImageTypes") == ["Primary,Backdrop,Logo,Banner"]:
            parent = query.get("ParentId", [None])[0]
            if (parent not in ("primary", "secondary") or query.get("IncludeItemTypes") != ["Movie"]
                    or query.get("SortBy") != ["PremiereDate"] or query.get("Recursive") != ["true"]
                    or "MaxPremiereDate" not in query):
                self.send_error(422)
            elif parent == "secondary":
                self.page([title("episode", "Wrong Episode", "Episode"),
                           title("poster", "Poster Only", has_artwork=False), premiere])
            else:
                self.page([other])
        elif path in (f"/Users/fixture/Items/{item['Id']}" for item in (existing, premiere, other)):
            self.reply(next(item for item in (existing, premiere, other) if path.endswith(item["Id"])))
        elif path.startswith("/Items/media-source-") and path.endswith(("/SpecialFeatures", "/Similar")):
            self.page([])
        else:
            return False
        return True

    @staticmethod
    def gallery_film(key):
        item_id = f"gallery-{key}"
        return {"Id": item_id, "Name": f"{key.title()} Gallery Film", "Type": "Movie",
                "BackdropImageTags": [f"{item_id}-art"]}

    @staticmethod
    def row_artwork_film():
        return {"Id": "row-art", "Name": "Row Artwork Film", "Type": "Movie",
                "ImageTags": {"Primary": "row-poster", "Thumb": "row-thumb", "Banner": "row-banner"}}

    def critic_page(self, server, query):
        if server == "alpha":
            rows = [("Alpha Highest Critic", "Highest", 100),
                    ("Alpha Equal Critic", "Été", 77),
                    ("Alpha Missing Critic", "Alpha", None)]
        else:
            rows = [("Beta Equal Critic", "Élan", 77),
                    ("Beta Zero Critic", "Zero", 0),
                    ("Beta Missing Critic", "Beta", None)]
        sort = query.get("SortBy", [""])[0]
        direction = query.get("SortOrder", [""])[0]
        if sort == "CriticRating,SortName":
            fields = query.get("Fields", [""])[0].split(",")
            if direction not in {"Ascending", "Descending"} or "SortName" not in fields:
                self.send_error(422)
                return
            if direction == "Ascending":
                rows.reverse()
        elif sort == "SortName":
            rows.sort(key=lambda row: row[1])
        else:
            self.send_error(422)
            return
        offset = int(query.get("StartIndex", ["0"])[0])
        limit = int(query.get("Limit", ["60"])[0])
        self.reply({"Items": [{"Id": f"{server}-{name.replace(' ', '-').lower()}", "Name": name, "Type": "Movie",
                               "SortName": sort_name, "CriticRating": score}
                              for name, sort_name, score in rows[offset:offset + limit]],
                    "TotalRecordCount": len(rows)})

    def runtime_page(self, server, query):
        if server == "alpha":
            rows = [("Alpha Longest Runtime", "Longest", 900000000),
                    ("Alpha Equal Runtime", "Été", 600000000),
                    ("Alpha Missing Runtime", "Alpha", None)]
        else:
            rows = [("Beta Equal Runtime", "Élan", 600000000),
                    ("Beta Zero Runtime", "Zero", 0),
                    ("Beta Missing Runtime", "Beta", None)]
        sort = query.get("SortBy", [""])[0]
        direction = query.get("SortOrder", [""])[0]
        if sort == "Runtime,SortName":
            fields = query.get("Fields", [""])[0].split(",")
            if direction not in {"Ascending", "Descending"} or "SortName" not in fields:
                self.send_error(422)
                return
            if direction == "Ascending":
                rows.reverse()
        elif sort == "SortName":
            rows.sort(key=lambda row: row[1])
        else:
            self.send_error(422)
            return
        offset = int(query.get("StartIndex", ["0"])[0])
        limit = int(query.get("Limit", ["60"])[0])
        self.reply({"Items": [{"Id": f"{server}-{name.replace(' ', '-').lower()}", "Name": name, "Type": "Movie",
                               "SortName": sort_name, "RunTimeTicks": ticks}
                              for name, sort_name, ticks in rows[offset:offset + limit]],
                    "TotalRecordCount": len(rows)})

    def last_played_page(self, server, query):
        if server == "alpha":
            rows = [("Alpha Most Recent", "Recent", "2026-12-05T00:00:00Z"),
                    ("Alpha Equal Play", "Été", "2026-12-04T01:30:00+01:30"),
                    ("Alpha Unplayed", "Alpha", "0001-01-01T00:00:00Z")]
        else:
            rows = [("Beta Equal Play", "Élan", "2026-12-04T00:00:00Z"),
                    ("Beta Earlier Play", "Older", "2026-12-01T00:00:00Z"),
                    ("Beta Unplayed", "Beta", None)]
        sort = query.get("SortBy", [""])[0]
        direction = query.get("SortOrder", [""])[0]
        if sort == "DatePlayed,SortName":
            fields = query.get("Fields", [""])[0].split(",")
            if direction not in {"Ascending", "Descending"} or "UserData" not in fields or "SortName" not in fields:
                self.send_error(422)
                return
            if direction == "Ascending":
                rows.reverse()
        elif sort == "SortName":
            rows.sort(key=lambda row: row[1])
        else:
            self.send_error(422)
            return
        offset = int(query.get("StartIndex", ["0"])[0])
        limit = int(query.get("Limit", ["60"])[0])
        self.reply({"Items": [{"Id": f"{server}-{name.replace(' ', '-').lower()}", "Name": name, "Type": "Movie",
                               "SortName": sort_name, "UserData": {"LastPlayedDate": date}}
                              for name, sort_name, date in rows[offset:offset + limit]],
                    "TotalRecordCount": len(rows)})

    def my_rating_page(self, server, query):
        rows = [("Liked Unplayed", True, False), ("Disliked Unplayed", False, False),
                ("Liked Played", True, True), ("Unrated Unplayed", None, False)]
        raw_filters = query.get("Filters", [])
        filters = raw_filters[0].split(",") if raw_filters else []
        if len(raw_filters) > 1 or any(value not in {"IsUnplayed", "Likes", "Dislikes"} for value in filters):
            self.send_error(422)
            return
        self.page([{"Id": f"{server}-rated-{index}", "Name": f"{server.title()} {name}", "Type": "Movie",
                    "OfficialRating": "PG", "UserData": {"Likes": likes, "Played": played}}
                   for index, (name, likes, played) in enumerate(rows)
                   if ("IsUnplayed" not in filters or not played)
                   and ("Likes" not in filters or likes is True)
                   and ("Dislikes" not in filters or likes is False)])

    def series_status_page(self, server, query):
        statuses = [("Continuing", True), ("Ended", True)]
        if server == "alpha":
            statuses += [("Continuing", False), ("Unreleased", True)]
        hd_key = "IsHd" if server == "alpha" else "IsHD"
        wrong_hd_key = "IsHD" if server == "alpha" else "IsHd"
        selected = query.get("SeriesStatus", [None])[0]
        valid_statuses = {"Continuing", "Ended", "Unreleased"} if server == "alpha" else {"Continuing", "Ended"}
        if (query.get("IncludeItemTypes") != ["Series"] or wrong_hd_key in query or
                selected is not None and selected not in valid_statuses):
            self.send_error(422)
            return
        hd = query.get(hd_key, [None])[0]
        self.page([{"Id": f"{server}-series-{index}", "Name": f"{server.title()} {status} {'HD' if high else 'SD'}",
                    "Type": "Series", "Status": status}
                   for index, (status, high) in enumerate(statuses)
                   if (selected is None or selected == status) and (hd is None or high == (hd == "true"))])

    def language_facet_page(self, server, query):
        if server == "alpha":
            rows = [("Alpha English and Spanish", 2019, "PG", "eng", "spa"),
                    ("Alpha Japanese Audio", 2019, "PG", "jpn", "spa"),
                    ("Alpha French Subtitles", 2019, "PG", "eng", "fra"),
                    ("Alpha Newer Dialogue", 2024, "PG", "eng", "spa")]
            if self.genre_facets:
                rows.append(("Alpha Unselected Genre", 2019, "PG", "eng", "spa"))
            if self.feature_filters:
                rows += [("Alpha Subtitles Without Trailer", 2019, "PG", "eng", "spa"),
                         ("Alpha Trailer Without Theme Song", 2019, "PG", "eng", "spa")]
            if self.video_source_filters:
                rows.append(("Alpha ISO Copy", 2019, "PG", "eng", "spa"))
        else:
            rows = [("Beta English and Spanish", 2019, "PG", "eng", "spa"),
                    ("Beta Mature Dialogue", 2019, "R", "eng", "spa")]
            if self.feature_filters:
                rows.append(("Beta Trailer Without Subtitles", 2019, "PG", "eng", "spa"))

        years = query.get("Years", [""])[0].split(",")
        ratings = query.get("OfficialRatings", [""])[0].split("|")
        audio = query.get("AudioLanguages", [""])[0].split(",")
        subtitles = query.get("SubtitleLanguages", [""])[0].split(",")
        tags = query.get("Tags", [""])[0].split("|")
        row_tags = {"Alpha English and Spanish": "Classic, Restored",
                    "Alpha Japanese Audio": "Classic, Restored",
                    "Beta English and Spanish": "Festival"}
        if self.genre_facets:
            row_tags["Alpha Unselected Genre"] = "Classic, Restored"
        hd_key = "IsHd" if server == "alpha" else "IsHD"
        if self.quality_filters and (("IsHD" if server == "alpha" else "IsHd") in query or
                                     server == "beta" and "Is4K" in query):
            self.send_error(422)
            return
        hd = query.get(hd_key, [None])[0]
        hd_titles = {"Alpha English and Spanish", "Beta English and Spanish", "Alpha Japanese Audio"}
        feature_flags = {"HasSubtitles", "HasTrailer", "HasSpecialFeature", "HasThemeSong", "HasThemeVideo"}
        requested_features = feature_flags.intersection(query)
        if self.feature_filters and any(query[flag] != ["true"] for flag in requested_features):
            self.send_error(422)
            return
        row_features = {
            "Alpha English and Spanish": feature_flags,
            "Alpha ISO Copy": feature_flags,
            "Beta English and Spanish": feature_flags,
            "Alpha Subtitles Without Trailer": {"HasSubtitles", "HasThemeSong"},
            "Alpha Trailer Without Theme Song": {"HasSubtitles", "HasTrailer"},
            "Beta Trailer Without Subtitles": {"HasTrailer", "HasThemeSong"},
        }
        if self.feature_filters:
            hd_titles.update(row_features)
        formats = set(query.get("VideoTypes", [""])[0].split(","))
        if self.video_source_filters and "VideoTypes" in query and not formats.issubset({"Dvd", "BluRay", "Iso"}):
            self.send_error(422)
            return
        row_formats = {"Alpha English and Spanish": "Dvd", "Beta English and Spanish": "BluRay", "Alpha ISO Copy": "Iso"}
        genres = query.get("Genres", [""])[0].split("|")
        row_genres = {"Alpha English and Spanish": "Action, Adventure",
                      "Beta English and Spanish": "Drama",
                      "Alpha Unselected Genre": "Mystery"}
        self.page([{"Id": f"{server}-dialogue-{index}", "Name": name, "Type": "Movie",
                    "ProductionYear": year, "OfficialRating": rating,
                    "Tags": [row_tags.get(name, "Archive")] if self.tag_facets else [],
                    "Genres": [row_genres.get(name, "Mystery")] if self.genre_facets else []}
                   for index, (name, year, rating, spoken, subtitle) in enumerate(rows)
                   if ("Years" not in query or str(year) in years)
                   and ("OfficialRatings" not in query or rating in ratings)
                   and ("AudioLanguages" not in query or spoken in audio)
                   and ("SubtitleLanguages" not in query or subtitle in subtitles)
                   and ("Tags" not in query or row_tags.get(name, "Archive") in tags)
                   and ("Genres" not in query or row_genres.get(name, "Mystery") in genres)
                   and (not self.quality_filters or hd is None or (name in hd_titles) == (hd == "true"))
                   and (not self.feature_filters or requested_features.issubset(row_features.get(name, ())))
                   and (not self.video_source_filters or "VideoTypes" not in query or row_formats.get(name) in formats)])

    def content_rating_page(self, server, query):
        rows = [("G", 2019), ("PG", 2019)] if server == "alpha" else [("R", 2026)]
        years = query.get("Years", [""])[0].split(",")
        ratings = query.get("OfficialRatings", [""])[0].split("|")
        self.page([{"Id": f"{server}-{rating}", "Name": f"{server.title()} {rating} Movie",
                    "Type": "Movie", "ProductionYear": year, "OfficialRating": rating}
                   for rating, year in rows if ("Years" not in query or str(year) in years)
                   and ("OfficialRatings" not in query or rating in ratings)])

    def merged_alphabet_page(self, server, query):
        fields = query.get("Fields", [""])[0].split(",")
        if (query.get("Recursive") != ["true"] or query.get("SortBy") != ["SortName"] or
                query.get("SortOrder") != ["Ascending"] or "SortName" not in fields):
            self.send_error(422)
            return
        if server == "beta":
            self.send_error(503)
            return
        offset = query.get("StartIndex")
        if query.get("IsFavorite") == ["true"] and offset == ["0"]:
            self.page([{"Id": "merged-favorite", "Name": "Favorite Film", "Type": "Movie",
                        "UserData": {"IsFavorite": True}}])
        elif offset == ["0"] and "IsFavorite" not in query:
            first = [{"Id": f"merged-before-{index}", "Name": f"A Film {index:02}", "Type": "Movie"}
                     for index in range(60)]
            self.reply({"Items": first, "TotalRecordCount": 61})
        elif offset == ["60"] and "IsFavorite" not in query:
            self.merged_alphabet_pending.set()
            if not self.merged_alphabet_released.wait(20):
                self.send_error(504)
                return
            try:
                self.reply({"Items": [{"Id": "shared", "Name": "A Later Film", "Type": "Movie", "SortName": "Žebra"}],
                            "TotalRecordCount": 61})
            except (BrokenPipeError, ConnectionResetError):
                pass
        else:
            self.send_error(422)

    def alphabet_page(self, query):
        sort = query.get("SortBy")
        offset = query.get("StartIndex")
        if sort == ["DateCreated"] and offset == ["0"] and query.get("SortOrder") == ["Descending"]:
            self.page([{"Id": "alphabet-newest", "Name": "Newest Film", "Type": "Movie"}])
            return
        fields = query.get("Fields", [""])[0].split(",")
        if sort != ["SortName"] or query.get("SortOrder") != ["Ascending"] or "SortName" not in fields:
            self.send_error(422)
            return
        first = [{"Id": "alphabet-symbol", "Name": "42nd Street", "Type": "Movie"}]
        first += [{"Id": f"alphabet-before-{index}", "Name": f"Before Film {index:02}", "Type": "Movie"}
                  for index in range(35)]
        second = [{"Id": "alphabet-accent", "Name": "A Later Film", "Type": "Movie", "SortName": "Žebra"}]
        second += [{"Id": f"alphabet-after-{index}", "Name": f"Zeta Film {index:02}", "Type": "Movie"}
                   for index in range(35)]
        if offset == ["0"]:
            self.reply({"Items": first, "TotalRecordCount": len(first) + len(second)})
        elif offset == [str(len(first))]:
            self.reply({"Items": second, "TotalRecordCount": len(first) + len(second)})
        else:
            self.send_error(422)



    requests_first_titles = {
        "Discover Needle": (None, 5500, "Remembered Discover Result"),
        "Request Needle": ("request", 5511, "Typed Request Movie"),
        "Manual Needle": ("manual", 5512, "Delayed Manual Test Request"),
        "Fresh Request": (None, 5513, "Fresh Authorized Request"),
        "Stale Request": ("stale", 5514, "Stale Unauthorized Profile Result"),
    }

    def requests_first_control(self):
        if self.path == "/requests-first/receipt":
            with self.requests_first_lock:
                self.reply({"searches": self.requests_first_searches[:], "detailReads": self.requests_first_details[:],
                            "mutations": self.requests_first_mutations[:]})
            return
        parts = self.path.split("/")
        if len(parts) != 4:
            self.send_error(404)
            return
        _, _, action, key = parts
        if key not in self.requests_first_pending:
            self.send_error(404)
        elif action == "pending":
            self.reply(self.requests_first_pending[key].is_set())
        elif action == "release":
            self.requests_first_release[key].set()
            self.reply({})
        else:
            self.send_error(404)

    def requests_first_results(self, server, query):
        term = query["query"][0]
        if query != {"query": [term], "page": ["1"]}:
            self.send_error(422)
            return
        with self.requests_first_lock:
            self.requests_first_searches.append({"term": term, "server": server})
        key, identifier, title = self.requests_first_titles[term]
        if key:
            self.requests_first_pending[key].set()
            if not self.requests_first_release[key].wait(timeout=90):
                self.send_error(504)
                return
        try:
            self.reply({"page": 1, "totalPages": 1, "results": [
                {"id": identifier, "mediaType": "movie", "title": title}
            ]})
        except (BrokenPipeError, ConnectionResetError):
            pass

    def search_group_control(self):
        if self.path == "/group-search/requests":
            with self.search_group_lock:
                self.reply(self.search_group_requests[:])
            return
        parts = self.path.split("/")
        if len(parts) != 4:
            self.send_error(404)
            return
        _, _, action, key = parts
        if key not in self.search_group_pending:
            self.send_error(404)
        elif action == "pending":
            self.reply(self.search_group_pending[key].is_set())
        elif action == "release":
            self.search_group_release[key].set()
            self.reply({})
        else:
            self.send_error(404)

    def search_group_page(self, server, term, query):
        types = query.get("IncludeItemTypes", [None])[0]
        parent = query.get("ParentId", [None])[0]
        limit = query.get("Limit")
        exclusions = query.get("ExcludeItemTypes")
        shape = "invalid"
        if query.get("Recursive") == ["true"]:
            if parent == "books" and limit == ["24"] and types in ("Book", "AudioBook") and not exclusions:
                shape = "scoped"
            elif parent is None and limit == ["240"] and not types and exclusions == [
                "Person,Studio,Genre,MusicGenre,TvChannel"
            ]:
                shape = "initial"
            elif parent is None and limit == ["24"] and types and not exclusions:
                shape = "refill"
            elif parent is None and limit == ["60"] and types and not exclusions:
                shape = "legacy"

        with self.search_group_lock:
            self.search_group_requests.append({"server": server, "term": term, "shape": shape, "types": types})
        if shape == "invalid" or server not in ("scope", "beta"):
            self.send_error(422)
            return

        def item(identifier, name, kind="Movie"):
            return {"Id": identifier, "Name": name, "Type": kind}

        if term == "scoped needle" and shape == "scoped":
            if types == "Book":
                self.page([item(f"group-book-{index}", f"Scoped Book {index + 1}", "Book") for index in range(24)])
            else:
                self.page([item("group-audiobook", "Scoped Audiobook", "AudioBook")])
            return
        short = {
            "short needle": item("group-short", "Short Signal"),
            "fresh needle": item("group-fresh", "Fresh Signal"),
        }
        if server == "beta":
            self.page([item("group-new-profile", "New Profile Signal")] if term == "profile needle" else [])
        elif term in short:
            self.page([short[term]])
        elif term == "scoped needle":
            self.page([])
        elif shape in ("initial", "legacy"):
            primary = item("group-movie-primary", "Primary Movie")
            program = item("group-program", "Atlas Program", "Program")
            episodes = [item(f"group-episode-{index}", f"Atlas Episode {index + 1}", "Episode") for index in range(238)]
            self.page([primary, program, *episodes] if shape == "initial" else [primary, *episodes[:59]])
        elif shape == "refill":
            if types == "Folder,CollectionFolder,UserView":
                self.send_error(503)
            elif types == "Movie" and term in ("stale needle", "profile needle"):
                key = term.split()[0]
                self.search_group_pending[key].set()
                if not self.search_group_release[key].wait(timeout=90):
                    self.send_error(504)
                    return
                try:
                    self.page([item("group-delayed", "Delayed Old Movie")])
                except (BrokenPipeError, ConnectionResetError):
                    pass
            else:
                responses = {
                    "Movie": [item("group-movie-primary", "Primary Movie"), item("group-movie-recovered", "Recovered Movie")],
                    "Series": [item("group-series", "Atlas Recovered Show", "Series")],
                    "BoxSet": [item("group-collection", "Atlas Recovered Collection", "BoxSet")],
                }
                self.page(responses.get(types, []))
        else:
            self.page([])

    def serve_home_next_up_cutoff(self, server, path, query):
        if server not in ("scope", "seerr") or path not in ("/UserItems/Resume", "/Shows/NextUp"):
            return False
        next_up = path == "/Shows/NextUp"
        if query.get("Limit") != ["18"] or query.get("StartIndex") not in (None, ["18"]):
            self.send_error(422)
            return True
        offset = int(query.get("StartIndex", ["0"])[0])
        now = datetime.now(timezone.utc)
        cutoff = query.get("NextUpDateCutoff", [None])[0]
        if next_up and (query.get("UserId") != ["fixture"] or "SeriesId" in query or "LegacyNextUp" in query):
            self.send_error(422)
            return True
        if not next_up and (cutoff is not None or query.get("MediaTypes") != ["Video"]):
            self.send_error(422)
            return True
        try:
            days = (now - datetime.fromisoformat(cutoff.replace("Z", "+00:00"))).total_seconds() / 86400 if cutoff else None
        except (AttributeError, TypeError, ValueError):
            self.send_error(422)
            return True
        with self.next_up_cutoff_lock:
            self.next_up_cutoff_requests.append({"server": server, "path": path, "offset": offset, "cutoff": cutoff,
                                                 "recordedAt": now.timestamp(), "user": query.get("UserId", [None])[0]})
        if not offset:
            suffix = str(round(days)) if days is not None else "unlimited"
            item = ({"Id": f"cutoff-next-{suffix}", "Name": f"Next Up {suffix}", "Type": "Episode"}
                    if next_up else {"Id": "cutoff-resume", "Name": "Cutoff Resume", "Type": "Movie"})
            self.reply({"Items": [item] * 18, "TotalRecordCount": 20})
            return True
        held = next_up and self.next_up_cutoff_hold.is_set() and not self.next_up_cutoff_release.is_set()
        if held:
            self.next_up_cutoff_held.set()
            self.next_up_cutoff_release.wait(timeout=90)
        try:
            item = ({"Id": "cutoff-next-retired" if held else "cutoff-next-page", "Name": "Next Up Page", "Type": "Episode"}
                    if next_up else {"Id": "cutoff-resume-page", "Name": "Resume Page", "Type": "Movie"})
            self.reply({"Items": [item] * 2, "TotalRecordCount": 20})
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            if held:
                self.next_up_cutoff_finished.set()
        return True

    def serve_home_activity_paging(self, server, path, query):
        if server not in ("scope", "seerr"):
            return False
        initial_resume = {"Id": "paging-resume-start", "Name": "First Resume Card", "Type": "Movie",
                          "UserData": {"LastPlayedDate": "2026-11-12T10:00:00Z"}}
        initial_next = {"Id": "paging-next-start", "Name": "First Next Up Card", "Type": "Episode",
                        "UserData": {"LastPlayedDate": "2026-11-11T10:00:00Z"}}
        if path == "/Users/fixture/Items/paging-next-later":
            self.reply({"Id": "paging-next-later", "Type": "Episode", "Name": "Exact Paged Episode Details"})
            return True
        if path not in ("/UserItems/Resume", "/Shows/NextUp"):
            return False
        kind = "resume" if path == "/UserItems/Resume" else "next"
        if query.get("Limit") != ["18"] or (kind == "resume" and query.get("MediaTypes") != ["Video"]) or (
                kind == "next" and (query.get("UserId") != ["fixture"] or "EnableResumable" in query)):
            self.send_error(422)
            return True
        if query.get("StartIndex") in (None, ["0"]):
            if server == "seerr" and kind == "next":
                self.page([initial_next])
            else:
                self.reply({"Items": [initial_resume if kind == "resume" else initial_next] * 18,
                            "TotalRecordCount": 20})
            return True
        offset = int(query["StartIndex"][0])
        with self.activity_paging_lock:
            retry = any(request == {"server": server, "source": kind, "offset": 18, "status": 503}
                        for request in self.activity_paging_requests)
            status = 422 if offset != 18 else 503 if server == "scope" and kind == "next" and not retry else 200
            self.activity_paging_requests.append({"server": server, "source": kind, "offset": offset, "status": status})
        if status != 200:
            self.send_error(status)
        elif server == "seerr":
            self.activity_paging_pending.set()
            self.activity_paging_release.wait(timeout=35)
            try:
                self.reply({"Items": [initial_resume, {"Id": "paging-retired", "Type": "Movie", "Name": "Retired Paging Result"}],
                            "TotalRecordCount": 20})
            except (BrokenPipeError, ConnectionResetError):
                pass
        elif kind == "resume":
            self.reply({"Items": [initial_resume, {"Id": "paging-resume-later", "Name": "Paged Resume Card", "Type": "Movie",
                                                    "UserData": {"LastPlayedDate": "2026-12-02T10:00:00Z"}}],
                        "TotalRecordCount": 20})
        else:
            self.reply({"Items": [initial_next, {"Id": "paging-next-later", "Name": "Paged Next Up Card", "Type": "Episode",
                                                  "UserData": {"LastPlayedDate": "2026-12-04T10:00:00Z"}}],
                        "TotalRecordCount": 20})
        return True

    def serve_combined_home_activity(self, server, path):
        def item(item_id, title, kind="Episode", played=None):
            result = {"Id": item_id, "Name": title, "Type": kind}
            if played is not None:
                result["UserData"] = {"LastPlayedDate": played, "PlaybackPositionTicks": 600000000}
            return result

        if path == "/UserItems/Resume":
            if server == "seerr":
                self.send_error(503)
            elif server == "scope":
                self.page([
                    item("combined-repeat", "Resume Copy", played="2026-11-09T10:00:00Z"),
                    item("combined-old", "Older Watched Film", "Movie", "2026-11-04T10:00:00Z"),
                ])
            elif server in ("alpha", "beta"):
                self.page([item("resume-shared", f"{server.title()} Resume Film", "Movie", "2026-12-02T20:00:00Z")])
            else:
                return False
        elif path == "/Shows/NextUp":
            if server == "scope":
                self.page([
                    item("combined-repeat", "Duplicate Next Up Copy", played="2026-11-10T10:00:00Z"),
                    item("combined-next", "Newest Next Episode", played="2026-11-12T10:00:00Z"),
                    item("combined-undated", "Undated Next Episode"),
                ])
            elif server == "seerr":
                self.page([item("combined-partial", "Surviving Next Episode")])
            elif server in ("alpha", "beta"):
                self.page([{**item("next-shared", f"{server.title()} Next Episode"), "SeriesId": "next-series"}])
            else:
                return False
        elif server == "scope" and path == "/Users/fixture/Items/combined-next":
            self.reply(item("combined-next", "Exact Combined Next Episode Details"))
        elif server == "seerr" and path == "/Users/fixture/Items/combined-partial":
            self.reply(item("combined-partial", "Exact Surviving Episode Details"))
        else:
            return False
        return True

    def page(self, items):
        self.reply({"Items": items, "TotalRecordCount": len(items)})

    def reply(self, value):
        data = json.dumps(value).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--latest-paging", action="store_true")
    parser.add_argument("--latest-visibility", action="store_true")
    parser.add_argument("--library-navigation", action="store_true")
    parser.add_argument("--home-genres", action="store_true")
    parser.add_argument("--home-studios", action="store_true")
    parser.add_argument("--title-studios", action="store_true")
    parser.add_argument("--recently-released", action="store_true")
    parser.add_argument("--home-genre-artwork", action="store_true")
    parser.add_argument("--library-filters", action="store_true")
    parser.add_argument("--library-alphabet", action="store_true")
    parser.add_argument("--merged-library-alphabet", action="store_true")
    parser.add_argument("--year-facets", action="store_true")
    parser.add_argument("--content-rating-facets", action="store_true")
    parser.add_argument("--language-facets", action="store_true")
    parser.add_argument("--tag-facets", action="store_true")
    parser.add_argument("--genre-facets", action="store_true")
    parser.add_argument("--quality-filters", action="store_true")
    parser.add_argument("--feature-filters", action="store_true")
    parser.add_argument("--video-source-filters", action="store_true")
    parser.add_argument("--series-status-filter", action="store_true")
    parser.add_argument("--my-rating-filter", action="store_true")
    parser.add_argument("--last-played-sort", action="store_true")
    parser.add_argument("--runtime-sort", action="store_true")
    parser.add_argument("--critic-sort", action="store_true")
    parser.add_argument("--trailer-fallback", action="store_true")
    parser.add_argument("--personal-rating", action="store_true")
    parser.add_argument("--search-games", action="store_true")
    parser.add_argument("--requests-first-search", action="store_true")
    parser.add_argument("--combined-home-activity", action="store_true")
    parser.add_argument("--home-activity-paging", action="store_true")
    parser.add_argument("--home-next-up-cutoff", action="store_true")
    parser.add_argument("--jellyfin-search-groups", action="store_true")
    parser.add_argument("--seasonal-home", action="store_true")
    parser.add_argument("--seasonal-suggestions", action="store_true")
    parser.add_argument("--seasonal-legacy-imdb", action="store_true")
    parser.add_argument("--media-bar-logo", action="store_true")
    parser.add_argument("--media-bar-layout", action="store_true")
    parser.add_argument("--media-bar-sources", action="store_true")
    parser.add_argument("--home-row-images", action="store_true")
    parser.add_argument("--home-row-image-sync", action="store_true")
    args = parser.parse_args()
    FixtureHandler.latest_paging = args.latest_paging
    FixtureHandler.latest_visibility = args.latest_visibility
    FixtureHandler.library_navigation = args.library_navigation
    if args.library_navigation:
        FixtureHandler.latest_visibility_config["LatestItemsExcludes"] = ["secondary"]
    FixtureHandler.home_genres = args.home_genres or args.home_genre_artwork
    FixtureHandler.home_genre_artwork = args.home_genre_artwork
    FixtureHandler.home_studios = args.home_studios
    FixtureHandler.title_studios = args.title_studios
    FixtureHandler.recently_released = args.recently_released
    FixtureHandler.library_filters = args.library_filters
    FixtureHandler.library_alphabet = args.library_alphabet
    FixtureHandler.merged_library_alphabet = args.merged_library_alphabet
    FixtureHandler.year_facets = args.year_facets
    FixtureHandler.feature_filters = args.feature_filters or args.video_source_filters
    FixtureHandler.quality_filters = args.quality_filters or FixtureHandler.feature_filters
    FixtureHandler.genre_facets = args.genre_facets or FixtureHandler.quality_filters
    FixtureHandler.tag_facets = args.tag_facets or FixtureHandler.genre_facets
    FixtureHandler.language_facets = (args.language_facets or FixtureHandler.tag_facets or
                                      args.series_status_filter or args.my_rating_filter or args.last_played_sort or
                                      args.runtime_sort or args.critic_sort)
    FixtureHandler.content_rating_facets = args.content_rating_facets or FixtureHandler.language_facets
    FixtureHandler.video_source_filters = args.video_source_filters
    FixtureHandler.series_status_filter = args.series_status_filter
    FixtureHandler.my_rating_filter = args.my_rating_filter
    FixtureHandler.last_played_sort = args.last_played_sort
    FixtureHandler.runtime_sort = args.runtime_sort
    FixtureHandler.critic_sort = args.critic_sort
    FixtureHandler.trailer_fallback = args.trailer_fallback
    FixtureHandler.personal_rating = args.personal_rating
    FixtureHandler.search_games = args.search_games
    FixtureHandler.requests_first_search = args.requests_first_search
    FixtureHandler.combined_home_activity = args.combined_home_activity
    FixtureHandler.home_activity_paging = args.home_activity_paging
    FixtureHandler.home_next_up_cutoff = args.home_next_up_cutoff
    FixtureHandler.jellyfin_search_groups = args.jellyfin_search_groups
    FixtureHandler.seasonal_home = args.seasonal_home or args.seasonal_suggestions or args.seasonal_legacy_imdb
    FixtureHandler.seasonal_suggestions = args.seasonal_suggestions or args.seasonal_legacy_imdb
    FixtureHandler.seasonal_legacy_imdb = args.seasonal_legacy_imdb
    FixtureHandler.media_bar_logo = args.media_bar_logo
    FixtureHandler.media_bar_layout = args.media_bar_layout
    FixtureHandler.media_bar_sources = args.media_bar_sources
    FixtureHandler.home_row_images = args.home_row_images or args.home_row_image_sync
    FixtureHandler.home_row_image_sync = args.home_row_image_sync
    with ThreadingHTTPServer(("127.0.0.1", args.port), FixtureHandler) as server:
        print(f"MOONFIN_FEDERATED_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
