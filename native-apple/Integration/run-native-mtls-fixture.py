#!/usr/bin/env python3
"""Run signed simulator tests against disposable, loopback-only TLS identities."""
import argparse
import contextlib
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
from runpy import run_path
import ssl
import subprocess
from tempfile import TemporaryDirectory, mkdtemp
from threading import Lock, Thread
from time import monotonic, sleep
from urllib.parse import parse_qs, urlsplit

ROOT = Path(__file__).resolve().parents[2]
PASSWORD = "only-a-disposable-fixture"
ITEM_ID = "11111111111111111111111111111111"
SOURCE_ID = "22222222222222222222222222222222"
LIVE_SOURCE = "protected-live-source"
LIVE_SESSION = "protected-live-session"
LIVE_TUNER = "protected-live-tuner"


def openssl(directory, *args):
    subprocess.run(["openssl", *args], cwd=directory, check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def generate(directory):
    openssl(directory, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
            "-subj", "/CN=Moonfin Ephemeral Fixture CA",
            "-addext", "basicConstraints=critical,CA:TRUE",
            "-addext", "keyUsage=critical,keyCertSign,cRLSign", "-keyout", "ca.key", "-out", "ca.pem")
    specifications = {
        "server": "extendedKeyUsage=serverAuth\nsubjectAltName=DNS:localhost,IP:127.0.0.1",
        "client": "extendedKeyUsage=clientAuth",
    }
    for name, extensions in specifications.items():
        (directory / f"{name}.ext").write_text(
            f"basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\n{extensions}\n")
        openssl(directory, "req", "-new", "-newkey", "rsa:2048", "-nodes",
                "-subj", f"/CN=Moonfin Fixture {name}", "-keyout", f"{name}.key", "-out", f"{name}.csr")
        openssl(directory, "x509", "-req", "-days", "1", "-in", f"{name}.csr", "-CA", "ca.pem",
                "-CAkey", "ca.key", "-CAcreateserial", "-extfile", f"{name}.ext", "-out", f"{name}.pem")
    openssl(directory, "x509", "-in", "ca.pem", "-outform", "DER", "-out", "ca.der")
    openssl(directory, "pkcs12", "-export", "-inkey", "client.key", "-in", "client.pem", "-certfile", "ca.pem",
            "-passout", f"pass:{PASSWORD}", "-keypbe", "AES-256-CBC", "-certpbe", "AES-256-CBC",
            "-macalg", "sha256", "-out", "disposable-client.p12")


class Handler(BaseHTTPRequestHandler):
    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        if self.server.media and path in ("/MediaDemo.mp4", "/MediaIgnoredRange.mp4", "/MediaIncorrectRange.mp4", "/MediaSlow.mp4"):
            self.serve_media(path)
        elif self.server.live and (path.startswith("/live/") or path == "/fixture/live"):
            self.serve_live(path, parse_qs(url.query))
        elif self.server.hls and path == f"/Videos/{ITEM_ID}/redirect.m3u8":
            self.send_response(302)
            self.send_header("Location", f"/Videos/{ITEM_ID}/master.m3u8?api_key=synthetic-fixture")
            self.end_headers()
        elif path in self.server.hls:
            self.serve_hls(path, parse_qs(url.query))
        elif self.server.media and path == f"/Videos/{ITEM_ID}/stream" and parse_qs(url.query).get("api_key") == ["synthetic-fixture"]:
            self.serve_media(path)
        elif self.server.media and path == f"/Plugins/Edl/ByItem/{ITEM_ID}" and parse_qs(url.query).get("mediaSourceId") == [SOURCE_ID]:
            self.respond(200, "text/plain", b"0 2 0\n2 6 1\n")
        elif self.server.media and path == "/MediaRedirect.mp4" and self.server.other_port:
            self.send_response(302)
            self.send_header("Location", f"https://127.0.0.1:{self.server.other_port}/MediaDemo.mp4")
            self.end_headers()
        elif self.path == "/System/Info/Public":
            self.response(200, {"ServerName": "Certificate Fixture"})
        elif self.path == "/Peer":
            peer = self.connection.getpeercert() if isinstance(self.connection, ssl.SSLSocket) else None
            self.response(200, {"authenticated": bool(peer)})
        elif self.path == "/OtherPort" and self.server.other_port:
            self.send_response(302)
            self.send_header("Location", f"https://127.0.0.1:{self.server.other_port}/Peer")
            self.end_headers()
        else:
            self.response(404, {})

    def serve_media(self, path):
        data = self.server.media
        start, end, status = 0, len(data) - 1, 200
        if path != "/MediaIgnoredRange.mp4":
            requested = re.fullmatch(r"bytes=(\d+)-(\d+)", self.headers.get("Range", ""))
            if not requested or int(requested[1]) >= len(data) or int(requested[2]) < int(requested[1]):
                self.send_error(416)
                return
            start, end, status = int(requested[1]), min(int(requested[2]), end), 206
        print(f"Fixture media response {path} {status} bytes {start}-{end}", flush=True)
        self.send_response(status)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - start + 1))
        if status == 206:
            advertised_start = start + (1 if path == "/MediaIncorrectRange.mp4" else 0)
            self.send_header("Content-Range", f"bytes {advertised_start}-{end}/{len(data)}")
        self.end_headers()
        if path == "/MediaSlow.mp4":
            sleep(4)
        try:
            self.wfile.write(data[start:end + 1])
        except (BrokenPipeError, ConnectionResetError, ssl.SSLEOFError):
            pass  # Resource loader discarded an unusable response or cancelled the request.

    def serve_hls(self, path, query):
        auth = self.headers.get("Authorization", "")
        if isinstance(self.connection, ssl.SSLSocket) and (
                'Token="synthetic-fixture"' not in auth or any(key.lower().replace("_", "") == "apikey" for key in query)):
            self.response(401, {})
            return
        data, mime = self.server.hls[path]
        print(f"Fixture HLS upstream {self.command} {path}", flush=True)
        requested = self.headers.get("Range")
        if not requested:
            if path.endswith("/too-slow.ts"):
                self.send_response(200)
                self.send_header("Content-Type", mime)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                try:
                    if self.command != "HEAD":
                        self.wfile.write(data[:65536])
                        self.wfile.flush()
                        sleep(4)
                        self.wfile.write(data[65536:])
                except (BrokenPipeError, ConnectionResetError, ssl.SSLEOFError):
                    pass
                return
            self.respond(200, mime, data)
            return
        bounds = re.fullmatch(r"bytes=(\d+)-(\d*)", requested)
        if not bounds or int(bounds[1]) >= len(data):
            self.response(416, {})
            return
        start = int(bounds[1])
        end = min(int(bounds[2]), len(data) - 1) if bounds[2] else len(data) - 1
        self.send_response(206)
        self.send_header("Content-Type", mime)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Range", f"bytes {start}-{end}/{len(data)}")
        self.send_header("Content-Length", str(end - start + 1))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data[start:end + 1])

    def authorized_live(self):
        return 'Token="synthetic-fixture"' in self.headers.get("Authorization", "")

    def serve_live(self, path, query):
        if not self.authorized_live() or any(key.lower().replace("_", "") == "apikey" for key in query):
            self.response(401, {})
            return
        live = self.server.live
        with live.lock:
            if path == "/fixture/live":
                state = dict(live.state, events=list(live.state["events"]))
                return self.response(200, state)
            if "closed" in live.state["events"]:
                live.state["lateFetches"] += 1
                return self.response(410, {})
            if path == "/live/index.m3u8":
                if not all(query.get(key) == [expected] for key, expected in (
                    ("MediaSourceId", LIVE_SOURCE), ("PlaySessionId", LIVE_SESSION), ("LiveStreamId", LIVE_TUNER)
                )):
                    return self.response(422, {})
                payload = live.playlist()
                mime = "application/vnd.apple.mpegurl"
            elif Path(path).name in live.media:
                live.state["segments"] += 1
                payload = live.media[Path(path).name]
                mime = "video/mp2t"
            else:
                return self.response(404, {})
        try:
            self.respond(200, mime, payload)
        except (BrokenPipeError, ConnectionResetError, ssl.SSLEOFError):
            pass

    def do_POST(self):
        size = int(self.headers.get("Content-Length", "0"))
        body = json.loads(self.rfile.read(size) or b"{}")
        if self.path == "/Users/AuthenticateByName" and body == {"Username": "synthetic-viewer", "Pw": ""}:
            self.response(200, {"AccessToken": "synthetic-fixture", "User": {"Id": "synthetic-viewer", "Name": "Viewer"}})
        elif self.server.live:
            self.live_command(urlsplit(self.path), body)
        elif self.server.hls and urlsplit(self.path).path == f"/Items/{ITEM_ID}/PlaybackInfo" and not body.get("EnableDirectPlay"):
            self.response(200, {"MediaSources": [{"Id": SOURCE_ID, "SupportsDirectPlay": False,
                "TranscodingUrl": f"/Videos/{ITEM_ID}/master.m3u8?api_key=synthetic-fixture",
                "RunTimeTicks": 180000000, "Container": "mp4"}], "PlaySessionId": "fixture-hls"})
        elif self.server.media and urlsplit(self.path).path == f"/Items/{ITEM_ID}/PlaybackInfo" and body.get("EnableDirectPlay"):
            self.response(200, {"MediaSources": [{"Id": SOURCE_ID, "SupportsDirectPlay": True,
                                                   "RunTimeTicks": 180000000, "Container": "mp4"}],
                                "PlaySessionId": "fixture-playback"})
        else:
            self.response(401, {})

    def live_command(self, url, body):
        if not self.authorized_live():
            return self.response(401, {})
        live = self.server.live
        with live.lock:
            if url.path == "/Items/channel/PlaybackInfo" and body.get("AutoOpenLiveStream") is True:
                live.state["opened"] += 1
                return self.response(200, {"PlaySessionId": LIVE_SESSION, "MediaSources": [{
                    "Id": LIVE_SOURCE, "LiveStreamId": LIVE_TUNER, "DirectStreamUrl": "/live/index.m3u8",
                    "SupportsDirectStream": True, "Container": "ts"}]})
            if url.path.startswith("/Sessions/Playing"):
                stopped = url.path.endswith("/Stopped")
                if not all(body.get(key) == expected for key, expected in (
                    ("ItemId", "channel"), ("MediaSourceId", LIVE_SOURCE), ("PlaySessionId", LIVE_SESSION),
                    ("LiveStreamId", None if stopped else LIVE_TUNER)
                )):
                    return self.response(422, {})
                if stopped:
                    live.state["events"].append("stopped")
                elif url.path == "/Sessions/Playing":
                    live.state["events"].append("started")
                return self.respond(204, "application/json", b"")
            if url.path == "/LiveStreams/Close" and parse_qs(url.query).get("LiveStreamId") == [LIVE_TUNER]:
                live.state["events"].append("closed")
                return self.respond(204, "application/json", b"")
        self.response(404, {})

    def response(self, status, content):
        self.respond(status, "application/json", json.dumps(content).encode())

    def respond(self, status, content_type, data):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    def log_message(self, *_):
        pass


