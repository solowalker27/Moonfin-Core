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
PAGING_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoriteRowsPageAtTheFocusedTail"
HELD_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoriteRowsDiscardHeldPageAfterSortChange"
EPISODES_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoriteEpisodesKeepExactEpisodeAndViewer"
PEOPLE_UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinFavoritePeopleKeepPersonAndAppearanceScope"
ANCHOR_GENRE = "Quiet Anchor Fiction"
ACTOR_SERIES = "Paging Next Up Series 00"
PEER_SERIES = "Peer Shore Series"
SHARED_EPISODE_TITLE = "Z Shared Premiere"
ACTOR_EPISODE_OVERVIEW = "This synopsis belongs to the exact saved episode in the primary viewer’s series."
PEER_EPISODE_OVERVIEW = "This is the separate same-named episode from the peer viewer’s series."
PEER_EPISODE_TICKS = 140_000_000
ACTOR_PEOPLE = tuple(f"Favorite Performer {index:02}" for index in range(16)) + ("Z Avery Cove",)
PEER_PERSON = "Z Avery Coast"
NON_FAVORITE_PERSON = "Z Avery Cobalt"
PAGING_MOVIES = tuple(f"Favorite Paging Movie {i:02}" for i in range(31)) + (STUDIOS["TARGET"],)
PAGING_SERIES = tuple(f"Favorite Paging Series {i:02}" for i in range(18)) + (ACTOR_SERIES,)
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
    def reply(self, status, body=b"", content_type="application/json", headers=None):
        hold = False
        route = urlsplit(self.path)
        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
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
                    "event": "shelf" if limit in {15, 18} and types in {"Movie", "Series", "Episode", "Person", "MusicAlbum", "Audio"} else "library",
                    "authorized": authorized, "status": status, "types": types, "limit": limit, "offset": offset,
                    "sort": query.get("sortby"), "direction": query.get("sortorder"),
                    "recursive": query.get("recursive"), "total": response.get("TotalRecordCount"),
                    "ids": [item["Id"] for item in response.get("Items", [])],
                })
                hold = (self.server.holds_page and not self.server.receipt["held"] and role == "primary"
                        and authorized and status == 200 and limit == offset == 15 and types == "Movie"
                        and query.get("sortby") == "SortName" and query.get("sortorder") == "Ascending")
                if hold:
                    self.server.receipt["held"] = True
        if self.server.records_people and self.command == "GET" and status == 200 and content_type.startswith("application/json"):
            self.record_people_response(route.path, query, body)
        if hold:
            try:
                return GENRES["GenreRelay"].send_held_page(self, body, content_type)
            except (BrokenPipeError, ConnectionResetError):
                with self.server.lock:
                    self.server.receipt["heldConnectionClosed"] = True
                return
        return super().reply(status, body, content_type, headers)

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


