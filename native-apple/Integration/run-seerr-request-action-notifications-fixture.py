#!/usr/bin/env python3
"""Serve synthetic Seerr request notifications and scoped mutations on loopback."""

from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import re
from runpy import run_path
from threading import Lock
from urllib.parse import urlsplit


SHARED = run_path(Path(__file__).with_name("run-seerr-notifications-fixture.py"))
API = SHARED["API"]
MANAGER = SHARED["USERS"]["manager"]


class Fixture(SHARED["Fixture"]):
    def log_message(self, *_):
        pass

    def do_GET(self):
        path = urlsplit(self.path).path
        source = self.profile()
        if path == "/fixture/receipt":
            with self.server.lock:
                return self.reply(200, {
                    "posts": self.server.posts[:],
                    "openStreams": len(self.server.streams),
                    "openedStreams": self.server.calls.count("manager GET /Moonfin/Settings/Stream"),
                    "requestReads": self.server.request_reads[:],
                    "attempts": self.server.attempts[:],
                    "decisions": self.server.decisions[:],
                    "providerCalls": self.server.provider_calls[:],
                })
        if path == "/Moonfin/Seerr/Status" and source == "manager":
            with self.server.lock:
                self.server.provider_calls.append("manager status")
        if path == API + "/auth/me" and source == "manager":
            with self.server.lock:
                self.server.provider_calls.append("manager auth")
                user_id = MANAGER["id"] + 1 if self.server.different_seerr_user else MANAGER["id"]
                return self.reply(200, {**MANAGER, "id": user_id, "permissions": 16 if self.server.manager else 0})
        if match := re.fullmatch(API + r"/request/(\d+)", path):
            request_id = int(match.group(1))
            with self.server.lock:
                self.server.provider_calls.append(f"{source} request {request_id}")
                self.server.request_reads.append(request_id)
                status = self.server.requests.get(request_id)
                if source != "manager" or not self.server.manager:
                    return self.reply(403)
                if status is None:
                    return self.reply(404)
                response_id = 99 if request_id == 33 else request_id
                return self.reply(200, {**SHARED["REQUEST"], "id": response_id, "status": status})
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/fixture/request-state":
            settings = self.read_json()
            with self.server.lock:
                if "requestID" in settings and "status" in settings:
                    self.server.requests[settings["requestID"]] = settings["status"]
                if "manager" in settings:
                    self.server.manager = settings["manager"]
                if "differentSeerrUser" in settings:
                    self.server.different_seerr_user = settings["differentSeerrUser"]
            return self.reply(204)
        if match := re.fullmatch(API + r"/request/(\d+)/(approve|decline)", path):
            source = self.profile()
            request_id, action = int(match.group(1)), match.group(2)
            fields = self.read_json()
            with self.server.lock:
                attempt = {"profile": source or "anonymous", "requestID": request_id, "action": action}
                self.server.attempts.append(attempt)
                if source != "manager" or not self.server.manager or request_id == 29:
                    return self.reply(403)
                if fields != {} or self.server.requests.get(request_id) != 1:
                    return self.reply(409)
                self.server.requests[request_id] = 2 if action == "approve" else 3
                self.server.decisions.append(attempt)
                return self.reply(204)
        return super().do_POST()

    def read_json(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        return json.loads(raw) if raw else None


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.lock = Lock()
        server.preferences = dict(SHARED["INITIAL"])
        server.posts = []
        server.calls = []
        server.streams = set()
        server.rejected_notifications = 0
        server.requests = dict.fromkeys((27, 28, 29, 30, 31, 32, 33), 1)
        server.manager = True
        server.different_seerr_user = False
        server.request_reads = []
        server.attempts = []
        server.decisions = []
        server.provider_calls = []
        print(f"MOONFIN_SEERR_REQUEST_ACTION_NOTIFICATIONS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
