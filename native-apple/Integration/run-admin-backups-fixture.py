#!/usr/bin/env python3
"""Serve stock Jellyfin backup inventory, manifests, and opt-in synthetic mutations."""

import argparse
import json
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Event, Lock
from urllib.parse import parse_qs, urlsplit


PROFILES = {"admin": ("Fixture Administrator", True), "viewer": ("Fixture Viewer", False)}
CURRENT_PATH = r"C:\Moonfin backups\jellyfin + October.zip"
OLDER_PATH = "/config/data/backups/older.zip"
UNDATED_PATH = "/config/data/backups/undated.zip"
CREATED_PATH = "/config/data/backups/created-by-moonfin.zip"
ARCHIVES = [
    {"Path": OLDER_PATH, "DateCreated": "2026-09-01T10:00:00Z"},
    {"Path": UNDATED_PATH, "DateCreated": "0001-01-01T00:00:00Z"},
    {"Path": CURRENT_PATH, "DateCreated": "2026-10-01T10:00:00.125Z"},
]
COUNTS = dict.fromkeys(("MovieCount", "SeriesCount", "EpisodeCount", "AlbumCount",
                        "SongCount", "MusicVideoCount", "BoxSetCount", "BookCount"), 0)


class Fixture(BaseHTTPRequestHandler):
    lock = Lock()
    reads = []
    writes = []
    list_disabled = Event()
    hold_manifest = Event()
    manifest_held = Event()
    manifest_released = Event()
    manifest_finished = Event()
    create_enabled = False
    tasks_running = Event()
    fail_create = Event()
    hold_create = Event()
    attempts = []
    created_archives = []
    restore_enabled = False
    restore_missing = Event()
    restore_accepted = Event()
    restore_ready = Event()
    restore_attempts = []
    restore_probes = []

    def reply(self, payload, status=200):
        body = b"" if status == 204 else json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def record_write(self):
        with self.lock:
            self.writes.append(f"{self.command} {urlsplit(self.path).path}")
        self.reply({}, 404)

    do_DELETE = record_write
    do_PATCH = record_write
    do_PUT = record_write

    def do_POST(self):
        url = urlsplit(self.path)
        if self.create_enabled and url.path == "/Backup/Create" and not url.query:
            self.create_archive()
            return
        if self.restore_enabled and url.path == "/Backup/Restore" and not url.query:
            self.restore_archive()
            return
        if url.path != "/Users/AuthenticateByName":
            self.record_write()
            return
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        profile = body.get("Username")
        if profile not in PROFILES or body != {"Username": profile, "Pw": ""}:
            self.reply({}, 401)
            return
        self.reply({"User": {"Id": profile, "Name": PROFILES[profile][0]}, "AccessToken": f"fixture-{profile}"})

    def restore_archive(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        admin = 'Token="fixture-admin"' in self.headers.get("Authorization", "")
        path = body.get("ArchiveFileName", "") if isinstance(body, dict) else ""
        valid = self.headers.get("Content-Type") == "application/json" and body == {"ArchiveFileName": CURRENT_PATH}
        with self.lock:
            if not admin:
                status = 403
            elif not valid or self.restore_accepted.is_set():
                status = 422
            elif self.restore_missing.is_set():
                self.restore_missing.clear()
                status = 404
            else:
                self.restore_accepted.set()
                status = 204
            profile = "admin" if admin else "unauthorized"
            self.restore_attempts.append({"profile": profile, "path": path, "status": status})
        self.reply({}, status)

    def create_archive(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        admin = 'Token="fixture-admin"' in self.headers.get("Authorization", "")
        valid = (self.headers.get("Content-Type") == "application/json" and isinstance(body, dict)
                 and body.keys() == {"Database", "Metadata", "Subtitles", "Trickplay"}
                 and all(isinstance(value, bool) for value in body.values()) and body["Database"])
        with self.lock:
            profile = "admin" if admin else "unauthorized"
            if not admin:
                status = 403
            elif not valid:
                status = 422
            elif self.fail_create.is_set():
                self.fail_create.clear()
                status = 503
            else:
                status = 200
            self.attempts.append({"profile": profile, "options": body, "status": status})
            archive = {"Path": CREATED_PATH, "DateCreated": "2026-12-01T10:00:00Z", "Options": body}
            hold = status == 200 and self.hold_create.is_set()
            if hold:
                self.hold_create.clear()
        if hold:
            time.sleep(28)
        if status == 200:
            with self.lock:
                self.created_archives.append(archive)
        self.reply(archive if status == 200 else {}, status)

    def do_GET(self):
        url = urlsplit(self.path)
        if url.path.startswith("/backup-fixture/"):
            self.control(url.path.rsplit("/", 1)[-1])
            return
        if url.path == "/System/Info/Public":
            if self.restore_enabled and self.restore_accepted.is_set():
                if url.query or self.headers.get("Authorization") or self.headers.get("X-Emby-Token"):
                    with self.lock:
                        self.writes.append("Unexpected credential or query on public restore status")
                    self.reply({}, 422)
                elif self.restore_ready.is_set():
                    with self.lock:
                        self.restore_probes.append(200)
                    self.reply({"ServerName": "Backup Inventory Fixture", "Version": "12.2.0"})
                else:
                    with self.lock:
                        self.restore_probes.append(503)
                    self.reply({}, 503)
            else:
                self.reply({"ServerName": "Backup Inventory Fixture", "Version": "12.2.0"})
            return
        auth = self.headers.get("Authorization", "")
        profile = next((p for p in PROFILES if f'Token="fixture-{p}"' in auth), None)
        if profile is None:
            self.reply({}, 401)
            return
        display_name, administrator = PROFILES[profile]
        if url.path == "/Users/Me":
            self.reply({"Id": profile, "Name": display_name,
                        "Policy": {"IsAdministrator": administrator, "IsDisabled": False}})
        elif url.path.startswith("/Backup"):
            self.backups(url.path, parse_qs(url.query, keep_blank_values=True), profile, administrator)
        elif url.path == "/System/Info":
            self.reply({"ServerName": "Backup Inventory Fixture", "Version": "12.2.0"})
        elif url.path == "/Items/Counts":
            self.reply(COUNTS)
        elif url.path == "/ScheduledTasks" and self.create_enabled:
            if not administrator:
                self.reply({}, 403)
            elif parse_qs(url.query) != {"isHidden": ["false"]}:
                self.reply({}, 422)
            elif self.tasks_running.is_set():
                self.reply([{"Id": "scan", "Name": "Scan Media Library", "State": "Running"},
                            {"Id": "cache", "Name": "Clean Cache Directory", "State": "Idle"}])
            else:
                self.reply([])
        elif url.path in ("/Users", "/Library/VirtualFolders", "/Sessions", "/ScheduledTasks"):
            self.reply([])
        elif url.path.startswith((f"/Users/{profile}/Items", f"/Users/{profile}/Views",
                                  "/UserItems/Resume", "/Shows")):
            self.reply({"Items": [], "TotalRecordCount": 0})
        else:
            self.reply({}, 404)

    def backups(self, route, query, profile, administrator):
        with self.lock:
            self.reads.append({"profile": profile, "path": route, "query": query})
        if not administrator:
            self.reply({}, 403)
        elif route == "/Backup" and not query:
            if self.list_disabled.is_set():
                self.reply({}, 404)
            else:
                with self.lock:
                    archives = ARCHIVES + self.created_archives
                self.reply(archives)
        elif route == "/Backup/Manifest" and query == {"path": [CURRENT_PATH]}:
            self.serve_manifest()
        elif route == "/Backup/Manifest" and query == {"path": [OLDER_PATH]}:
            self.reply({}, 204)
        elif route == "/Backup/Manifest" and query == {"path": [UNDATED_PATH]}:
            self.reply({}, 404)
        else:
            self.reply({}, 422)

    def serve_manifest(self):
        payload = {"Contents": ["moonfin-fixture-database"], "Options": {"Database": True}}
        if not self.hold_manifest.is_set():
            self.reply(payload)
            return
        body = json.dumps(payload).encode()
        padding = 32
        self.manifest_held.set()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body) + padding))
        self.end_headers()
        try:
            while padding and not self.manifest_released.wait(timeout=3):
                self.wfile.write(b" ")
                self.wfile.flush()
                padding -= 1
            self.wfile.write(b" " * padding + body)
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            self.manifest_finished.set()

    def control(self, operation):
        if operation == "state":
            with self.lock:
                self.reply({"reads": self.reads, "writes": self.writes, "held": self.manifest_held.is_set(),
                            "finished": self.manifest_finished.is_set(), "attempts": self.attempts,
                            "restoreAttempts": self.restore_attempts, "restoreProbes": self.restore_probes})
            return
        if self.restore_enabled:
            restore_controls = {"missing-restore": self.restore_missing, "restore-ready": self.restore_ready}
            if operation in restore_controls:
                restore_controls[operation].set()
                self.reply({})
                return
        if self.create_enabled:
            if operation == "idle-tasks":
                self.tasks_running.clear()
                self.reply({})
                return
            creation_controls = {"running-tasks": self.tasks_running, "fail-create": self.fail_create,
                                 "hold-create": self.hold_create}
            if operation in creation_controls:
                creation_controls[operation].set()
                self.reply({})
                return
        controls = {"disable-list": self.list_disabled, "hold-manifest": self.hold_manifest,
                    "release-manifest": self.manifest_released}
        if operation in controls:
            controls[operation].set()
            self.reply({})
        else:
            self.reply({}, 404)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--create", action="store_true", help="Allow creation of synthetic archive receipts")
    parser.add_argument("--restore", action="store_true", help="Simulate restore acceptance and the server returning")
    options = parser.parse_args()
    Fixture.create_enabled = options.create
    Fixture.restore_enabled = options.restore
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        print(f"MOONFIN_ADMIN_BACKUPS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
