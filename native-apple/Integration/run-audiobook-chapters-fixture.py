#!/usr/bin/env python3
"""Serve a synthetic chaptered audiobook through Jellyfin or Emby routes."""

import argparse
from base64 import b64decode
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from io import BytesIO
import json
import re
from threading import Lock
from urllib.parse import parse_qs, urlsplit
import wave


BOOK_ID = "fixture-audiobook"
TOKEN = "audiobook-fixture-token"
PLACES_PATH = f"/Moonfin/Bookmarks/{BOOK_ID}"
COVER_PATH = f"/Items/{BOOK_ID}/Images/Primary"
COVER = b64decode("iVBORw0KGgoAAAANSUhEUgAAADwAAABUCAIAAABROcMSAAABCUlEQVR42u3Yuw3CMBSF4TMJHSOwADVNlomYhzUYgYYdWARLkdIFJT43NnZ+6RTu/Mny417rdLk2F4EGDRo0aNCgQYMG3Sv68xyX8o/oH9xYugqLQ9wqL/bdqiI23aoldtzHQ5vibDdo0KBBg+4YzTNOlddnPd1q59Jqj9hqN85nDWjQoEMy3MfG0Ek8pRn0LN7Jrb3Fe7hBL4jD3SojjnWrmDjQrZLiKPdR0ZvEIW6db4OTDPEUZ1JVEZtu1RI77iOhQ8TZbvni9+uRPc5zy19jH73VLX9XhKA3uXtHL52kKPR6t/zrIhC90i3/gotFr3G7tUdKQmSPK9QeoEGDBg0aNGjQoEHHob+VPKwiS/BcEgAAAABJRU5ErkJggg==")
RUNTIME = 45
MUSIC_RUNTIME = 150
NARRATION = {"Id": "narration", "Container": "wav", "RunTimeTicks": RUNTIME * 10_000_000, "SupportsDirectPlay": True}
MUSIC = {**NARRATION, "RunTimeTicks": MUSIC_RUNTIME * 10_000_000}
CHAPTERS = [{"Name": name, "StartPositionTicks": seconds * 10_000_000}
            for name, seconds in [("Opening", 0), ("Night Journey", 12), ("Arrival", 26)]]


def media(runtime=RUNTIME):
    data = BytesIO()
    with wave.open(data, "wb") as audio:
        audio.setnchannels(1)
        audio.setsampwidth(2)
        audio.setframerate(8_000)
        audio.writeframes(b"\0\0" * (8_000 * runtime))
    return data.getvalue()


def book(include_chapters=False, kind="audiobook"):
    music = kind in {"music", "chaptered-music"}
    source = MUSIC if music else NARRATION
    item = {"Id": BOOK_ID, "Name": "The Music Fixture" if music else "The Evening Train",
            "Type": "AudioBook" if kind == "audiobook" else "Audio", "MediaType": "Audio",
            "ImageTags": {"Primary": "fixture-cover"},
            "RunTimeTicks": source["RunTimeTicks"], "MediaSources": [dict(source)]}
    if kind != "audiobook":
        item.update({"Album": "Fixture Album", "Artists": ["Fixture Artist"]})
    if include_chapters and kind != "music":
        item["Chapters"] = [{"Name": "Other Edition Intro", "StartPositionTicks": 0}]
        item["MediaSources"][0]["Chapters"] = CHAPTERS
    return item