def start(stack, directory, verify_mode=None, media=None, hls=None, live=None):
    server = stack.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), Handler))
    server.other_port = None
    server.media = media
    server.hls = hls or {}
    server.live = live
    if verify_mode is not None:
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(directory / "server.pem", directory / "server.key")
        tls.load_verify_locations(directory / "ca.pem")
        tls.verify_mode = verify_mode
        server.socket = tls.wrap_socket(server.socket, server_side=True)
    thread = Thread(target=server.serve_forever, daemon=True)
    thread.start()
    stack.callback(server.shutdown)
    return server


def trust_only_disposable_simulator(simulator_id, directory):
    inventory = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "-j"]))
    approved = any(device["udid"] == simulator_id and device["name"].startswith("Moonfin Disposable mTLS Probe")
                   for devices in inventory["devices"].values() for device in devices)
    if not approved:
        raise RuntimeError("Playback modes require a disposable simulator named Moonfin Disposable mTLS Probe…")
    subprocess.run(["xcrun", "simctl", "keychain", simulator_id, "add-root-cert", str(directory / "ca.pem")], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("simulator_id")
    parser.add_argument("--derived-data")
    playback = parser.add_mutually_exclusive_group()
    playback.add_argument("--progressive", action="store_true", help="Exercise signed progressive AVPlayer playback.")
    playback.add_argument("--hls", action="store_true", help="Exercise signed adaptive AVPlayer playback through scoped local HLS.")
    playback.add_argument("--live-hls", action="store_true", help="Exercise signed rolling Live TV and authenticated tuner closure.")
    parser.add_argument("--test-without-building", action="store_true", help="Reuse a signed test bundle in --derived-data.")
    args = parser.parse_args()
    if args.test_without_building and not args.derived_data:
        parser.error("--test-without-building requires --derived-data")
    results = Path(mkdtemp(prefix="moonfin-mtls-results-"))
    with TemporaryDirectory(prefix="moonfin-disposable-mtls-") as work, contextlib.ExitStack() as stack:
        directory = Path(work)
        generate(directory)
        media = None
        hls = None
        live = None
        untrusted_origin = ""
        if args.progressive or args.hls:
            trust_only_disposable_simulator(args.simulator_id, directory)
            sample = ROOT / "native-apple/Resources/Demo.mp4"
            media = sample.read_bytes()
            untrusted_directory = directory / "untrusted"
            untrusted_directory.mkdir()
            generate(untrusted_directory)
            untrusted = start(stack, untrusted_directory, ssl.CERT_NONE, media)
            untrusted_origin = f"https://127.0.0.1:{untrusted.server_port}"
        if args.hls:
            hls = make_hls(directory)
        if args.live_hls:
            trust_only_disposable_simulator(args.simulator_id, directory)
            live = RollingLiveFixture(directory)
        required = start(stack, directory, ssl.CERT_REQUIRED, media, hls, live)
        optional = start(stack, directory, ssl.CERT_OPTIONAL, media)
        plain = start(stack, directory, hls=hls)
        required.other_port = optional.server_port
        environment = dict(os.environ,
            TEST_RUNNER_MOONFIN_MTLS_REQUIRED=f"https://127.0.0.1:{required.server_port}",
            TEST_RUNNER_MOONFIN_MTLS_OPTIONAL=f"https://127.0.0.1:{optional.server_port}",
            TEST_RUNNER_MOONFIN_MTLS_PLAIN=f"http://127.0.0.1:{plain.server_port}",
            TEST_RUNNER_MOONFIN_MTLS_ANCHOR=str(directory / "ca.der"),
            TEST_RUNNER_MOONFIN_MTLS_UNTRUSTED=untrusted_origin,
            TEST_RUNNER_MOONFIN_MTLS_BUNDLE=str(directory / "disposable-client.p12"),
            TEST_RUNNER_MOONFIN_MTLS_PROGRESSIVE="1" if args.progressive else "0",
            TEST_RUNNER_MOONFIN_MTLS_HLS="1" if args.hls else "0",
            TEST_RUNNER_MOONFIN_MTLS_LIVE_HLS="1" if args.live_hls else "0")
        result = results / "ClientCertificates.xcresult"
        print(f"XCTest results: {result}", flush=True)
        if args.live_hls:
            tests = ["-only-testing:MoonfinNativeTests/ProtectedLiveHLSPlaybackTests"]
        elif args.hls:
            tests = ["-only-testing:MoonfinNativeTests/ProtectedHLSPlaybackTests"]
        elif args.progressive:
            tests = ["-only-testing:MoonfinNativeTests/CertificateProgressivePlaybackTests"]
        else:
            tests = ["-only-testing:MoonfinNativeTests/ServerClientCertificateTests",
                     "-only-testing:MoonfinNativeUITests/ClientCertificateUITests"]
        subprocess.run([
            "xcodebuild", "-project", "native-apple/MoonfinNative.xcodeproj", "-scheme", "MoonfinNative",
            "-destination", f"platform=iOS Simulator,id={args.simulator_id}", "-parallel-testing-enabled", "NO", "-jobs", "2",
            "-derivedDataPath", args.derived_data or str(directory / "DerivedData"), "-resultBundlePath", str(result),
            *tests, "test-without-building" if args.test_without_building else "test",
        ], check=True, cwd=ROOT, env=environment)


def make_hls(directory):
    sample = directory / "hls-sample.mp4"
    subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-f", "lavfi", "-i", "testsrc2=duration=18:size=320x180:rate=24",
                    "-f", "lavfi", "-i", "sine=frequency=550:duration=18", "-c:v", "libx264", "-pix_fmt", "yuv420p",
                    "-preset", "fast", "-g", "48", "-keyint_min", "48", "-sc_threshold", "0", "-c:a", "aac", "-shortest",
                    str(sample)], cwd=directory, check=True)
    subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-i", str(sample), "-c", "copy", "-hls_time", "2",
                    "-hls_playlist_type", "vod", "-hls_flags", "independent_segments",
                    "-hls_segment_filename", "segment%02d.ts", "variant.m3u8"],
                   cwd=directory, check=True)
    subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-i", str(sample), "-c", "copy", "-hls_time", "2",
                    "-hls_playlist_type", "vod", "-hls_segment_type", "fmp4", "-hls_flags", "single_file",
                    "-hls_segment_filename", "fragments.mp4", "fragmented.m3u8"], cwd=directory, check=True)
    path = f"/Videos/{ITEM_ID}/"
    mime = "application/vnd.apple.mpegurl"
    master = b"#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=494000\nvariant.m3u8?ApiKey=synthetic-fixture\n"
    source = (directory / "variant.m3u8").read_text()
    variant = "\n".join(line if line.startswith("#") or not line else line + "?api_key=synthetic-fixture"
                        for line in source.splitlines()).encode() + b"\n"
    files = {path + "master.m3u8": (master, mime), path + "variant.m3u8": (variant, mime)}
    files.update((path + segment.name, (segment.read_bytes(), "video/mp2t")) for segment in directory.glob("segment*.ts"))
    files[path + "fragmented.m3u8"] = ((directory / "fragmented.m3u8").read_bytes(), mime)
    files[path + "fragments.mp4"] = ((directory / "fragments.mp4").read_bytes(), "video/mp4")
    files[path + "slow.m3u8"] = (b"#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\ntoo-slow.ts\n#EXT-X-ENDLIST\n", mime)
    files[path + "too-slow.ts"] = ((directory / "segment00.ts").read_bytes(), "video/mp2t")
    return files


