#!/usr/bin/env python3
"""Run Apple TV Quick Connect against an isolated stock Jellyfin instance."""
import argparse
from contextlib import ExitStack
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import importlib.util
import json
from pathlib import Path
import secrets
import signal
from threading import Lock
import time
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import Request, urlopen
from uuid import uuid4


SPEC = importlib.util.spec_from_file_location("live_jellyfin", Path(__file__).with_name("run-live-jellyfin.py"))
live = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(live)


def provision(address):
    admin = live.Jellyfin(address)
    for _ in range(45):
        try:
            admin.request("/Startup/Configuration")
            info = admin.request("/System/Info/Public")
            break
        except (OSError, RuntimeError):
            time.sleep(1)
    else:
        raise RuntimeError("The disposable Jellyfin server did not start")

    admin_name = "Quick Connect Fixture Bootstrap"
    password = secrets.token_urlsafe(24)
    admin.request("/Startup/Configuration", "POST", {
        "UICulture": "en-US", "MetadataCountryCode": "US", "PreferredMetadataLanguage": "en"
    })
    admin.request("/Startup/FirstUser")
    admin.request("/Startup/User", "POST", {"Name": admin_name, "Password": password})
    admin.request("/Startup/RemoteAccess", "POST", {
        "EnableRemoteAccess": True, "EnableAutomaticPortMapping": False
    })
    admin.request("/Startup/Complete", "POST")
    login = admin.request("/Users/AuthenticateByName", "POST", {"Username": admin_name, "Pw": password})
    admin.authorization += f', Token="{login["AccessToken"]}"'
    if not admin.request("/QuickConnect/Enabled"):
        config = admin.request("/System/Configuration")
        config["QuickConnectAvailable"] = True
        admin.request("/System/Configuration", "POST", config)
    assert admin.request("/QuickConnect/Enabled") is True

    viewers = []
    for name in ("Initial Fixture Viewer", "Approved Quick Connect Viewer"):
        password = secrets.token_urlsafe(24)
        admin.request("/Users/New", "POST", {"Name": name, "Password": password})
        device = live.Jellyfin(address)
        device.authorization = device.authorization.replace("moonfin-fixture", uuid4().hex)
        login = device.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
        assert login["User"]["Policy"]["IsAdministrator"] is False
        device.authorization += f', Token="{login["AccessToken"]}"'
        viewers.append((device, login))
    return info, viewers


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        return

    def respond(self, status, body, content_type="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def payload(self, body):
        return json.loads(body or b"{}")

    def handle_request(self):
        incoming = urlsplit(self.path)
        base_path = self.server.base_path
        if base_path and not incoming.path.startswith(base_path + "/"):
            return self.respond(404, b"{}")
        path = incoming._replace(path=incoming.path[len(base_path):])
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        if path.path == "/fixture/initial" and self.command == "GET":
            return self.respond(200, json.dumps(self.server.initial).encode())
        if path.path == "/fixture/state" and self.command == "GET":
            with self.server.lock:
                state = json.dumps(self.server.receipt).encode()
            return self.respond(200, state)
        if path.path == "/fixture/approve" and self.command == "POST":
            code = self.payload(body).get("code", "")
            with self.server.lock:
                ordinal = self.server.codes.get(code)
            if ordinal is None:
                return self.respond(400, b"false")
            try:
                approved = self.server.approver.request("/QuickConnect/Authorize?" + urlencode({"code": code}), "POST")
            except RuntimeError:
                return self.respond(409, b"false")
            if approved is True:
                with self.server.lock:
                    self.server.receipt["approvals"].append(ordinal)
            return self.respond(200, json.dumps(approved).encode())
        if path.path.startswith("/fixture/") or self.path.startswith("//"):
            return self.respond(404, b"{}")

        headers = {key: self.headers[key] for key in ("Authorization", "Content-Type", "User-Agent") if key in self.headers}
        target = path.path + ("?" + path.query if path.query else "")
        request = Request(self.server.upstream + target, data=body or None, headers=headers, method=self.command)
        try:
            with urlopen(request, timeout=10) as response:
                status, content_type, raw = response.status, response.headers.get("Content-Type"), response.read()
        except HTTPError as error:
            status, content_type, raw = error.code, error.headers.get("Content-Type"), error.read()
        except OSError:
            return self.respond(502, b"{}")
        with self.server.lock:
            if path.path == "/System/Info/Public" and status == 200:
                self.server.receipt["versionReads"] += 1
                if self.server.advertised_version is not None:
                    raw = json.dumps({**self.payload(raw), "Version": self.server.advertised_version}).encode()
            elif path.path == "/QuickConnect/Initiate" and status == 200:
                answer = self.payload(raw)
                ordinal = len(self.server.receipt["polls"]) + 1
                self.server.secret_numbers[answer["Secret"]] = ordinal
                self.server.codes[answer["Code"]] = ordinal
                self.server.receipt["polls"].append(0)
            elif path.path == "/QuickConnect/Connect":
                secret = parse_qs(path.query).get("Secret", [""])[0]
                ordinal = self.server.secret_numbers.get(secret)
                if ordinal is not None:
                    self.server.receipt["polls"][ordinal - 1] += 1
            elif path.path == "/Users/AuthenticateWithQuickConnect":
                ordinal = self.server.secret_numbers.get(self.payload(body).get("Secret"))
                self.server.receipt["redemptions"].append({"challenge": ordinal, "status": status})
            elif path.path == "/Users/AuthenticateByName":
                self.server.receipt["passwordRequests"] += 1
            elif status == 200 and path.path == f"/Users/{self.server.approved_id}/Views":
                self.server.receipt["approvedViewerLoaded"] = True
        return self.respond(status, raw, content_type or "application/octet-stream")

    do_GET = handle_request
    do_POST = handle_request


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", default="jellyfin/jellyfin:10.11.8")
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--prefixed", action="store_true", help="Expose Jellyfin under /proxy/jellyfin.")
    parser.add_argument("--advertised-version", help="Override only system metadata for a compatibility case.")
    args = parser.parse_args()
    name = f"moonfin-quick-connect-{uuid4().hex[:10]}"
    with ExitStack() as cleanup:
        live.run("docker", "run", "--rm", "--pull", "never", "-d", "--name", name,
                 "-p", "127.0.0.1::8096", args.image, capture=True)
        cleanup.callback(live.run, "docker", "stop", name, capture=True)
        published = live.run("docker", "port", name, "8096/tcp", capture=True).strip()
        assert published.startswith("127.0.0.1:")
        upstream = "http://" + published
        info, [(_, initial), (approver, approved)] = provision(upstream)
        with ThreadingHTTPServer(("127.0.0.1", args.port), Handler) as server:
            server.upstream = upstream
            server.base_path = "/proxy/jellyfin" if args.prefixed else ""
            server.advertised_version = args.advertised_version
            server.initial = {"id": initial["User"]["Id"], "name": initial["User"]["Name"], "token": initial["AccessToken"]}
            server.approver = approver
            server.approved_id = approved["User"]["Id"]
            server.lock = Lock()
            server.secret_numbers = {}
            server.codes = {}
            server.receipt = {"jellyfinVersion": info["Version"], "polls": [], "approvals": [], "redemptions": [],
                              "passwordRequests": 0, "approvedViewerLoaded": False, "versionReads": 0}
            if args.advertised_version is not None:
                server.receipt["advertisedVersion"] = args.advertised_version
            print(f"http://127.0.0.1:{server.server_port}{server.base_path}", flush=True)
            print(f"Disposable stock Jellyfin {info['Version']} in {name}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    def stop(*_):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, stop)
    try:
        main()
    except KeyboardInterrupt:
        pass