class Fixture(BaseHTTPRequestHandler):
    @property
    def records_tv_audio(self):
        return getattr(self.server, "tv_audio_transport", False)

    def title(self, include_chapters=False):
        item = book(include_chapters=include_chapters, kind=self.server.kind)
        if self.records_tv_audio and self.server.kind == "audiobook":
            item["UserData"] = {"PlaybackPositionTicks": 35_000_000, "Played": False}
        return item

    def authorized(self):
        authorization = self.headers.get("Authorization", "")
        return authorization.startswith(self.server.scheme + " ") and f'Token="{TOKEN}"' in authorization

    def json(self, status, payload):
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        path = urlsplit(self.path).path
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        if path == "/Users/AuthenticateByName" and body and json.loads(body) == {"Username": "viewer", "Pw": ""}:
            self.json(200, {"User": {"Id": "viewer", "Name": "viewer"}, "AccessToken": TOKEN})
        elif not self.authorized():
            self.json(401, {})
        elif path == f"/Items/{BOOK_ID}/PlaybackInfo":
            source = MUSIC if self.server.kind in {"music", "chaptered-music"} else NARRATION
            self.json(200, {"MediaSources": [source], "PlaySessionId": "audiobook-session"})
        elif self.server.has_places and path in [PLACES_PATH, f"{PLACES_PATH}/Notes"]:
            collection = "notes" if path.endswith("/Notes") else "bookmarks"
            payload = json.loads(body)
            expected = {"id", "positionMs", "body", "updatedAt"} if collection == "notes" else {"positionMs", "label", "createdAt"}
            if not isinstance(payload, list) or not all(isinstance(entry, dict) and set(entry) == expected for entry in payload):
                self.json(400, {})
                return
            with self.server.state_lock:
                available = self.server.places_online
                if available:
                    self.server.places[collection] = payload
            self.json(200 if available else 503, {})
        elif path in ("/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"):
            if self.records_tv_audio:
                payload = json.loads(body)
                event = {"event": path.rsplit("/", 1)[-1], "item": payload["ItemId"],
                         "source": payload.get("MediaSourceId"), "session": payload.get("PlaySessionId"),
                         "position": payload["PositionTicks"], "paused": payload["IsPaused"]}
                with self.server.state_lock:
                    self.server.transport_events.append(event)
            self.json(200, {})
        elif path.startswith(("/Sessions/", "/UserItems/", "/Users/viewer/Items/")):
            self.json(200, {})
        else:
            self.json(404, {})

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path
        query = parse_qs(target.query)
        if path == "/System/Info/Public":
            self.json(200, {"ServerName": "Audiobook Fixture"})
        elif path == "/_fixture/requests":
            with self.server.state_lock:
                counts = dict(self.server.counts)
            self.json(200, counts)
        elif path == "/_fixture/audio-transport" and self.records_tv_audio:
            with self.server.state_lock:
                receipt = {"events": list(self.server.transport_events), "streams": self.server.counts.get("streams", 0)}
            self.json(200, receipt)
        elif path == "/_fixture/offline":
            with self.server.state_lock:
                self.server.offline = True
            self.json(200, {})
        elif path in ["/_fixture/places-offline", "/_fixture/places-online"]:
            with self.server.state_lock:
                self.server.places_online = path.endswith("-online")
            self.json(200, {})
        elif path == "/_fixture/places":
            with self.server.state_lock:
                self.json(200, self.server.places)
        elif path == f"/Audio/{BOOK_ID}/stream" and query.get("api_key") == [TOKEN]:
            if self.record("streams"):
                self.audio()
        elif path == COVER_PATH and (query.get("ApiKey") == [TOKEN] or query.get("api_key") == [TOKEN]):
            if query.get("maxHeight") == ["720"] and not self.record("coverArtwork"):
                return
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(COVER)))
            self.end_headers()
            self.wfile.write(COVER)
        elif not self.authorized():
            self.json(401, {})
        elif self.server.has_places and path == PLACES_PATH:
            with self.server.state_lock:
                self.json(200 if self.server.places_online else 503, self.server.places if self.server.places_online else {})
        elif path == f"/Items/{BOOK_ID}/Download" and query.get("MediaSourceId") == ["narration"]:
            if self.record("downloads"):
                self.audio(download=True)
        elif path == f"/Items/{BOOK_ID}/Ancestors":
            user_key = "UserId" if self.server.scheme == "Emby" else "userId"
            if query.get(user_key) != ["viewer"]:
                return self.json(400, {})
            if self.record("ancestors"):
                ancestors = [{"Id": "album", "Type": "MusicAlbum", "Name": "Fixture Album"}]
                if self.server.kind == "chaptered-music":
                    ancestors.append({"Id": "collection", "Type": "CollectionFolder", "Name": "Records",
                                      "CollectionType": "music"})
                self.json(200, ancestors)
        elif path == f"/Users/viewer/Items/{BOOK_ID}":
            fields = query.get("Fields", [""])[0].split(",")
            if "Chapters" not in fields:
                self.json(200, self.title())
            elif self.record("chapterDetails"):
                self.json(200, self.title(include_chapters=True))
        elif self.records_tv_audio and path == "/Users/viewer/Views":
            music = self.server.kind == "music"
            library = {"Id": "fixture-music-library" if music else "fixture-audiobook-library",
                       "Name": "Fixture Music" if music else "Fixture Audiobooks", "Type": "CollectionFolder",
                       "CollectionType": "music" if music else "audiobooks"}
            self.json(200, {"Items": [library], "TotalRecordCount": 1})
        elif path.endswith("/Latest"):
            self.json(200, [self.title()])
        elif path.startswith(("/Users/", "/Shows/", "/UserItems/")):
            self.json(200, {"Items": [], "TotalRecordCount": 0})
        else:
            self.json(404, {})

    def do_HEAD(self):
        target = urlsplit(self.path)
        if target.path == f"/Audio/{BOOK_ID}/stream" and parse_qs(target.query).get("api_key") == [TOKEN]:
            if self.record("streams"):
                self.audio()
        else:
            self.send_error(404)

    def record(self, key):
        with self.server.state_lock:
            self.server.counts[key] = self.server.counts.get(key, 0) + 1
            offline = self.server.offline
        if offline:
            self.json(503, {})
        return not offline

    def audio(self, download=False):
        data = self.server.audio_data
        start, end = 0, len(data) - 1
        requested = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        if requested:
            start = int(requested[1])
            end = min(end, int(requested[2])) if requested[2] else end
            if start > end:
                self.send_error(416)
                return
        self.send_response(206 if requested else 200)
        self.send_header("Content-Type", "audio/wav")
        self.send_header("Content-Length", str(end - start + 1))
        self.send_header("Accept-Ranges", "bytes")
        if download:
            self.send_header("Content-Disposition", 'attachment; filename="The Evening Train.wav"')
        if requested:
            self.send_header("Content-Range", f"bytes {start}-{end}/{len(data)}")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data[start:end + 1])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("provider", choices=("jellyfin", "emby"))
    parser.add_argument("--saved-places", action="store_true")
    parser.add_argument("--tv-music-transport", action="store_true")
    parser.add_argument("--tv-audiobook-transport", action="store_true")
    kinds = parser.add_mutually_exclusive_group()
    kinds.add_argument("--music", action="store_const", dest="kind", const="music", default="audiobook")
    kinds.add_argument("--chaptered-music", action="store_const", dest="kind", const="chaptered-music")
    kinds.add_argument("--legacy-audio", action="store_const", dest="kind", const="legacy-audio")
    args = parser.parse_args()
    if args.tv_music_transport and (args.provider != "jellyfin" or args.kind != "music"):
        parser.error("--tv-music-transport requires jellyfin --music")
    if args.tv_audiobook_transport and (args.provider != "jellyfin" or args.kind != "audiobook"):
        parser.error("--tv-audiobook-transport requires the default Jellyfin audiobook fixture")
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.scheme = "Emby" if args.provider == "emby" else "MediaBrowser"
        server.state_lock = Lock()
        server.offline = False
        server.counts = {}
        server.has_places = args.saved_places
        server.kind = args.kind
        server.places_online = True
        server.tv_audio_transport = args.tv_music_transport or args.tv_audiobook_transport
        server.transport_events = []
        server.places = {"bookmarks": [], "notes": []}
        server.audio_data = media(MUSIC_RUNTIME if args.kind in {"music", "chaptered-music"} else RUNTIME)
        environment_key = {"music": "MOONFIN_MUSIC_TIME_FIXTURE_URL",
                           "chaptered-music": "MOONFIN_CHAPTERED_MUSIC_URL"}.get(args.kind, "MOONFIN_AUDIOBOOK_FIXTURE_URL")
        print(f"{environment_key}=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
