#!/usr/bin/env python3
"""Run signed simulator tests against disposable, loopback-only TLS identities."""
import argparse
import contextlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import ssl
import subprocess
from tempfile import TemporaryDirectory, mkdtemp
from threading import Thread

ROOT = Path(__file__).resolve().parents[2]
PASSWORD = "only-a-disposable-fixture"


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
        if self.path == "/System/Info/Public":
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

    def do_POST(self):
        size = int(self.headers.get("Content-Length", "0"))
        body = json.loads(self.rfile.read(size))
        if self.path == "/Users/AuthenticateByName" and body == {"Username": "synthetic-viewer", "Pw": ""}:
            self.response(200, {"AccessToken": "synthetic-fixture", "User": {"Id": "synthetic-viewer", "Name": "Viewer"}})
        else:
            self.response(401, {})

    def response(self, status, content):
        data = json.dumps(content).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *_):
        pass


def start(stack, directory, verify_mode=None):
    server = stack.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), Handler))
    server.other_port = None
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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("simulator_id")
    parser.add_argument("--derived-data")
    args = parser.parse_args()
    results = Path(mkdtemp(prefix="moonfin-mtls-results-"))
    with TemporaryDirectory(prefix="moonfin-disposable-mtls-") as work, contextlib.ExitStack() as stack:
        directory = Path(work)
        generate(directory)
        required = start(stack, directory, ssl.CERT_REQUIRED)
        optional = start(stack, directory, ssl.CERT_OPTIONAL)
        plain = start(stack, directory)
        required.other_port = optional.server_port
        environment = dict(os.environ,
            TEST_RUNNER_MOONFIN_MTLS_REQUIRED=f"https://127.0.0.1:{required.server_port}",
            TEST_RUNNER_MOONFIN_MTLS_OPTIONAL=f"https://127.0.0.1:{optional.server_port}",
            TEST_RUNNER_MOONFIN_MTLS_PLAIN=f"http://127.0.0.1:{plain.server_port}",
            TEST_RUNNER_MOONFIN_MTLS_ANCHOR=str(directory / "ca.der"),
            TEST_RUNNER_MOONFIN_MTLS_BUNDLE=str(directory / "disposable-client.p12"))
        result = results / "ClientCertificates.xcresult"
        print(f"XCTest results: {result}", flush=True)
        subprocess.run([
            "xcodebuild", "-project", "native-apple/MoonfinNative.xcodeproj", "-scheme", "MoonfinNative",
            "-destination", f"platform=iOS Simulator,id={args.simulator_id}", "-parallel-testing-enabled", "NO", "-jobs", "2",
            "-derivedDataPath", args.derived_data or str(directory / "DerivedData"), "-resultBundlePath", str(result),
            "-only-testing:MoonfinNativeTests/ServerClientCertificateTests",
            "-only-testing:MoonfinNativeUITests/ClientCertificateUITests", "test",
        ], check=True, cwd=ROOT, env=environment)


if __name__ == "__main__":
    main()
