#!/usr/bin/env python3
"""Serve read-only administrator Content Analytics on disposable loopback."""

import argparse
import runpy
from pathlib import Path
from threading import Event
from urllib.parse import parse_qs, urlsplit

BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-media-summary-fixture.py")))
LIBRARIES = [{"ItemId": item_id, "Name": name, "CollectionType": collection_type} for item_id, name, collection_type in (
    ("m1", "Films", "movies"), ("h1", "Camera Roll", "homevideos"), ("c1", "Collections", "boxsets"),
    ("p1", "Playlists", "playlists"), ("v1", "Broadcasts", "live tv"),
)]
COUNTS = {("m1", "Movie"): 301, ("h1", "Video"): 4, ("h1", "Photo"): 0}
COMMON_QUERY = {"Recursive": ["true"], "EnableTotalRecordCount": ["true"]}
PAGE_QUERY = {"ParentId": ["m1"], "IncludeItemTypes": ["Movie"], **COMMON_QUERY, "Fields": ["Genres,MediaSources"],
              "SortBy": ["SortName"], "SortOrder": ["Ascending"], "Limit": ["300"],
              "EnableImageTypes": ["Primary"], "ImageTypeLimit": ["1"]}


class Fixture(BASE["Fixture"]):
    analytics = []
    rejected = []
    held = Event()
    released = Event()
    revoked = Event()
    inventory = LIBRARIES
    counts = COUNTS
    insight_pages = {"m1": {"0", "300"}}
    insight_parameters = {}

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        if path.startswith("/analytics-fixture/"):
            command = path.rsplit("/", 1)[-1]
            if command == "state":
                with self.lock:
                    return self.reply({"reads": self.analytics, "writes": self.writes,
                                       "held": self.held.is_set(), "rejected": self.rejected})
            if command == "revoke-and-release":
                self.revoked.set()
                self.released.set()
                return self.reply({})
            if command == "restore":
                self.revoked.clear()
                return self.reply({})
            return self.reply({}, 404)
        auth = self.headers.get("Authorization", "")
        admin = 'Token="fixture-admin"' in auth
        if path == "/Users/Me" and admin and self.revoked.is_set():
            return self.reply({"Id": "admin", "Policy": {"IsAdministrator": False, "IsDisabled": False}})
        if path == "/Library/VirtualFolders" and admin and not self.revoked.is_set():
            return self.reply(self.inventory)
        query = parse_qs(url.query)
        if path != "/Items" or query == BASE["BOOK_QUERY"]:
            return super().do_GET()
        parent = query.get("ParentId", [""])[0]
        item_type = query.get("IncludeItemTypes", [""])[0]
        with self.lock:
            self.analytics.append({"path": path, "query": query})
            if not admin or self.revoked.is_set():
                self.rejected.append("An unauthorized profile read analytics")
                return self.reply({}, 403)
        count_query = {"ParentId": [parent], "IncludeItemTypes": [item_type], "Limit": ["1"], **COMMON_QUERY}
        if query == count_query and (parent, item_type) in self.counts:
            return self.reply({"TotalRecordCount": self.counts[(parent, item_type)], "Items": []})
        start = query.get("StartIndex", [""])[0]
        if self.accepts_insight_page(parent, start, query):
            return self.insights_page(parent, int(start))
        with self.lock:
            self.rejected.append(f"Unexpected analytics read: {self.path}")
        return self.reply({}, 422)


    def accepts_insight_page(self, parent, start, query):
        expected = {**PAGE_QUERY, "ParentId": [parent], "StartIndex": [start], **self.insight_parameters.get(parent, {})}
        return start in self.insight_pages.get(parent, ()) and query == expected

    def insights_page(self, parent, start):
        if start == 0 and not self.held.is_set():
            self.held.set()
            self.released.wait(45)
        rows = [{"Id": f"film-{index}", "Name": f"Film {index}", "Type": "Movie", "ProductionYear": 2024,
                 "OfficialRating": "PG", "Genres": ["Drama"],
                 "MediaSources": [{"Container": "mkv", "MediaStreams": [{"Type": "Video", "Codec": "hevc"}]}]}
                for index in range(start, min(start + 300, 301))]
        try:
            return self.reply({"Items": rows, "TotalRecordCount": 301})
        except (BrokenPipeError, ConnectionResetError):
            return


