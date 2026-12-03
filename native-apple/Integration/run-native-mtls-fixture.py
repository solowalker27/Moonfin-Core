#!/usr/bin/env python3
"""Run signed simulator tests against disposable, loopback-only TLS identities."""
import argparse
import contextlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import ssl
import subprocess
from tempfile import TemporaryDirectory, mkdtemp
from threading import Thread
from time import sleep
from urllib.parse import parse_qs, urlsplit

ROOT = Path(__file__).resolve().parents[2]
PASSWORD = "only-a-disposable-fixture"
ITEM_ID = "11111111111111111111111111111111"
SOURCE_ID = "22222222222222222222222222222222"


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
    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        if self.server.media and path in ("/MediaDemo.mp4", "/MediaIgnoredRange.mp4", "/MediaIncorrectRange.mp4", "/MediaSlow.mp4"):
            self.serve_media(path)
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

    def do_POST(self):
        size = int(self.headers.get("Content-Length", "0"))
        body = json.loads(self.rfile.read(size))
        if self.path == "/Users/AuthenticateByName" and body == {"Username": "synthetic-viewer", "Pw": ""}:
            self.response(200, {"AccessToken": "synthetic-fixture", "User": {"Id": "synthetic-viewer", "Name": "Viewer"}})
        elif self.server.media and urlsplit(self.path).path == f"/Items/{ITEM_ID}/PlaybackInfo" and body.get("EnableDirectPlay"):
            self.response(200, {"MediaSources": [{"Id": SOURCE_ID, "SupportsDirectPlay": True,
                                                   "RunTimeTicks": 180000000, "Container": "mp4"}],
                                "PlaySessionId": "fixture-playback"})
        else:
            self.response(401, {})

    def response(self, status, content):
        self.respond(status, "application/json", json.dumps(content).encode())

    def respond(self, status, content_type, data):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *_):
        pass


def start(stack, directory, verify_mode=None, media=None):
    server = stack.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), Handler))
    server.other_port = None
    server.media = media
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
        raise RuntimeError("Progressive mode requires a disposable simulator named Moonfin Disposable mTLS Probe…")
    subprocess.run(["xcrun", "simctl", "keychain", simulator_id, "add-root-cert", str(directory / "ca.pem")], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("simulator_id")
    parser.add_argument("--derived-data")
    parser.add_argument("--progressive", action="store_true", help="Exercise signed AVPlayer playback on a disposable simulator with an ephemeral trusted CA.")
    parser.add_argument("--test-without-building", action="store_true", help="Reuse a signed test bundle in --derived-data.")
    args = parser.parse_args()
    if args.test_without_building and not args.derived_data:
        parser.error("--test-without-building requires --derived-data")
    results = Path(mkdtemp(prefix="moonfin-mtls-results-"))
    with TemporaryDirectory(prefix="moonfin-disposable-mtls-") as work, contextlib.ExitStack() as stack:
        directory = Path(work)
        generate(directory)
        media = None
        untrusted_origin = ""
        if args.progressive:
            trust_only_disposable_simulator(args.simulator_id, directory)
            media = (ROOT / "native-apple/Resources/Demo.mp4").read_bytes()
            untrusted_directory = directory / "untrusted"
            untrusted_directory.mkdir()
            generate(untrusted_directory)
            untrusted = start(stack, untrusted_directory, ssl.CERT_NONE, media)
            untrusted_origin = f"https://127.0.0.1:{untrusted.server_port}"
        required = start(stack, directory, ssl.CERT_REQUIRED, media)
        optional = start(stack, directory, ssl.CERT_OPTIONAL, media)
        plain = start(stack, directory)
        required.other_port = optional.server_port
        environment = dict(os.environ,
            TEST_RUNNER_MOONFIN_MTLS_REQUIRED=f"https://127.0.0.1:{required.server_port}",
            TEST_RUNNER_MOONFIN_MTLS_OPTIONAL=f"https://127.0.0.1:{optional.server_port}",
            TEST_RUNNER_MOONFIN_MTLS_PLAIN=f"http://127.0.0.1:{plain.server_port}",
            TEST_RUNNER_MOONFIN_MTLS_ANCHOR=str(directory / "ca.der"),
            TEST_RUNNER_MOONFIN_MTLS_UNTRUSTED=untrusted_origin,
            TEST_RUNNER_MOONFIN_MTLS_BUNDLE=str(directory / "disposable-client.p12"),
            TEST_RUNNER_MOONFIN_MTLS_PROGRESSIVE="1" if args.progressive else "0")
        result = results / "ClientCertificates.xcresult"
        print(f"XCTest results: {result}", flush=True)
        tests = ["-only-testing:MoonfinNativeTests/CertificateProgressivePlaybackTests"] if args.progressive else [
            "-only-testing:MoonfinNativeTests/ServerClientCertificateTests",
            "-only-testing:MoonfinNativeUITests/ClientCertificateUITests"]
        subprocess.run([
            "xcodebuild", "-project", "native-apple/MoonfinNative.xcodeproj", "-scheme", "MoonfinNative",
            "-destination", f"platform=iOS Simulator,id={args.simulator_id}", "-parallel-testing-enabled", "NO", "-jobs", "2",
            "-derivedDataPath", args.derived_data or str(directory / "DerivedData"), "-resultBundlePath", str(result),
            *tests, "test-without-building" if args.test_without_building else "test",
        ], check=True, cwd=ROOT, env=environment)


if __name__ == "__main__":
    main()