def make_media(root, sorting, paging, episodes, people):
    STUDIOS["make_media"](root, selection=False)
    anchor, = root.glob("media/manual/Paging Resume Movie 00 (2025)/*.nfo")
    anchor.write_text(anchor.read_text().replace("</movie>", f"<genre>{ANCHOR_GENRE}</genre></movie>"))
    source, = root.glob("media/shows/Paging Next Up Series 00 (2025)/Season 01/*S01E01.mp4")
    shows = [PEER_SERIES]
    if sorting:
        shows.extend(name for name in SERIES_DATES if name != ACTOR_SERIES)
    if paging:
        shows.extend(PAGING_SERIES[:-1])
        movie_source, = root.glob(f"media/movies/{STUDIOS['TARGET']} (2025)/*.mp4")
        for name in PAGING_MOVIES[:-1]:
            folder = root / "media" / "movies" / f"{name} (2025)"
            folder.mkdir()
            os.link(movie_source, folder / f"{name}.mp4")
            (folder / f"{name}.nfo").write_text(f"<movie><title>{name}</title><year>2025</year></movie>\n")
    for name in shows:
        show = root / "media" / "shows" / f"{name} (2025)"
        season = show / "Season 01"
        season.mkdir(parents=True)
        (show / "tvshow.nfo").write_text(f"<tvshow><title>{name}</title><year>2025</year></tvshow>\n")
        target = season / f"{name} S01E01"
        os.link(source, target.with_suffix(".mp4"))
        title = SHARED_EPISODE_TITLE if episodes and name == PEER_SERIES else f"{name} Premiere"
        summary = f"<plot>{PEER_EPISODE_OVERVIEW}</plot>" if episodes and name == PEER_SERIES else ""
        target.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{title}</title>{summary}<season>1</season><episode>1</episode>"
            "<aired>2025-02-01</aired></episodedetails>\n"
        )
    if people:
        for directory, title, cast in (("movies", STUDIOS["TARGET"], ACTOR_PEOPLE),
                                       ("private", STUDIOS["PEER_PRIVATE"], [PEER_PERSON]),
                                       ("manual", "Paging Resume Movie 03", [NON_FAVORITE_PERSON])):
            nfo, = root.glob(f"media/{directory}/{title} (2025)/*.nfo")
            credits = "".join(f"<actor><name>{person}</name><role>Cast member</role></actor>" for person in cast)
            nfo.write_text(nfo.read_text().replace("</movie>", credits + "</movie>"))
    if episodes:
        for index in range(3, 20):
            title = SHARED_EPISODE_TITLE if index == 19 else f"Favorite Episode {index:02}"
            overview = ACTOR_EPISODE_OVERVIEW if index == 19 else f"The authorized favorite at episode {index}."
            target = source.parent / f"{ACTOR_SERIES} S01E{index:02}"
            os.link(source, target.with_suffix(".mp4"))
            target.with_suffix(".nfo").write_text(
                f"<episodedetails><title>{title}</title><plot>{overview}</plot><season>1</season><episode>{index}</episode>"
                f"<aired>2025-01-{index:02}</aired><dateadded>2024-01-{index:02} 12:00:00</dateadded></episodedetails>\n"
            )
    movie_dates = MOVIE_DATES if sorting else reverse_dates(PAGING_MOVIES) if paging else {}
    series_dates = SERIES_DATES if sorting else reverse_dates(PAGING_SERIES) if paging else {}
    for title, added in movie_dates.items():
        nfo, = root.glob(f"media/*/{title} (2025)/*.nfo")
        nfo.write_text(nfo.read_text().replace("</movie>", f"<dateadded>{added} 12:00:00</dateadded></movie>"))
    for title, added in series_dates.items():
        nfo = root / "media" / "shows" / f"{title} (2025)" / "tvshow.nfo"
        nfo.write_text(nfo.read_text().replace("</tvshow>", f"<dateadded>{added} 12:00:00</dateadded></tvshow>"))


def reverse_dates(titles):
    return {name: (date(2020, 6, 1) - timedelta(days=index)).isoformat() for index, name in enumerate(titles)}


