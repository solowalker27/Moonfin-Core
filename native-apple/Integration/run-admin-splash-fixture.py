#!/usr/bin/env python3
"""Serve two real synthetic PNGs and Jellyfin's splash asset contract on loopback."""

import base64
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import runpy
import struct
from threading import Thread
from urllib.parse import urlsplit
import zlib


Branding = runpy.run_path(str(Path(__file__).with_name("run-admin-branding-fixture.py")))["JellyfinBrandingFixture"]
ASSET = "/Branding/Splashscreen"
FILE_NAME = "MoonfinSplashFixture.png"


def png(width, height, color):
    def chunk(name, data):
        return struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))

    pixels = (b"\x00" + color * width) * height
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b"")


ORIGINAL_PNG = png(96, 54, b"\x24\x68\xAC")
UPLOAD_PNG = png(160, 90, b"\x75\x52\x27")


class RedirectSink(BaseHTTPRequestHandler):
    hits = []

    def received(self):
        self.hits.append({"method": self.command, "authorization": "Authorization" in self.headers})
        self.send_response(404)
        self.end_headers()

    do_GET = received
    do_POST = received
    do_DELETE = received


class SplashFixture(Branding):
    current_image = ORIGINAL_PNG
    media_mode = "normal"
    asset_reads = []
    asset_writes = []
    redirect_url = ""

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/splash-fixture/state":
            with self.lock:
                return self.reply({"reads": self.asset_reads, "writes": self.asset_writes, "rejected": self.rejected,
                                   "configurationWrites": self.posts, "otherWrites": self.writes, "redirectHits": RedirectSink.hits})
        if target.path == "/splash-fixture/redirect":
            type(self).media_mode = "redirect"
            return self.reply({})
        if target.path != ASSET:
            return super().do_GET()
        with self.lock:
            if not self.authorized_asset(target):
                return self.reply({}, 403)
            data = self.current_image
            self.asset_reads.append(sha256(data).hexdigest() if data is not None else None)
            if self.media_mode == "redirect":
                self.send_response(302)
                self.send_header("Location", self.redirect_url)
                self.end_headers()
                return
            if data is None:
                return self.reply({}, 404)
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    def do_POST(self):
        target = urlsplit(self.path)
        if target.path != ASSET:
            return super().do_POST()
        with self.lock:
            if not self.authorized_asset(target):
                return self.reply({}, 403)
            body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
            if self.headers.get("Content-Type") != "image/png" or body != base64.b64encode(UPLOAD_PNG):
                self.rejected.append("Unexpected image MIME or exact base64 bytes")
                return self.reply({}, 422)
            self.asset_writes.append({"method": "POST", "path": ASSET, "mime": "image/png",
                                      "digest": sha256(UPLOAD_PNG).hexdigest()})
            type(self).current_image = UPLOAD_PNG
            self.send_response(204)
            self.end_headers()

    def do_DELETE(self):
        target = urlsplit(self.path)
        if target.path != ASSET:
            return super().do_DELETE()
        with self.lock:
            if not self.authorized_asset(target):
                return self.reply({}, 403)
            if int(self.headers.get("Content-Length", "0")) != 0 or self.current_image != UPLOAD_PNG:
                self.rejected.append("Unexpected deletion payload or image")
                return self.reply({}, 422)
            self.asset_writes.append({"method": "DELETE", "path": ASSET})
            type(self).current_image = None
            self.send_response(204)
            self.end_headers()

    def authorized_asset(self, target):
        accepted = not target.query and self.is_admin() and not self.revoked and self.configuration["SplashscreenEnabled"]
        if not accepted:
            self.rejected.append(f"Unauthorized or unexpected {self.command} splash request")
        return accepted


if __name__ == "__main__":
    SplashFixture.configuration["SplashscreenEnabled"] = True
    with ThreadingHTTPServer(("127.0.0.1", 0), RedirectSink) as sink:
        worker = Thread(target=sink.serve_forever, daemon=True)
        worker.start()
        SplashFixture.redirect_url = f"http://127.0.0.1:{sink.server_address[1]}/untrusted-image"
        with ThreadingHTTPServer(("127.0.0.1", 0), SplashFixture) as server:
            print(f"MOONFIN_ADMIN_SPLASH_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
            server.serve_forever()