class CodecFixture(Fixture):
    metadata_reads = []
    editor_prefixes = ("film-",)
    editor_types = {}
    changed = Event()
    moved = Event()

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path
        if path.startswith("/codec-fixture/"):
            command = path.rsplit("/", 1)[-1]
            if command == "state":
                with self.lock:
                    return self.reply({"reads": self.analytics, "metadataReads": self.metadata_reads,
                                       "writes": self.writes, "rejected": self.rejected})
            if command == "change-codec":
                self.changed.set()
                return self.reply({})
            if command == "move-title":
                self.moved.set()
                return self.reply({})
            if command == "revoke":
                self.revoked.set()
                return self.reply({})
            if command == "restore":
                self.revoked.clear()
                self.changed.clear()
                self.moved.clear()
                return self.reply({})
            return self.reply({}, 404)
        editor_paths = tuple(base + prefix for base in ("/Users/admin/Items/", "/Items/") for prefix in self.editor_prefixes)
        if path.startswith(editor_paths):
            auth = self.headers.get("Authorization", "")
            with self.lock:
                self.metadata_reads.append(path)
                accepted = 'Token="fixture-admin"' in auth and not self.revoked.is_set()
                for title, name in self.editor_items().items() if accepted else ():
                    if path == f"/Users/admin/Items/{title}":
                        fields = {"Fields": ["Overview,Genres,People,DateCreated,ProviderIds"]}
                        if parse_qs(target.query) == fields:
                            return self.reply({"Id": title, "Type": self.editor_types.get(title, "Movie"), "Name": name})
                    if path == f"/Items/{title}/MetadataEditor" and not target.query:
                        return self.reply({"ExternalIdInfos": []})
                self.rejected.append(f"Unexpected metadata read: {path}")
                return self.reply({}, 403)
        return super().do_GET()

    def editor_items(self):
        return {"film-0": "Night Film"} if self.moved.is_set() else {"film-300": "Late HEVC Film"}

    def insights_page(self, parent, start):
        rows = []
        for position in range(start, min(start + 300, 301)):
            index = {0: 300, 300: 0}.get(position, position) if self.moved.is_set() else position
            labels = {0: "Night Film", 1: "Other Codec Film", 2: "Audio-only HEVC Film", 300: "Late HEVC Film"}
            codec = "h264"
            if (index == 0 and not self.changed.is_set()) or index == 300:
                codec = "hEvC"
            streams = [{"Type": "Video", "Codec": codec}]
            if index == 0 and not self.changed.is_set():
                streams.append({"Type": "Video", "Codec": "HEVC"})
            if index == 2:
                streams.append({"Type": "Audio", "Codec": "hevc"})
            rows.append({"Id": f"film-{index}", "Name": labels.get(index, f"Film {index}"), "Type": "Movie",
                         "ProductionYear": 2024, "Genres": ["Drama"],
                         "MediaSources": [{"Container": "mkv", "MediaStreams": streams}]})
        try:
            return self.reply({"Items": rows, "TotalRecordCount": 301})
        except (BrokenPipeError, ConnectionResetError):
            return


class TechnicalFixture(CodecFixture):
    def editor_items(self):
        return {} if self.changed.is_set() else {"film-0": "Audio Match", "film-300": "Container Match"}

    def insights_page(self, parent, start):
        rows = []
        changed = self.changed.is_set()
        for index in range(start, min(start + 300, 301)):
            name = {0: "Audio Match", 1: "Video-only Token", 2: "Subtitle-only Token",
                    300: "Container Match"}.get(index, f"Film {index}")
            streams = [{"Type": "Video", "Codec": "aac" if index == 1 else "hevc"}]
            audio_match = index == (300 if changed else 0)
            container_match = index == (0 if changed else 300)
            streams.append({"Type": "Audio", "Codec": "aAc" if audio_match else "ac3"})
            if audio_match:
                streams.append({"Type": "Audio", "Codec": "AAC"})
            if index == 2:
                streams.append({"Type": "Subtitle", "Codec": "AAC"})
            sources = [{"MediaStreams": streams}]
            row = {"Id": f"film-{index}", "Name": name, "Type": "Movie", "MediaSources": sources}
            if container_match:
                row["Container"] = "aac,adts"
            else:
                sources[0]["Container"] = "mkv"
                row["Container"] = "aac"
            rows.append(row)
        try:
            return self.reply({"Items": rows, "TotalRecordCount": 301})
        except (BrokenPipeError, ConnectionResetError):
            return


