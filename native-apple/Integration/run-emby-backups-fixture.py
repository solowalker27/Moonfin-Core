#!/usr/bin/env python3
"""Serve the read-only Emby Backup & Restore plugin inventory on loopback."""

import json
import runpy
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Event, Lock
from urllib.parse import urlsplit


BASE = runpy.run_path(str(Path(__file__).with_name("run-admin-backups-fixture.py")))
PREFIX = "/proxy/emby"
INVENTORY = {
    "FullBackupInfo": {
        "Name": "embyserver-backup-full", "DateCreated": "2026-12-02T18:25:00Z",
        "ServerVersion": "4.10.1.0", "CanRestore": True, "IsFullBackup": True,
    },
    "LightBackups": [
        {"Name": "library.db-20261201", "DateCreated": "2026-12-01T01:00:00Z"},
        {"DateCreated": "2026-12-01T00:00:00Z"},
        {"Name": "library.db-20261123", "DateCreated": "invalid"},
    ],
}
EMPTY = {"FullBackupInfo": {"IsFullBackup": False, "CanRestore": False}, "LightBackups": []}


class EmbyBackupsFixture(BASE["Fixture"]):
    lock = Lock()
    reads = []
    writes = []
    inventory_held = Event()
    inventory_released = Event()
    inventory_finished = Event()
    mode = "inventory"

    def target(self):
        url = urlsplit(self.path)
        if not url.path.startswith(PREFIX + "/"):
            self.reply({}, 404)
            return None
        return url.path.removeprefix(PREFIX)

    def do_GET(self):
        path = self.target()
        if path is None:
            return
        if path.startswith("/backup-fixture/"):
            return self.control(path.rsplit("/", 1)[-1])
        if path == "/System/Info/Public":
            return self.reply({"ServerName": "Emby Backups Fixture", "Version": "4.10.1.0"})
        authorization = self.headers.get("Authorization", "")
        profile = next((name for name in BASE["PROFILES"] if f'Token="fixture-{name}"' in authorization), None)
        if path == "/BackupRestore/BackupInfo":
            return self.inventory(profile)
        if profile and path == f"/Users/{profile}":
            display_name, administrator = BASE["PROFILES"][profile]
            return self.reply({"Id": profile, "Name": display_name,
                               "Policy": {"IsAdministrator": administrator, "IsDisabled": False}})
        if profile and path == "/System/Info":
            return self.reply({"ServerName": "Emby Backups Fixture", "Version": "4.10.1.0"})
        if profile and path in ("/Users/Query", "/Library/VirtualFolders/Query"):
            return self.reply({"Items": []})
        self.path = self.path.removeprefix(PREFIX)
        return super().do_GET()

    def do_POST(self):
        path = self.target()
        if path is None:
            return
        if path == "/Users/AuthenticateByName":
            self.path = self.path.removeprefix(PREFIX)
            return super().do_POST()
        return self.record_write()

    def inventory(self, profile):
        mode = type(self).mode
        if profile != "admin":
            status = 403
        elif urlsplit(self.path).query:
            status = 422
        else:
            status = {"plugin-absent": 404, "inventory-failure": 503}.get(mode, 200)
        with self.lock:
            self.reads.append({"profile": profile or "unauthorized", "status": status})
        if status != 200:
            return self.reply({}, status)
        if mode == "hold-inventory":
            payload = json.dumps(INVENTORY).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.inventory_held.set()
            try:
                if self.inventory_released.wait(timeout=180):
                    self.wfile.write(payload)
            except (BrokenPipeError, ConnectionResetError):
                pass
            finally:
                self.inventory_finished.set()
            return
        self.reply(EMPTY if mode == "empty-inventory" else INVENTORY)

    def control(self, operation):
        if operation == "state":
            with self.lock:
                self.reply({"reads": self.reads, "writes": self.writes, "held": self.inventory_held.is_set(),
                            "finished": self.inventory_finished.is_set()})
        elif operation in {"plugin-absent", "inventory-failure", "empty-inventory", "hold-inventory"}:
            type(self).mode = operation
            self.reply({})
        elif operation == "release-inventory":
            self.inventory_released.set()
            self.reply({})
        else:
            self.reply({}, 404)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), EmbyBackupsFixture) as server:
        print(f"MOONFIN_EMBY_BACKUPS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{PREFIX}", flush=True)
        server.serve_forever()
