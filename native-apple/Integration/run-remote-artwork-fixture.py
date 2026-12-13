#!/usr/bin/env python3
"""Serve synthetic Jellyfin or Emby artwork and a separate image provider on loopback."""

import argparse
import json
import runpy
import struct
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Lock, Thread
from urllib.parse import parse_qs, urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-title-metadata-fixture.py")))
PREFIX = "/proxy/server"
ITEM = "/Items/metadata-movie"
TOKEN = "metadata-fixture-token"
LOCK = Lock()


def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


PNG = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 8, 8, 8, 2, 0, 0, 0))
PNG += chunk(b"IDAT", zlib.compress((b"\x00" + b"\x54\xad\xeb" * 8) * 8)) + chunk(b"IEND", b"")


def image(handler, *, declares_length=True):
    handler.send_response(200)
    handler.send_header("Content-Type", "image/png")
    if declares_length:
        handler.send_header("Content-Length", str(len(PNG)))
    handler.end_headers()
    handler.wfile.write(PNG)


class PublicArtworkFixture(BaseHTTPRequestHandler):
    previews = []
    credentials = []

    def do_GET(self):
        target = urlsplit(self.path)
        if not target.path.endswith(".png"):
            return self.send_error(404)
        with LOCK:
            self.previews.append(target.path)
            if (TOKEN in self.path or any(self.headers.get(name) for name in (
                    "Authorization", "Cookie", "X-Emby-Authorization", "X-Emby-Token", "X-MediaBrowser-Token"))):
                self.credentials.append(target.path)
                return self.send_error(422, "Public artwork requires no server credentials")
        image(self, declares_length=False)


class RemoteArtworkFixture(BASE["MetadataFixture"]):
    lock = LOCK
    applied = []
    unexpected_writes = []
    provider = "Jellyfin"
    public_base = ""
    replaced = False

    @classmethod
    def original_url(cls, choice):
        return f"{cls.public_base}/{choice}.png?sig=sample+plus%2B&size=original"

    @property
    def category(self):
        return "Primary" if self.provider == "Emby" else "Backdrop"

    @property
    def expected_url(self):
        return self.original_url("poster-new")

    def remote_items(self, category):
        def row(choice, provider, width, height, language="en"):
            return {"Type": category, "ProviderName": provider, "Width": width, "Height": height,
                    "Language": language, "CommunityRating": 8.7, "VoteCount": 31, "Url": self.original_url(choice),
                    "ThumbnailUrl": f"{self.public_base}/{choice}-thumb.png"}

        if category != self.category:
            return [row("poster-other-category", "Alternate Studio", 640, 360)]
        result = [row("poster-unselected", "Alternate Studio", 1920, 1080, "fr")]
        if self.provider == "Jellyfin" and not self.replaced:
            result.append(row("poster-old", "Fixture Gallery", 1280, 720))
        else:
            result.append(row("poster-new", "Fixture Gallery", 1366, 768))
        return result

    def do_GET(self):
        target = urlsplit(self.path)
        if not target.path.startswith(PREFIX + "/"):
            return self.send_error(404)
        path = target.path.removeprefix(PREFIX)
        if path == "/artwork-fixture-state":
            with LOCK:
                return self.reply({"expectedURL": self.expected_url, "applied": self.applied,
                                   "publicPreviews": PublicArtworkFixture.previews,
                                   "credentialedPreviews": PublicArtworkFixture.credentials,
                                   "unexpectedWrites": self.unexpected_writes})
        if path == "/replace-remote-artwork":
            type(self).replaced = True
            return self.reply({})
        if path == "/System/Info/Public":
            return self.reply({"ServerName": f"{self.provider} Artwork Fixture", "Version": "4.10.1.0"})
        if path.startswith(ITEM + "/Images/"):
            token_parameter = "ApiKey" if self.provider == "Jellyfin" else "api_key"
            if self.authorized() or parse_qs(target.query).get(token_parameter) == [TOKEN]:
                return image(self)
        if not self.authorized():
            return self.send_error(401)
        if path == "/Users/editor":
            return self.reply({"Id": "editor", "Name": "Fixture Editor", "Policy": {"IsAdministrator": True}})
        if path == ITEM + "/RemoteImages":
            query = parse_qs(target.query)
            if set(query) != {"Type", "IncludeAllLanguages"} or query["IncludeAllLanguages"] != ["true"]:
                return self.send_error(422, "Use the authenticated image category and include all offered languages")
            options = self.remote_items(query["Type"][0])
            return self.reply({"Images": options, "Providers": [option["ProviderName"] for option in options],
                               "TotalRecordCount": len(options)})
        self.path = self.path.removeprefix(PREFIX)
        return super().do_GET()

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(PREFIX)
        if path == "/Users/AuthenticateByName":
            self.path = self.path.removeprefix(PREFIX)
            return super().do_POST()
        if path == ITEM + "/RemoteImages/Download" and self.authorized():
            query = parse_qs(target.query)
            if query == {"Type": [self.category], "ImageUrl": [self.expected_url]} and not int(self.headers.get("Content-Length", 0)):
                with LOCK:
                    self.applied.append({"category": self.category, "url": self.expected_url})
                    self.artwork[:] = [{"ImageType": self.category, "ImageIndex": 0, "ImageTag": "applied",
                                       "Width": 1366, "Height": 768}]
                self.send_response(204)
                self.end_headers()
                return
        with LOCK:
            self.unexpected_writes.append(target.path)
        self.send_error(422, "Only the exact chosen candidate can be applied")

    def do_DELETE(self):
        with LOCK:
            self.unexpected_writes.append(urlsplit(self.path).path)
        self.send_error(422)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=("Jellyfin", "Emby"), required=True)
    RemoteArtworkFixture.provider = parser.parse_args().provider
    with ThreadingHTTPServer(("127.0.0.1", 0), PublicArtworkFixture) as public:
        Thread(target=public.serve_forever, daemon=True).start()
        RemoteArtworkFixture.public_base = f"http://127.0.0.1:{public.server_address[1]}"
        with ThreadingHTTPServer(("127.0.0.1", 0), RemoteArtworkFixture) as server:
            print(f"MOONFIN_REMOTE_ARTWORK_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{PREFIX}", flush=True)
            server.serve_forever()
