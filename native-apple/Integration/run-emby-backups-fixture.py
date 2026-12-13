#!/usr/bin/env python3
"""Serve the Emby Backup & Restore plugin and synthetic task on loopback."""

import argparse
import json
import runpy
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Event, Lock
from urllib.parse import unquote, urlsplit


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
BACKUP_TASK_ID = "emby-backup + α"
ARCHIVE = {"Name": "library.db-20261203", "DateCreated": "2026-12-03T01:00:00Z"}
RESTORE_ARCHIVE = {"Name": "library.db + 中文", "DateCreated": "2026-11-14T01:00:00Z"}


class EmbyBackupsFixture(BASE["Fixture"]):
    lock = Lock()
    reads = []
    writes = []
    inventory_held = Event()
    inventory_released = Event()
    inventory_finished = Event()
    mode = "inventory"
    creation_enabled = False
    backup_starts = []
    task_discovery_profiles = []
    running_observations = 0
    task_state = "Idle"
    result = None
    archive_created = False
    emby_restore_enabled = False
    restore_attempts = []
    restore_probes = 0
    restore_status = 204
    restore_accepted = False
    full_replaced = False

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
            with self.lock:
                if self.restore_accepted:
                    type(self).restore_probes += 1
            return self.reply({"ServerName": "Emby Backups Fixture", "Version": "4.10.1.0"})
        profile = self.profile_name()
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
        if self.creation_enabled and not urlsplit(self.path).query:
            if path == "/ScheduledTasks":
                return self.discover_task(profile)
            if unquote(path) == f"/ScheduledTasks/{BACKUP_TASK_ID}":
                return self.backup_task_details(profile)
        self.path = self.path.removeprefix(PREFIX)
        return super().do_GET()

    def do_POST(self):
        path = self.target()
        if path is None:
            return
        if path == "/Users/AuthenticateByName":
            self.path = self.path.removeprefix(PREFIX)
            return super().do_POST()
        if self.creation_enabled and unquote(path) == f"/ScheduledTasks/Running/{BACKUP_TASK_ID}":
            return self.start_backup()
        if self.emby_restore_enabled and path == "/BackupRestore/Restore":
            return self.restore_backup()
        return self.record_write()

    def profile_name(self):
        authorization = self.headers.get("Authorization", "")
        return next((name for name in BASE["PROFILES"] if f'Token="fixture-{name}"' in authorization), None)

    def task_info(self):
        return {"Id": BACKUP_TASK_ID, "Key": "EmbyServerBackup", "Name": "Emby Server Backup",
                "State": self.task_state, "IsHidden": True, "LastExecutionResult": self.result}

    def discover_task(self, profile):
        with self.lock:
            self.task_discovery_profiles.append(profile or "unauthorized")
            payload = [{"Id": "scan", "Key": "RefreshLibrary", "Name": "Scan", "State": "Idle"}, self.task_info()]
        self.reply(payload, 200 if profile == "admin" else 403)

    def backup_task_details(self, profile):
        if profile != "admin":
            return self.reply({}, 403)
        with self.lock:
            if self.task_state == "Running":
                type(self).running_observations += 1
            payload = self.task_info()
        self.reply(payload)

    def start_backup(self):
        profile = self.profile_name()
        body_length = int(self.headers.get("Content-Length", 0))
        with self.lock:
            if profile != "admin":
                status = 403
            elif urlsplit(self.path).query or body_length:
                status = 422
            elif self.task_state != "Idle":
                status = 409
            else:
                status = 204
                type(self).task_state = "Running"
                type(self).running_observations = 0
            self.backup_starts.append({"profile": profile or "unauthorized", "id": BACKUP_TASK_ID,
                                      "bodyLength": body_length, "status": status})
        self.reply({}, status)

    def restore_backup(self):
        profile = self.profile_name()
        try:
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        except (ValueError, TypeError):
            body = {}
        if not isinstance(body, dict):
            body = {}
        with self.lock:
            if profile != "admin":
                status = 403
            elif (urlsplit(self.path).query or self.headers.get("Content-Type") != "application/json"
                  or set(body) != {"RestoreServerId", "UseFiles"} or type(body["RestoreServerId"]) is not bool
                  or body["UseFiles"] not in (None, RESTORE_ARCHIVE["Name"], *(item.get("Name") for item in INVENTORY["LightBackups"]))):
                status = 422
            else:
                status = self.restore_status
            self.restore_attempts.append({"profile": profile or "unauthorized", "restoreServerID": body.get("RestoreServerId", False),
                                          "useFiles": body.get("UseFiles"), "status": status})
            if status == 204:
                type(self).restore_accepted = True
        if status == 500:
            message = b"Emby Premiere is required to restore this backup."
            self.send_response(500)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(message)))
            self.end_headers()
            self.wfile.write(message)
            return
        self.reply({}, status)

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
        if mode == "empty-inventory":
            return self.reply(EMPTY)
        with self.lock:
            full_archive = INVENTORY["FullBackupInfo"]
            database_archives = list(INVENTORY["LightBackups"])
            if self.emby_restore_enabled:
                database_archives.insert(0, RESTORE_ARCHIVE)
                if self.full_replaced:
                    full_archive = {**full_archive, "DateCreated": "2026-12-04T04:10:00Z"}
            if self.archive_created:
                database_archives.append(ARCHIVE)
            payload = {"FullBackupInfo": full_archive, "LightBackups": database_archives}
        self.reply(payload)

    def control(self, operation):
        if operation == "state":
            with self.lock:
                self.reply({"reads": self.reads, "writes": self.writes, "held": self.inventory_held.is_set(),
                            "finished": self.inventory_finished.is_set(), "backupStarts": self.backup_starts,
                            "taskDiscoveryProfiles": self.task_discovery_profiles, "runningObservations": self.running_observations,
                            "restoreAttempts": self.restore_attempts, "restoreProbes": self.restore_probes})
        elif operation in {"plugin-absent", "inventory-failure", "empty-inventory", "hold-inventory"}:
            type(self).mode = operation
            self.reply({})
        elif operation == "release-inventory":
            self.inventory_released.set()
            self.reply({})
        elif self.emby_restore_enabled and operation in {"refuse-restore", "allow-restore", "replace-full-backup"}:
            with self.lock:
                if operation == "replace-full-backup":
                    type(self).full_replaced = True
                else:
                    type(self).restore_status = 500 if operation == "refuse-restore" else 204
            self.reply({})
        elif self.creation_enabled and operation in {"fail-backup", "complete-backup"}:
            with self.lock:
                if self.task_state != "Running":
                    return self.reply({}, 409)
                completed = operation == "complete-backup"
                type(self).task_state = "Idle"
                type(self).result = {"Status": "Completed" if completed else "Failed",
                                     "StartTimeUtc": "2026-12-03T01:00:00Z",
                                     "EndTimeUtc": "2026-12-03T01:00:01Z",
                                     "ErrorMessage": None if completed else "Emby Premiere is required for this backup."}
                type(self).archive_created = completed
            self.reply({})
        else:
            self.reply({}, 404)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--creation", action="store_true", help="Enable the synthetic backup scheduled task.")
    parser.add_argument("--restore", action="store_true", help="Enable synthetic restore receipts on loopback.")
    args = parser.parse_args()
    EmbyBackupsFixture.creation_enabled = args.creation
    EmbyBackupsFixture.emby_restore_enabled = args.restore
    with ThreadingHTTPServer(("127.0.0.1", 0), EmbyBackupsFixture) as server:
        print(f"MOONFIN_EMBY_BACKUPS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{PREFIX}", flush=True)
        server.serve_forever()