def seed(address, sorting, paging, hold, episodes, people):
    stock, password, peer_password, read_bookmark = STUDIOS["seed"](address, selection=False)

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
                       query_items(primary, stock["viewer"], IncludeItemTypes="Movie,Series")}
        peer_items = {item["Name"]: item["Id"] for item in
                      query_items(peer, stock["peer"], IncludeItemTypes="Movie,Series")}
        actor_titles = set(PAGING_MOVIES + PAGING_SERIES) if paging else set(SERIES_DATES) if sorting else {ACTOR_SERIES}
        if actor_titles <= actor_items.keys() and PEER_SERIES in peer_items:
            break
        time.sleep(1)
    else:
        raise RuntimeError("The disposable Favorites titles did not finish indexing.")
    actor_favorites = (PAGING_MOVIES + PAGING_SERIES if paging else (*MOVIE_DATES, *SERIES_DATES)
                       if sorting else (STUDIOS["TARGET"], ACTOR_SERIES))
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
        for _ in range(35):
            children = {item["IndexNumber"]: item for item in query_items(
                primary, stock["viewer"], IncludeItemTypes="Episode", ParentId=actor_series
            )}
            peer_children = query_items(peer, stock["peer"], IncludeItemTypes="Episode", ParentId=peer_series)
            if set(range(1, 20)) <= children.keys() and len(peer_children) == 1:
                break
            time.sleep(1)
        else:
            raise RuntimeError("Stock Jellyfin did not index the separate Favorite Episodes editions.")
        episode_ids = [children[index]["Id"] for index in range(3, 20)]
        peer_item, = peer_children
        target, peer_episode = episode_ids[-1], peer_item["Id"]
        assert target != peer_episode and children[19]["Name"] == peer_item["Name"] == SHARED_EPISODE_TITLE
        assert children[19]["SeriesId"] == actor_series and peer_item["SeriesId"] == peer_series
        for client, viewer_id, ids, bookmark in ((primary, stock["viewer"], episode_ids, stock["ticks"]),
                                                  (peer, stock["peer"], [peer_episode], PEER_EPISODE_TICKS)):
            for item in ids:
                client.request(f"/UserFavoriteItems/{item}", "POST")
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

    def verify():
        item_types = "Movie,Series,Episode" if episodes else "Movie,Series"
        if episodes:
            actor_episode = stock["episodes"]["target"]
            peer_episode = stock["episodes"]["peer"]
            own = primary.request(f"/UserItems/{actor_episode}/UserData")
            peer_progress = peer.request(f"/UserItems/{peer_episode}/UserData")
            cross_actor = primary.request(f"/UserItems/{peer_episode}/UserData")
            cross_peer = peer.request(f"/UserItems/{actor_episode}/UserData")
            excluded = primary.request(f"/UserItems/{stock['episodes']['nonFavorite']}/UserData")
            movie = primary.request(f"/UserItems/{stock['target']}/UserData")
            assert not own["Played"] and own["PlaybackPositionTicks"] > stock["ticks"]
            assert not peer_progress["Played"] and peer_progress["PlaybackPositionTicks"] == PEER_EPISODE_TICKS
            assert all(not entry["Played"] and entry["PlaybackPositionTicks"] == 0
                       for entry in (cross_actor, cross_peer, excluded))
            assert not movie["Played"] and movie["PlaybackPositionTicks"] == stock["ticks"]
            check = {"storedTicks": own["PlaybackPositionTicks"], "peerEpisodeTicks": peer_progress["PlaybackPositionTicks"],
                     "crossViewerUntouched": True, "nonFavoriteUntouched": True, "movieUntouched": True}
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
            data = query_items(client, viewer_id, Filters="IsFavorite", IncludeItemTypes=item_types)
            assert {item["Id"] for item in data} == set(ids)
        return {**check, "primaryFavoritesUnchanged": True, "peerFavoritesUnchanged": True}

    return stock, password, peer_password, verify


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated Apple TV simulator ID.")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--sort", action="store_true", help="Verify native Favorites row field and direction.")
    modes.add_argument("--paging", action="store_true", help="Verify the focus-triggered typed Favorites continuation.")
    modes.add_argument("--episodes", action="store_true", help="Verify exact Favorite Episodes and same-title viewer isolation.")
    modes.add_argument("--people", action="store_true", help="Verify exact Favorite People and authorized filmography.")
    parser.add_argument("--hold", action="store_true", help="Hold the first genuine Movie continuation while changing sort.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.hold and not args.paging:
        parser.error("--hold requires --paging.")
    test = (PEOPLE_UI if args.people else EPISODES_UI if args.episodes else HELD_UI if args.hold
            else PAGING_UI if args.paging else SORT_UI if args.sort else UI)
    with TemporaryDirectory(prefix="moonfin-stock-jellyfin-favorite-rows-") as temporary:
        root = Path(temporary)
        for part in ("media", "config", "cache"):
            (root / part).mkdir()
        make_media(root, args.sort, args.paging, args.episodes, args.people)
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
            stock, password, peer_password, verify = seed(address, args.sort, args.paging, args.hold, args.episodes, args.people)
            with ThreadingHTTPServer(("127.0.0.1", 0), FavoritesRelay) as relay:
                relay.upstream, relay.fixture_key = urlsplit(address), secrets.token_urlsafe(24)
                relay.viewer_id, relay.peer_id = stock["viewer"], stock["peer"]
                relay.tokens, relay.viewer_tokens = set(), {}
                relay.lock = Lock()
                relay.released = Event()
                relay.holds_page = args.hold
                relay.records_people = args.people
                relay.receipt = {key: [] for key in ("catalog", "favorites", "people", "transport", "edl", "details", "shelves", "writes")}
                relay.receipt.update(held=False, heldChunks=0, released=False, heldConnectionClosed=False)
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                values = {
                    "URL": f"http://127.0.0.1:{relay.server_port}", "KEY": relay.fixture_key,
                    "PASSWORD": password, "PEER_PASSWORD": peer_password, "STOCK": json.dumps(stock),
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