class RollingLiveFixture:
    def __init__(self, directory):
        generator = run_path(Path(__file__).with_name("run-live-hls-fixture.py"))["generate_segments"]
        self.segments = generator(directory)
        self.media = {name: (directory / name).read_bytes() for _, name in self.segments}
        self.lock = Lock()
        self.started_at = None
        self.anchor = datetime.now(timezone.utc) - timedelta(seconds=80)
        self.state = dict(opened=0, playlists=0, segments=0, latestSequence=0, events=[], lateFetches=0)

    def playlist(self):
        if self.started_at is None:
            self.started_at = monotonic()
        window = 40
        sequence = min(int((monotonic() - self.started_at) / 2), len(self.segments) - window)
        self.state["playlists"] += 1
        self.state["latestSequence"] = sequence
        print(f"Protected rolling HLS refresh at sequence {sequence}", flush=True)
        date = self.anchor + timedelta(seconds=2 * sequence)
        stamp = date.isoformat(timespec="milliseconds").replace("+00:00", "Z")
        lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:2", f"#EXT-X-MEDIA-SEQUENCE:{sequence}",
                 "#EXT-X-INDEPENDENT-SEGMENTS", f"#EXT-X-PROGRAM-DATE-TIME:{stamp}"]
        for duration, name in self.segments[sequence:sequence + window]:
            lines.extend([f"#EXTINF:{duration},", f"{name}?api_key=synthetic-fixture"])
        return ("\n".join(lines) + "\n").encode()


if __name__ == "__main__":
    main()