class AggregateFixture(Fixture):
    inventory = [*LIBRARIES, {"ItemId": "m2", "Name": "Archive", "CollectionType": "movies"}]
    counts = {**COUNTS, ("m2", "Movie"): 2}
    insight_pages = {**Fixture.insight_pages, "m2": {"0"}}
    aggregate_state = {"mode": "partial"}

    def do_GET(self):
        path = urlsplit(self.path).path
        if path.startswith("/aggregate-fixture/"):
            command = path.rsplit("/", 1)[-1]
            with self.lock:
                if command == "state":
                    return self.reply({"reads": self.analytics, "writes": self.writes, "rejected": self.rejected})
                if command in {"revoke-midway", "restore"}:
                    self.aggregate_state["mode"] = command
                    self.revoked.clear()
                    return self.reply({})
            return self.reply({}, 404)
        return super().do_GET()

    @staticmethod
    def item(item_id, container, video, *audio):
        streams = [{"Type": "Video", "Codec": video}]
        streams.extend({"Type": "Audio", "Codec": track} for track in audio)
        return {"Id": item_id, "Name": item_id, "Type": "Movie",
                "MediaSources": [{"Container": container, "MediaStreams": streams}]}

    def insights_page(self, parent, start):
        shared = self.item("shared-film", "mkv", "h264", "aac")
        with self.lock:
            mode = self.aggregate_state["mode"]
            if parent == "m2":
                return self.reply({"Items": [shared, self.item("archive-only", "MKV", "hevc", "ac3")],
                                   "TotalRecordCount": 2})
            if start == 0:
                rows = [shared, *({"Id": f"untagged-{index}", "Type": "Movie"} for index in range(299))]
            elif mode == "partial":
                rows = []
            else:
                rows = [self.item("film-tail", "mp4", "HEVC", "AAC", "aac")]
                if mode == "revoke-midway":
                    self.revoked.set()
            return self.reply({"Items": rows, "TotalRecordCount": 301})


class AggregateDrilldownFixture(CodecFixture, AggregateFixture):
    @property
    def counts(self):
        return {**AggregateFixture.counts, ("m2", "Movie"): 4 if self.moved.is_set() else 3}

    def editor_items(self):
        return {"film-shared": "Shared Film", "film-archive": "Archive Audio", "film-tail": "Moved Film"}

    def insights_page(self, parent, start):
        shared = self.item("film-shared", "mkv", "h264", "aac")
        tail = self.item("film-tail", "mp4", "hevc", "aac", "AAC")
        archive = self.item("film-archive", "mkv", "hevc", "aac")
        container = self.item("film-container", "aac", "h264", "ac3")
        names = {**self.editor_items(), "film-container": "Container Only"}
        for item in (shared, tail, archive, container):
            item["Name"] = names[item["Id"]]
        if parent == "m2":
            items = [shared, archive, container]
            if self.moved.is_set():
                items.append(tail)
            return self.reply({"Items": items, "TotalRecordCount": len(items)})
        if start == 0:
            items = [shared, *({"Id": f"untagged-{index}", "Type": "Movie"} for index in range(299))]
        elif self.moved.is_set():
            items = [{"Id": "stand-in", "Type": "Movie"}]
        else:
            items = [tail]
        return self.reply({"Items": items, "TotalRecordCount": 301})


class GenreRatingFixture(CodecFixture):
    def editor_items(self):
        return {} if self.changed.is_set() else {"film-0": "Genre Match", "film-300": "Rating Match"}

    def insights_page(self, parent, start):
        rows = []
        changed = self.changed.is_set()
        for index in range(start, min(start + 300, 301)):
            item_id = f"film-{index}"
            title = {0: "Genre Match", 1: "Longer Rating", 2: "Blank Rating", 300: "Rating Match"}.get(index, item_id)
            row = {"Id": item_id, "Name": title, "Type": "Movie"}
            if index == 0:
                row.update({"Genres": ["Other"] if changed else ["  PG ", "pg", "Pg", "  "],
                            "OfficialRating": "PG" if changed else "R"})
            if index == 300:
                row.update({"Genres": ["Pg"] if changed else ["Drama"], "OfficialRating": "R" if changed else " pG "})
            if index == 1:
                row.update({"Genres": ["PG-13"], "OfficialRating": "PG-13"})
            if index == 2:
                row.update({"Genres": [" "], "OfficialRating": "  "})
            rows.append(row)
        try:
            return self.reply({"Items": rows, "TotalRecordCount": 301})
        except (BrokenPipeError, ConnectionResetError):
            return


