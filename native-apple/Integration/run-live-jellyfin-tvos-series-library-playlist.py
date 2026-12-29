#!/usr/bin/env python3
"""Exercise an exact Series addition into one owned private stock Jellyfin playlist."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
import time
from urllib.parse import urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
SERIES = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-search-tv-titles.py"))
BROWSE = SERIES["BROWSE"]
DVR = SERIES["DVR"]
TESTS = (SERIES["TV_SEED"], "MoonfinNativeTVUITests/MoonfinUITests/"
         "testStockJellyfinAppleTVLibrarySeriesAddsOnlyExactEpisodesToOwnedPrivatePlaylist")
IPHONE_TEST = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneLibrarySeriesContextActionsAndPrivatePlaylist"
CREATE_TESTS = {
    "iphone": ("MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneLibrarySeriesCreatesExactPrivatePlaylist",),
    "tvos": (SERIES["TV_SEED"], "MoonfinNativeTVUITests/MoonfinUITests/testStockJellyfinAppleTVLibrarySeriesCreatesExactPrivatePlaylist"),
}
SEARCH_TESTS = {
    "iphone": ("MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneSearchSeriesUsesOnlyOwnedPrivatePlaylists",),
    "tvos": (SERIES["TV_SEED"], "MoonfinNativeTVUITests/MoonfinUITests/testStockJellyfinAppleTVSearchSeriesUsesOnlyOwnedPrivatePlaylists"),
}
CREATED_NAME = "Exact Series Queue"
SEARCH_CREATED_NAME = "Search Series Queue"
LIBRARY_NAME = "Series Playlist Archive"
TARGET_NAME = "Quill Expansion"
PEER_NAME = "Quill Neighbor"
TARGET_GENRES = ("Action", "Drama")
BLOCKED_TAG = "Fixture Unavailable Leaf"
COUNTS = (2, 33, 33)


def arrange_media(root, admin):
    template = BROWSE["create_playback_template"](root)
    for title, counts, genres in ((TARGET_NAME, COUNTS, TARGET_GENRES), (PEER_NAME, (0, 2), ("Family",))):
        folder = root / "media" / title
        folder.mkdir()
        labels = "".join(f"<genre>{genre}</genre>" for genre in genres)
        (folder / "tvshow.nfo").write_text(f"<tvshow><title>{title}</title>{labels}</tvshow>\n")
        for season, count in enumerate(counts):
            for number in range(1, count + 1):
                directory = folder / f"Season {season:02}"
                directory.mkdir(exist_ok=True)
                base = directory / f"{title} S{season:02}E{number:02}"
                os.link(template, base.with_suffix(".mp4"))
                tags = f"<tag>{BLOCKED_TAG}</tag>" if title == TARGET_NAME and (season, number) == (2, 2) else ""
                base.with_suffix(".nfo").write_text(f"<episodedetails><title>Reverse {99 - number:02} in {season}</title>"
                    f"<season>{season}</season><episode>{number}</episode>{tags}</episodedetails>\n")
    admin.add_library(LIBRARY_NAME, "tvshows", "/media")
    admin.request("/Library/Refresh", "POST")


def prepare(root, address, *, iphone=False):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    if iphone:
        configuration = admin.request("/System/Configuration")
        configuration["MinResumeDurationSeconds"] = 0
        admin.request("/System/Configuration", "POST", configuration)
    username = "quill-owner-" + secrets.token_hex(4)
    owner, owner_id, password = SERIES["sign_in"](address, admin, username, "quill-stock-series-playlist-owner")
    peer, peer_id, _ = SERIES["sign_in"](address, admin, "quill-peer-" + secrets.token_hex(4), "quill-stock-series-playlist-peer")
    arrange_media(root, admin)

    def episodes(series_id):
        return owner.request(f"/Shows/{series_id}/Episodes?" + urlencode(dict(UserId=owner_id, Fields="Tags")))["Items"]

    for _ in range(55):
        libraries = {item["Name"]: item["Id"] for item in owner.request(f"/Users/{owner_id}/Views")["Items"]}
        items = owner.request(f"/Users/{owner_id}/Items?Recursive=true&IncludeItemTypes=Series")["Items"]
        shows = {item["Name"]: item["Id"] for item in items}
        if LIBRARY_NAME in libraries and set(shows) == {TARGET_NAME, PEER_NAME}:
            target, neighbor = shows[TARGET_NAME], shows[PEER_NAME]
            complete, outside = episodes(target), episodes(neighbor)
            if len(complete) == sum(COUNTS) and len(outside) == 2:
                break
        time.sleep(1)
    else:
        raise RuntimeError("Stock did not index the two exact Series and the cross-season Episodes.")

    blocked, = [item["Id"] for item in complete if BLOCKED_TAG in item["Tags"]]
    policy = admin.request(f"/Users/{owner_id}")["Policy"]
    admin.request(f"/Users/{owner_id}/Policy", "POST", policy | {"BlockedTags": [BLOCKED_TAG]})
    expected = [item["Id"] for item in episodes(target)]
    assert expected == [item["Id"] for item in complete if item["Id"] != blocked]
    assert all(item["Type"] == "Episode" and item["SeriesId"] == target for item in episodes(target))
    assert len(expected) == 67

    def create(account, viewer_id, name, ids, public=False):
        return account.request("/Playlists", "POST", dict(Name=name, Ids=ids, UserId=viewer_id,
                                                         IsPublic=public, OpenAccess=public))["Id"]

    seed = outside[0]["Id"]
    selected = create(owner, owner_id, "Quill Owned Playlist", [seed, expected[0]])
    alternate = create(owner, owner_id, "Quill Stale Playlist", [seed])
    public = create(owner, owner_id, "Quill Public Playlist", [seed], public=True)
    peer_list = create(peer, peer_id, "Quill Private Peer Playlist", [seed])
    prefix = [seed, expected[0]] + ([expected[0], expected[-1], seed] * 20)
    owner.request(f"/Playlists/{selected}/Items?" + urlencode(dict(Ids=",".join(prefix[2:]))), "POST")

    def playlist_rows(account, viewer_id, playlist):
        path = f"/Playlists/{playlist}/Items?" + urlencode(dict(UserId=viewer_id))
        return [[item["Id"], item["Type"], item.get("SeriesId"), item.get("PlaylistItemId")]
                for item in account.request(path)["Items"]]

    def status_snapshot():
        return dict(selected=playlist_rows(owner, owner_id, selected), stale=playlist_rows(owner, owner_id, alternate),
                    public=playlist_rows(owner, owner_id, public), peer=playlist_rows(peer, peer_id, peer_list))

    def make_stale_public():
        path = f"/Playlists/{alternate}"
        users = owner.request(path + "/Users")
        owner.request(path, "POST", dict(Name="Quill Stale Playlist", Ids=[seed], Users=users, OpenAccess=True, IsPublic=True))
        metadata = owner.request(path)
        assert metadata.get("OpenAccess", metadata.get("IsPublic")) is True

    initial = status_snapshot()
    assert [item[0] for item in initial["selected"]] == prefix
    assert len(initial["selected"]) == 62 and prefix.count(expected[0]) == 21
    stock = dict(library=libraries[LIBRARY_NAME], target=target, neighbor=neighbor, playlist=selected, stale=alternate,
                 public=public, peer=peer_list, expectedEpisodes=expected, blocked=blocked)
    def series_state(account, user, series):
        item = account.request(f"/Users/{user}/Items/{series}?Fields=RecursiveItemCount")
        children = account.request(f"/Shows/{series}/Episodes?" + urlencode(dict(UserId=user)))["Items"]
        assert item["Id"] == series and item["Type"] == "Series"
        assert all(row["SeriesId"] == series and row["Type"] == "Episode" for row in children)
        return dict(favorite=item["UserData"].get("IsFavorite"), watched=item["UserData"].get("Played"),
                    unwatched=item["UserData"].get("UnplayedItemCount"), count=item.get("RecursiveItemCount"),
                    children=[[row["Id"], row["UserData"]["Played"], row["UserData"]["PlaybackPositionTicks"]] for row in children])

    def series_actions_snapshot():
        return dict(neighbor=series_state(owner, owner_id, neighbor), peerNeighbor=series_state(peer, peer_id, neighbor))

    def created_playlist(name):
        query = urlencode(dict(Recursive="true", IncludeItemTypes="Playlist", SearchTerm=name))
        choices = owner.request(f"/Users/{owner_id}/Items?{query}")["Items"]
        playlist, = [item for item in choices if item["Name"] == name and item["Type"] == "Playlist"]
        item_id = playlist["Id"]
        path = f"/Playlists/{item_id}"
        visibility = owner.request(path)
        owned = isinstance(owner.request(path + "/Users"), list)
        peer_denied = True
        for route in (path + "/Users", path + "/Items?" + urlencode(dict(UserId=peer_id))):
            try:
                peer.request(route)
            except RuntimeError as error:
                peer_denied &= str(error).endswith(("HTTP 403", "HTTP 404"))
            else:
                peer_denied = False
        return dict(id=item_id, name=name, isPrivate=visibility.get("OpenAccess", visibility.get("IsPublic")) is False,
                    owned=owned, peerDenied=peer_denied, rows=playlist_rows(owner, owner_id, item_id))

    if iphone:
        authorized = episodes(target)
        earlier, = [episode for episode in authorized if (episode.get("ParentIndexNumber"), episode.get("IndexNumber")) == (1, 1)]
        resume, = [episode for episode in authorized if (episode.get("ParentIndexNumber"), episode.get("IndexNumber")) == (1, 2)]
        fresh, = [episode for episode in outside if (episode.get("ParentIndexNumber"), episode.get("IndexNumber")) == (1, 1)]
        owner.request(f"/UserPlayedItems/{earlier['Id']}", "POST")
        position = f"/UserItems/{resume['Id']}/UserData"
        owner.request(position, "POST", {"PlaybackPositionTicks": 180_000_000})
        assert owner.request(position)["PlaybackPositionTicks"] == 180_000_000
        related = owner.request("/Shows/NextUp?" + urlencode(dict(UserId=owner_id, SeriesId=target, Limit=1, EnableResumable="true")))["Items"]
        assert [child["Id"] for child in related] == [resume["Id"]]
        peer.request(f"/UserFavoriteItems/{neighbor}", "POST")
        peer.request(f"/UserItems/{fresh['Id']}/UserData", "POST", {"PlaybackPositionTicks": 310_000_000})
        for name, child in (("resume", resume), ("fresh", fresh)):
            media = owner.request(f"/Users/{owner_id}/Items/{child['Id']}?Fields=MediaSources")["MediaSources"]
            stock[name] = dict(item=child["Id"], source=media[0]["Id"], title=child["Name"])
    return (admin, (owner_id, username, password), stock, initial, status_snapshot,
            make_stale_public, series_actions_snapshot, created_playlist)


class Relay(BROWSE["SearchMoviePlaybackRelay"]):
    def do_POST(self):
        if self.path != "/fixture/unprivate":
            return self.exchange()
        server = self.server
        if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
            return self.reply(404)
        server.make_stale_public()
        with server.lock:
            server.receipt["madeStalePublic"] = True
        return self.reply(200, b"{}")

    def request_rejection(self, path, query, body):
        server = self.server
        if self.command == "POST" and path.startswith("/Playlists"):
            if path != f"/Playlists/{server.playlist}/Items" or query != {"ids": server.target} or not self.authorized():
                with server.lock:
                    server.receipt["unexpectedWrites"].append(path)
                return 403
        exact_destination = path == f"/Playlists/{server.playlist}/Items" and query.get("userid") == server.viewer_id
        if self.command == "GET" and exact_destination:
            authorized = self.authorized()
            with server.lock:
                if authorized and server.receipt["writes"] and not server.receipt["rejectedReadback"]:
                    server.receipt["rejectedReadback"] = True
                    return 503
        return super().request_rejection(path, query, body)

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        server = self.server
        authorized = self.authorized()
        if (self.command == "GET" and "limit" in query
                and path in {f"/Shows/{server.target}/Episodes", f"/Playlists/{server.playlist}/Items"}):
            page = dict(kind="series" if path.startswith("/Shows/") else "playlist", status=status,
                        offset=int(query.get("startindex", "0")), limit=int(query.get("limit", "0")),
                        authorized=authorized and query.get("userid") == server.viewer_id,
                        afterWrite=bool(server.receipt["writes"]))
            with server.lock:
                server.receipt["reads"].append(page)
        if self.command == "POST" and path == f"/Playlists/{server.playlist}/Items":
            with server.lock:
                server.receipt["writes"].append(dict(item=query.get("ids"), status=status, authorized=authorized, path=path))


class IPhoneActionsRelay(Relay):
    do_DELETE = BROWSE["LibraryRelay"].exchange

    def request_rejection(self, path, query, body):
        endpoint, _, item = path.rpartition("/")
        if self.command in {"POST", "DELETE"} and endpoint in {"/UserFavoriteItems", "/UserPlayedItems"}:
            if item != self.server.neighbor or not self.authorized() or "userid" in query:
                with self.server.lock:
                    self.server.receipt["unexpectedWrites"].append(path)
                return 403
        return super().request_rejection(path, query, body)

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        server = self.server
        endpoint, _, item = path.rpartition("/")
        if self.command in {"POST", "DELETE"} and endpoint in {"/UserFavoriteItems", "/UserPlayedItems"}:
            snapshot = server.mutation_snapshot()
            authorized = self.authorized()
            with server.lock:
                server.receipt["mutations"].append(dict(endpoint=endpoint, method=self.command, item=item,
                                                        status=status, authorized=authorized, snapshot=snapshot))
        elif self.command == "GET":
            if path == "/Shows/NextUp" and query.get("seriesid"):
                event, series = "nextUp", query["seriesid"]
            elif path.startswith("/Shows/") and path.endswith("/Episodes") and "limit" not in query:
                event, series = "episodes", path.split("/")[2]
            else:
                return
            authorized = self.authorized() and query.get("userid") == server.viewer_id
            with server.lock:
                server.receipt["seriesReads"].append(dict(event=event, series=series, status=status, authorized=authorized))


class SeriesCreateRelay(Relay):
    def do_POST(self):
        controls = {
            "/fixture/deny-series-page": ("deny_series_page", True),
            "/fixture/allow-series-page": ("deny_series_page", False),
            "/fixture/pause-create-verification": ("pause_create_verification", True),
            "/fixture/allow-create-verification": ("pause_create_verification", False),
        }
        if self.path not in controls:
            return self.exchange()
        server = self.server
        if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
            return self.reply(404)
        state, value = controls[self.path]
        with server.lock:
            setattr(server, state, value)
            body = json.dumps(server.receipt).encode()
        return self.reply(200, body)

    def catalog_rejection(self, path, query):
        server = self.server
        if self.command == "GET" and query.get("userid") == server.viewer_id and self.authorized():
            with server.lock:
                if (server.deny_series_page and path == f"/Shows/{server.target}/Episodes"
                        and query.get("startindex") == "60"):
                    server.receipt["stalePages"] += 1
                    return 404
                if (server.pause_create_verification and server.receipt["writes"]
                        and path == f"/Playlists/{server.receipt['writes'][0]['created']['id']}/Items"):
                    server.receipt["withheldVerification"] += 1
                    return 503
        return super().catalog_rejection(path, query)

    def request_rejection(self, path, query, body):
        if self.command != "POST" or path != "/Playlists":
            return super().request_rejection(path, query, body)
        server = self.server
        payload = json.loads(body)
        authorized = self.authorized() and not query and payload == {
            "UserId": server.viewer_id, "Name": CREATED_NAME, "Ids": [server.target], "IsPublic": False,
        }
        with server.lock:
            if not authorized or server.deny_series_page or server.receipt["writes"]:
                server.receipt["unexpectedWrites"].append(path)
                return 403
        return None

    def observe_response(self, path, query, body, status):
        server = self.server
        if self.command == "POST" and path == "/Playlists":
            payload = json.loads(body)
            created = server.created_playlist(payload["Name"]) if 200 <= status < 300 else None
            authorized = self.authorized()
            with server.lock:
                server.receipt["writes"].append(dict(items=payload["Ids"], name=payload["Name"],
                    status=status, authorized=authorized, created=created))
            return
        super().observe_response(path, query, body, status)
        if self.command == "GET" and "limit" in query and self.authorized():
            with server.lock:
                writes = server.receipt["writes"]
                if writes and path == f"/Playlists/{writes[0]['created']['id']}/Items":
                    server.receipt["createdReads"].append(dict(offset=int(query["startindex"]),
                        viewerMatches=query.get("userid") == server.viewer_id, status=status))


class SeriesSearchPlaylistRelay(Relay):
    def request_rejection(self, path, query, body):
        server = self.server
        if self.command == "POST" and path == "/Playlists":
            payload = json.loads(body)
            authorized = self.authorized() and not query and payload == dict(
                UserId=server.viewer_id, Name=SEARCH_CREATED_NAME, Ids=[server.target], IsPublic=False)
            with server.lock:
                if not authorized or server.receipt["creates"] or len(server.receipt["writes"]) != 1:
                    server.receipt["unexpectedWrites"].append(path)
                    return 403
            return None
        if self.command == "POST" and path == f"/Playlists/{server.playlist}/Items":
            with server.lock:
                if server.receipt["writes"]:
                    server.receipt["unexpectedWrites"].append(path)
                    return 403
        if self.command == "GET" and query.get("userid") == server.viewer_id and self.authorized():
            with server.lock:
                creates = server.receipt["creates"]
                if creates and path == f"/Playlists/{creates[0]['created']['id']}/Items" and not server.receipt["rejectedCreateReadback"]:
                    server.receipt["rejectedCreateReadback"] = True
                    return 503
        return super().request_rejection(path, query, body)

    def observe_response(self, path, query, body, status):
        server = self.server
        if self.command == "POST" and path == "/Playlists":
            payload = json.loads(body)
            result = server.created_playlist(payload["Name"]) if 200 <= status < 300 else None
            authorized = self.authorized()
            with server.lock:
                server.receipt["creates"].append(dict(items=payload["Ids"], name=payload["Name"],
                                                      status=status, authorized=authorized, created=result))
            return
        super().observe_response(path, query, body, status)
        if self.command != "GET":
            return
        authorized = self.authorized()
        with server.lock:
            if path == f"/Users/{server.viewer_id}/Items" and "searchterm" in query and "parentid" not in query:
                server.receipt["searchReads"].append(dict(term=query["searchterm"].casefold(), status=status, authorized=authorized))
            creates = server.receipt["creates"]
            if creates and path == f"/Playlists/{creates[0]['created']['id']}/Items":
                server.receipt["createdReads"].append(dict(offset=int(query["startindex"]), status=status,
                    authorized=authorized and query.get("userid") == server.viewer_id and query.get("limit") == "60"))


def assert_search_receipt(receipt, stock):
    assert_receipt(receipt, stock, search=True)
    queries = [row["term"] for row in receipt["searchReads"] if row["authorized"] and row["status"] == 200]
    assert queries.index(PEER_NAME.casefold()) < queries.index(TARGET_NAME.casefold())
    assert receipt["rejectedCreateReadback"]
    write, = receipt["creates"]
    assert write["items"] == [stock["target"]] and write["name"] == SEARCH_CREATED_NAME
    assert write["authorized"] and 200 <= write["status"] < 300
    created = write["created"]
    assert created["isPrivate"] and created["owned"] and created["peerDenied"]
    assert [row[0] for row in created["rows"]] == stock["expectedEpisodes"]
    assert all(row[1:3] == ["Episode", stock["target"]] for row in created["rows"])
    assert receipt["createdReads"] == [dict(offset=offset, status=200, authorized=True) for offset in (0, 60)]


def assert_create_receipt(receipt, stock):
    assert receipt["stalePages"] == receipt["withheldVerification"] == 1
    assert not receipt["unexpectedWrites"] and not receipt["transport"] and not receipt["wrongViewer"]
    assert receipt["initial"] == receipt["final"]
    write, = receipt["writes"]
    assert write["items"] == [stock["target"]] and write["name"] == CREATED_NAME
    assert write["authorized"] and 200 <= write["status"] < 300
    created = write["created"]
    assert created["name"] == CREATED_NAME and created["isPrivate"] and created["owned"] and created["peerDenied"]
    assert [row[0] for row in created["rows"]] == stock["expectedEpisodes"]
    assert all(row[1:3] == ["Episode", stock["target"]] for row in created["rows"])
    assert stock["blocked"] not in [row[0] for row in created["rows"]]
    assert [read["offset"] for read in receipt["reads"]] == [0, 0, 60]
    assert all(read["kind"] == "series" and read["limit"] == 60 and read["authorized"]
               and read["status"] == 200 and not read["afterWrite"] for read in receipt["reads"])
    assert receipt["createdReads"] == [dict(offset=offset, viewerMatches=True, status=200) for offset in (0, 60)]


def assert_iphone_actions(receipt, stock):
    starts = [event for event in receipt["transport"] if event["event"] == "start"]
    stops = [event for event in receipt["transport"] if event["event"] == "stop"]
    assert [(event["item"], event["source"], event["position"]) for event in starts] == [
        (stock["resume"]["item"], stock["resume"]["source"], 180_000_000),
        (stock["fresh"]["item"], stock["fresh"]["source"], 0)]
    assert len(stops) == 2 and len({event["session"] for event in starts}) == 2
    assert [(event["item"], event["source"], event["session"]) for event in starts] == [
        (event["item"], event["source"], event["session"]) for event in stops]
    assert all(event["authorized"] and event["status"] == 204 and event["method"] == "DirectPlay" for event in starts + stops)
    writes = receipt["mutations"]
    assert [(event["endpoint"], event["method"]) for event in writes] == [
        ("/UserFavoriteItems", "POST"), ("/UserPlayedItems", "POST"),
        ("/UserFavoriteItems", "DELETE"), ("/UserPlayedItems", "DELETE")]
    assert all(event["item"] == stock["neighbor"] and event["authorized"] and 200 <= event["status"] < 300 for event in writes)
    assert all(event["snapshot"]["peerNeighbor"] == receipt["initialActions"]["peerNeighbor"] for event in writes)
    assert receipt["finalActions"]["peerNeighbor"] == receipt["initialActions"]["peerNeighbor"]
    assert [(state["favorite"], state["watched"], state["unwatched"]) for state in (
        event["snapshot"]["neighbor"] for event in writes)] == [(True, False, 2), (True, True, 0), (False, True, 0), (False, False, 2)]
    assert all(child[1:] == [True, 0] for child in writes[1]["snapshot"]["neighbor"]["children"])
    assert all(child[1:] == [False, 0] for child in writes[-1]["snapshot"]["neighbor"]["children"])


def assert_receipt(receipt, stock, *, iphone=False, search=False):
    expected = stock["expectedEpisodes"]
    assert receipt["wrongViewer"] == receipt["outsidePages"] == 0
    assert (receipt["serverSearches"] > 0) == search
    assert receipt["madeStalePublic"] and receipt["rejectedReadback"]
    assert not receipt["unexpectedWrites"]
    if iphone:
        assert_iphone_actions(receipt, stock)
    else:
        assert not receipt["transport"]
    assert receipt["writes"] == [dict(item=stock["target"], status=204, authorized=True,
                                       path=f"/Playlists/{stock['playlist']}/Items")]
    initial, final = receipt["initial"], receipt["final"]
    prefix = initial["selected"]
    assert final["selected"][:len(prefix)] == prefix
    tail = final["selected"][len(prefix):]
    assert [item[0] for item in tail] == expected
    assert all(item[1:3] == ["Episode", stock["target"]] for item in tail)
    assert all(row[0] != stock["blocked"] for row in final["selected"])
    assert all(initial[key] == final[key] for key in ("stale", "public", "peer"))
    assert all(read["status"] == 200 and read["authorized"] and read["limit"] == 60 for read in receipt["reads"])
    assert [read["offset"] for read in receipt["reads"] if read["kind"] == "series"] == ([0, 60, 0, 60] if search else [0, 60])
    assert [read["offset"] for read in receipt["reads"] if read["kind"] == "playlist" and not read["afterWrite"]] == [0, 60]
    assert [read["offset"] for read in receipt["reads"] if read["kind"] == "playlist" and read["afterWrite"]] == [0, 60, 120]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="tvos")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--create", action="store_true", help="Verify an exact one-request private Series playlist creation.")
    mode.add_argument("--search", action="store_true", help="Verify exact add and create for a local Jellyfin Series result.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("Use a fresh result bundle.")
    iphone = args.platform == "iphone"
    tests = (SEARCH_TESTS[args.platform] if args.search else CREATE_TESTS[args.platform] if args.create
             else (IPHONE_TEST,) if iphone else TESTS)
    iphone_library_actions = iphone and not args.create and not args.search
    scheme = "MoonfinNative" if iphone else "MoonfinNativeTV"
    with TemporaryDirectory(prefix=f"moonfin-live-{args.platform}-series-library-playlist-") as temporary:
        root = Path(temporary)
        for name in ("media", "config", "cache"):
            (root / name).mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache", "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            (admin, (viewer, username, password), stock, initial, status_snapshot,
             make_stale_public, mutation_snapshot, created_playlist) = prepare(root, address, iphone=iphone_library_actions)
            print("Stock Jellyfin " + admin.request("/System/Info/Public")["Version"], flush=True)
            print("Verified 62 existing entries including duplicates and 67 authorized cross-season Series Episodes.", flush=True)
            handler = (SeriesSearchPlaylistRelay if args.search else SeriesCreateRelay if args.create
                       else IPhoneActionsRelay if iphone else Relay)
            with ThreadingHTTPServer(("127.0.0.1", 0), handler) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = viewer
                relay.owned, relay.other = stock["library"], ""
                relay.target, relay.playlist = stock["target"], stock["playlist"]
                relay.lock, relay.released = Lock(), Event()
                relay.released.set()
                relay.tokens, relay.movie_ids = set(), {stock["target"]}
                relay.make_stale_public = make_stale_public
                relay.receipt = dict(pages=[], heldPages=0, outsidePages=0, serverSearches=0, wrongViewer=0,
                                     details=[], transport=[], initial=initial, reads=[], writes=[], unexpectedWrites=[],
                                     madeStalePublic=False, rejectedReadback=False)
                if args.search:
                    relay.created_playlist = created_playlist
                    relay.receipt.update(creates=[], rejectedCreateReadback=False, createdReads=[], searchReads=[])
                elif args.create:
                    relay.deny_series_page = relay.pause_create_verification = False
                    relay.created_playlist = created_playlist
                    relay.receipt.update(stalePages=0, withheldVerification=0, createdReads=[])
                elif iphone_library_actions:
                    relay.neighbor = stock["neighbor"]
                    relay.movie_ids.update([stock["neighbor"], stock["resume"]["item"], stock["fresh"]["item"]])
                    relay.receipt.update(initialActions=mutation_snapshot(), mutations=[], seriesReads=[])
                    relay.mutation_snapshot = mutation_snapshot
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                relay_url = f"http://127.0.0.1:{relay.server_port}"
                env = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_URL": relay_url,
                    "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_USERNAME": username,
                    "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_TV_SEARCH_CATEGORIES_VIEWER": viewer,
                    "TEST_RUNNER_MOONFIN_TV_LIBRARY_SERIES_PLAYLIST_URL": relay_url,
                    "TEST_RUNNER_MOONFIN_TV_LIBRARY_SERIES_PLAYLIST_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_LIBRARY_SERIES_PLAYLIST_STOCK": json.dumps(stock),
                })
                if args.search:
                    env.update({"TEST_RUNNER_MOONFIN_SERIES_SEARCH_PLAYLIST_" + key: value for key, value in {
                        "URL": relay_url, "KEY": relay.fixture_key, "USER": username, "PASSWORD": password,
                        "STOCK": json.dumps(stock),
                    }.items()})
                elif args.create:
                    env.update({"TEST_RUNNER_MOONFIN_SERIES_LIBRARY_CREATE_" + key: value for key, value in {
                        "URL": relay_url, "KEY": relay.fixture_key, "USER": username, "PASSWORD": password,
                        "STOCK": json.dumps(stock),
                    }.items()})
                elif iphone_library_actions:
                    env.update({
                        "TEST_RUNNER_MOONFIN_IPHONE_LIBRARY_SERIES_ACTIONS_URL": relay_url,
                        "TEST_RUNNER_MOONFIN_IPHONE_LIBRARY_SERIES_ACTIONS_USER": username,
                        "TEST_RUNNER_MOONFIN_IPHONE_LIBRARY_SERIES_ACTIONS_PASSWORD": password,
                        "TEST_RUNNER_MOONFIN_IPHONE_LIBRARY_SERIES_ACTIONS_KEY": relay.fixture_key,
                        "TEST_RUNNER_MOONFIN_IPHONE_LIBRARY_SERIES_ACTIONS_STOCK": json.dumps(stock),
                    })
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                        "-derivedDataPath", str(args.derived_data.resolve()), "-jobs", "3", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", "-destination", "id=" + args.device, "-parallel-testing-enabled", "NO",
                        *("-only-testing:" + test for test in tests), "-resultBundlePath", str(args.result_bundle.resolve()),
                    ], check=True, env=env)
                    summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                                  "--path", str(args.result_bundle.resolve())]))
                    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
                finally:
                    relay.shutdown()
                    thread.join()
                    relay.receipt["final"] = status_snapshot()
                    if iphone_library_actions:
                        relay.receipt["finalActions"] = mutation_snapshot()
                    args.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
                if args.search:
                    assert_search_receipt(relay.receipt, stock)
                elif args.create:
                    assert_create_receipt(relay.receipt, stock)
                else:
                    assert_receipt(relay.receipt, stock, iphone=iphone)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
