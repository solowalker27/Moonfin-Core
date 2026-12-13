#!/usr/bin/env python3
"""Serve peer edits and conflicting receipts without accepting settings writes."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from threading import Lock
from urllib.parse import parse_qs, urlsplit

shared = run_path(Path(__file__).with_name("run-home-settings-sync-fixture.py"))
Base = shared["Fixture"]
ORIGINAL = deepcopy(shared["ORIGINAL"])
ORIGINAL[1]["enabled"] = True


def peer_layout(title, reference):
    rows = deepcopy(ORIGINAL)
    target = rows[1]
    target["pluginDisplayText"] = title
    target["enabled"] = False
    config = json.loads(target["pluginAdditionalData"])
    config["params"]["id"] = reference
    target["pluginAdditionalData"] = json.dumps(config)
    return rows


class PeerEditFixture(Base):
    def do_GET(self):
        request = urlsplit(self.path)
        path = request.path
        if path.startswith("/fixture/"):
            with self.server.lock:
                if path == "/fixture/state":
                    return self.respond({"reads": self.server.resolved_reads, "writes": self.server.writes})
                if path == "/fixture/peer-with-mismatch":
                    self.server.sections = peer_layout("From Other iPhone", "26")
                    self.server.resolved = peer_layout("Unconfirmed Picks", "27")
                    self.server.revision += 1
                elif path == "/fixture/confirm-peer":
                    self.server.resolved = self.server.sections
                elif path == "/fixture/another-peer":
                    self.server.sections = peer_layout("Later Peer Picks", "27")
                    self.server.resolved = self.server.sections
                    self.server.revision += 1
                else:
                    return self.respond({}, 404)
                return self.respond({"armed": True})

        if path not in {"/Moonfin/Settings", "/Moonfin/Settings/Resolved/mobile", "/Moonfin/CustomRows/Items"}:
            return super().do_GET()
        if not self.authorized():
            return self.respond({}, 401)
        if path == "/Moonfin/CustomRows/Items":
            query = parse_qs(request.query)
            params = json.loads(query.get("params", ["{}"])[0])
            if query.get("source") == ["tmdb"] and query.get("type") == ["user_list"] and params.get("id") in {"25", "26", "27"}:
                return self.respond({"success": True, "items": [{"name": "Fixture Film", "type": "Movie",
                                                                 "providerIds": {"Tmdb": params["id"]}}]})
            return self.respond({}, 422)
        with self.server.lock:
            if path.endswith("/Resolved/mobile"):
                self.server.resolved_reads += 1
                return self.respond({"homeSections": self.server.resolved})
            return self.respond({"lastUpdated": self.server.revision, "mobile": {"homeSections": self.server.sections}})

    def do_POST(self):
        if urlsplit(self.path).path != "/Moonfin/Settings/Profile/mobile":
            return super().do_POST()
        if not self.authorized():
            return self.respond({}, 401)
        with self.server.lock:
            self.server.writes += 1
        return self.respond({}, 422)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), PeerEditFixture) as server:
        server.lock = Lock()
        server.sections = deepcopy(ORIGINAL)
        server.resolved = server.sections
        server.revision = 300
        server.resolved_reads = server.writes = 0
        print(f"MOONFIN_HOME_ROW_PEER_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