class YearRuntimeFixture(CodecFixture):
    def editor_items(self):
        return {} if self.changed.is_set() else {"film-0": "Short Film", "film-300": "Early Film"}

    def insights_page(self, parent, start):
        minute = 600_000_000
        years = {0: 1901, 1: 1943, 2: 1960, 3: 1981, 4: 1992, 5: 2025, 300: 1912}
        runtimes = {0: 15 * minute - 1, 1: 60 * minute, 2: 15 * minute, 3: 0,
                    4: 90 * minute, 5: 120 * minute, 300: 60 * minute - 1}
        if self.changed.is_set():
            years[300] = 1913
            runtimes[0] = 60 * minute
        names = {0: "Short Film", 300: "Early Film"}
        rows = []
        for index in range(start, min(start + 300, 301)):
            item_id = f"film-{index}"
            row = {"Id": item_id, "Type": "Movie", "Name": names.get(index, item_id)}
            if index in years:
                row["ProductionYear"] = years[index]
            if index in runtimes:
                row["RunTimeTicks"] = runtimes[index]
            rows.append(row)
        try:
            return self.reply({"Items": rows, "TotalRecordCount": 301})
        except (BrokenPipeError, ConnectionResetError):
            return


class ContributorFixture(CodecFixture):
    inventory = [{"ItemId": "music1", "Name": "Music", "CollectionType": "music"},
                 {"ItemId": "books1", "Name": "Books", "CollectionType": "books"}]
    counts = {("music1", "MusicAlbum"): 1, ("music1", "Audio"): 3,
              ("books1", "Book"): 3, ("books1", "AudioBook"): 0}
    insight_pages = {"music1": {"0"}, "books1": {"0"}}
    insight_parameters = {"music1": {"IncludeItemTypes": ["Audio,MusicAlbum"]},
                          "books1": {"IncludeItemTypes": ["Book,AudioBook"], "Fields": ["Genres,People,Path,MediaSources"]}}
    editor_prefixes = ("music-", "book-")
    editor_types = {"music-track": "Audio", "book-writer": "Book"}

    def editor_items(self):
        return {} if self.changed.is_set() else {"music-track": "Artist Track", "book-writer": "Written Book"}

    def insights_page(self, parent, start):
        changed = self.changed.is_set()
        if parent == "music1":
            rows = [
                {"Id": "music-track", "Type": "Audio", "Name": "Artist Track", "AlbumArtist": "Z Group",
                 "Artists": ["Different Name"] if changed else [" Alex ", "alex"],
                 "AlbumArtists": [{"Id": "shared-credit", "Name": "Different Name" if changed else "ALEx"}],
                 "People": [{"Type": "Writer", "Name": "Alex"}]},
                {"Id": "music-album", "Type": "MusicAlbum", "Name": "Album Artist", "AlbumArtist": "A Group",
                 "AlbumArtists": [{"Id": "another-person-id", "Name": "Alex"}]},
                {"Id": "music-unrelated", "Type": "Audio", "Name": "Unrelated Credit", "Artists": ["Other"],
                 "AlbumArtist": "Alex", "People": [{"Type": "Author", "Name": "Alex"}]},
                {"Id": "music-empty", "Type": "Audio", "Name": "No Credit", "Artists": ["   "]},
            ]
        else:
            rows = [
                {"Id": "book-writer", "Type": "Book", "Name": "Written Book", "People": [
                    {"Id": "shared-credit", "Name": " Alex ", "Type": "Actor" if changed else "Writer", "Role": "Author"},
                    {"Id": "another-person-id", "Name": "aLeX", "Type": "Illustrator" if changed else "Author"}]},
                {"Id": "book-author", "Type": "Book", "Name": "Authored Book", "People": [{"Name": "Alex", "Type": "AUTHOR"}]},
                {"Id": "book-unrelated", "Type": "Book", "Name": "Different Credit", "Artists": ["Alex"], "People": [
                    {"Name": "Alex", "Type": "Narrator", "Role": "Writer"}, {"Name": "Someone Else", "Type": "Author"}]},
            ]
        try:
            return self.reply({"Items": rows, "TotalRecordCount": len(rows)})
        except (BrokenPipeError, ConnectionResetError):
            return


class MediaTypeFixture(CodecFixture):
    inventory = [{"ItemId": "music1", "Name": "Music", "CollectionType": "music"},
                 {"ItemId": "home1", "Name": "Camera Roll", "CollectionType": "homevideos"}]
    counts = {("music1", "MusicAlbum"): 1, ("music1", "Audio"): 1, ("home1", "Video"): 1, ("home1", "Photo"): 0}
    insight_pages = {"music1": {"0"}}
    insight_parameters = {"music1": {"IncludeItemTypes": ["Audio,MusicAlbum"]}}
    editor_prefixes = ("media-",)
    editor_types = {"media-song": "Audio", "media-video": "Video"}

    def editor_items(self):
        return {"media-song": "Same Title", "media-video": "Camera Clip"}

    def accepts_insight_page(self, parent, start, query):
        if parent != "home1":
            return super().accepts_insight_page(parent, start, query)
        expected = {**PAGE_QUERY, "ParentId": ["home1"], "StartIndex": ["0"]}
        del expected["Fields"]
        return start == "0" and any(query == {**expected, "IncludeItemTypes": [kind]} for kind in ("Photo", "Video"))

    def insights_page(self, parent, start):
        if parent == "music1":
            rows = [{"Id": "media-album", "Type": "MusicAlbum", "Name": "Same Title", "Artists": ["Sample Artist"]},
                    {"Id": "media-song", "Type": "Audio", "Name": "Same Title", "Artists": ["Sample Artist"]}]
        elif parse_qs(urlsplit(self.path).query)["IncludeItemTypes"] == ["Video"]:
            rows = [{"Id": "media-video", "Type": "Video", "Name": "Camera Clip"}]
        else:
            rows = []
        return self.reply({"Items": rows, "TotalRecordCount": len(rows)})


class AggregateMediaTypeFixture(MediaTypeFixture):
    inventory = [MediaTypeFixture.inventory[0], {"ItemId": "mixed1", "Name": "Archive", "CollectionType": "mixed"},
                 {"ItemId": "excluded", "Name": "Collections", "CollectionType": "boxsets"}]
    counts = {("music1", "MusicAlbum"): 1, ("music1", "Audio"): 2,
              **{("mixed1", kind): 2 if kind == "Audio" else 0 for kind in (
                  "Movie", "Series", "Episode", "MusicAlbum", "Audio", "Book", "MusicVideo", "AudioBook", "Photo", "Video")}}
    editor_types = {"media-shared": "Audio", "media-song": "Audio", "media-archive": "Audio", "media-album": "MusicAlbum"}

    def editor_items(self):
        return {title: "Same Title" for title in self.editor_types}

    def accepts_insight_page(self, parent, start, query):
        if parent != "mixed1":
            return super().accepts_insight_page(parent, start, query)
        expected = {**PAGE_QUERY, "ParentId": ["mixed1"], "StartIndex": ["0"]}
        del expected["Fields"]
        return start == "0" and any(query == {**expected, "IncludeItemTypes": [kind]} for kind in ("Audio", "MusicAlbum"))

    def insights_page(self, parent, start):
        if parent == "music1":
            keys = ["media-song", "media-album"] if self.moved.is_set() else ["media-shared", "media-song", "media-album"]
        elif parse_qs(urlsplit(self.path).query)["IncludeItemTypes"] == ["Audio"]:
            keys = ["media-shared", "media-archive"]
        else:
            keys = []
        rows = [{"Id": key, "Type": self.editor_types[key], "Name": "Same Title"} for key in keys]
        if parent == "music1":
            rows[0]["MediaSources"] = [{"Container": "flac", "MediaStreams": [{"Type": "Audio", "Codec": "flac"}]}]
        return self.reply({"Items": rows, "TotalRecordCount": len(rows)})


class ArtworkFixture(CodecFixture):
    inventory = [{"ItemId": "tv1", "Name": "Television", "CollectionType": "tvshows"},
                 {"ItemId": "music1", "Name": "Music", "CollectionType": "music"}]
    counts = {("tv1", "Series"): 298, ("tv1", "Episode"): 3, ("music1", "MusicAlbum"): 0, ("music1", "Audio"): 1}
    insight_pages = {"tv1": {"0", "300"}, "music1": {"0"}}
    insight_parameters = {"tv1": {"IncludeItemTypes": ["Series,Episode"]},
                          "music1": {"IncludeItemTypes": ["Audio,MusicAlbum"]}}
    editor_prefixes = ("episode-",)
    editor_types = {"episode-parent": "Episode"}
    artwork_reads = []
    parent_held = Event()
    parent_released = Event()

    def editor_items(self):
        return {"episode-parent": "Later Episode"}

    def insights_page(self, parent, start):
        if parent == "music1":
            rows = [{"Id": "audio-album", "Type": "Audio", "Name": "Album Track", "AlbumId": "exact-album",
                     "AlbumPrimaryImageTag": "album-tag"}]
            return self.reply({"Items": rows, "TotalRecordCount": 1})
        if start == 0:
            rows = [{"Id": "episode-own", "Type": "Episode", "Name": "Own Episode", "SeriesName": "Fixture Series",
                     "ImageTags": {"Primary": "own-tag"}, "SeriesId": "wrong-own-parent", "SeriesPrimaryImageTag": "ignore"},
                    {"Id": "episode-placeholder", "Type": "Episode", "Name": "No Image Episode", "SeriesName": "Fixture Series",
                     "ImageTags": 37, "SeriesId": "https://untrusted.invalid/artwork", "SeriesPrimaryImageTag": "untrusted"}]
            rows.extend({"Id": f"series-{index}", "Type": "Series", "Name": f"Series {index}"} for index in range(298))
        else:
            rows = [{"Id": "episode-parent", "Type": "Episode", "Name": "Later Episode", "SeriesName": "Fixture Series",
                     "SeriesId": "exact-series", "SeriesPrimaryImageTag": "series+tag"}]
        return self.reply({"Items": rows, "TotalRecordCount": 301})

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/artwork-fixture/state":
            with self.lock:
                return self.reply({"reads": self.analytics, "metadataReads": self.metadata_reads, "artwork": self.artwork_reads,
                                   "held": self.parent_held.is_set(), "writes": self.writes, "rejected": self.rejected})
        if target.path == "/artwork-fixture/revoke-and-release":
            self.revoked.set()
            self.parent_released.set()
            return self.reply({})
        if not (target.path.startswith("/Items/") and target.path.endswith("/Images/Primary")):
            return super().do_GET()

        owner = target.path.split("/")[2]
        expected = {"episode-own": ("own-tag", "135", 80, 45, b"\x30\x75\xB2"),
                    "exact-series": ("series+tag", "135", 48, 72, b"\x8B\x42\x5A"),
                    "exact-album": ("album-tag", "168", 56, 56, b"\x3F\x82\x65")}
        with self.lock:
            choice = expected.get(owner)
            query = parse_qs(target.query)
            if not choice or target.path != f"/Items/{owner}/Images/Primary" or self.revoked.is_set() \
                    or 'Token="fixture-admin"' not in self.headers.get("Authorization", "") \
                    or query != {"tag": [choice[0]], "maxHeight": [choice[1]], "quality": ["90"]}:
                self.rejected.append(f"Unexpected artwork request: {target.path}")
                return self.reply({}, 403)
            self.artwork_reads.append(owner)
        if owner == "exact-series" and not self.parent_held.is_set():
            self.parent_held.set()
            self.parent_released.wait(45)
        image = runpy.run_path(str(Path(__file__).with_name("run-admin-splash-fixture.py")))["png"](*choice[2:])
        try:
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(image)))
            self.end_headers()
            self.wfile.write(image)
        except (BrokenPipeError, ConnectionResetError):
            return


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--codec-drilldown", dest="handler", action="store_const", const=CodecFixture)
    mode.add_argument("--technical-drilldown", dest="handler", action="store_const", const=TechnicalFixture)
    mode.add_argument("--all-libraries", dest="handler", action="store_const", const=AggregateFixture)
    mode.add_argument("--aggregate-drilldown", dest="handler", action="store_const", const=AggregateDrilldownFixture)
    mode.add_argument("--genre-rating-drilldown", dest="handler", action="store_const", const=GenreRatingFixture)
    mode.add_argument("--year-runtime-drilldown", dest="handler", action="store_const", const=YearRuntimeFixture)
    mode.add_argument("--contributor-drilldown", dest="handler", action="store_const", const=ContributorFixture)
    mode.add_argument("--media-type-drilldown", dest="handler", action="store_const", const=MediaTypeFixture)
    mode.add_argument("--aggregate-media-types", dest="handler", action="store_const", const=AggregateMediaTypeFixture)
    mode.add_argument("--row-artwork", dest="handler", action="store_const", const=ArtworkFixture)
    parser.set_defaults(handler=Fixture)
    options = parser.parse_args()
    with BASE["ThreadingHTTPServer"](("127.0.0.1", 0), options.handler) as server:
        print(f"MOONFIN_ADMIN_LIBRARY_ANALYTICS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
