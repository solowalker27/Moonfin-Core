#!/usr/bin/env python3
"""Serve synthetic Jellyfin tuner inventory, scoped M3U upserts and tuner removal."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


BRANDING = runpy.run_path(str(Path(__file__).with_name("run-admin-branding-fixture.py")))
CONNECTIONS = "/LiveTv/TunerHosts"
ADVERTISED = "/LiveTv/TunerHosts/Types"
CONFIGURATION = "/System/Configuration/livetv"


class TunerFixture:
    tuner_reads = 0
    type_reads = 0
    tuner_posts = []
    tuner_deletes = []
    tuner_rejected = []
    hosts = [
        {"Id": "m3u-one", "Type": "m3u", "DeviceId": "fixed-device",
         "Url": "https://source.invalid/existing.m3u?token=fixture-reference",
         "FriendlyName": "Existing playlist", "TunerCount": 2, "FallbackMaxStreamingBitrate": 30_000_000,
         "AllowStreamSharing": True, "AllowHWTranscoding": True, "ReadAtNativeFramerate": False,
         "UnknownOptions": {"revision": 1, "items": ["keep", None]}},
        {"Id": "hd-two", "Type": "hdhomerun", "FriendlyName": "Network tuner", "Url": "http://tuner.invalid/"},
    ]

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/tuner-fixture/"):
            with self.lock:
                command = path.rsplit("/", 1)[-1]
                if command == "state":
                    return self.reply({"reads": self.tuner_reads, "types": self.type_reads, "posts": self.tuner_posts,
                                       "deletes": self.tuner_deletes, "hostIds": [host["Id"] for host in self.hosts],
                                       "rejected": self.tuner_rejected, "otherWrites": self.writes})
                if command == "concurrent":
                    self.hosts[0]["AllowStreamSharing"] = False
                    self.hosts[0]["UnknownOptions"]["revision"] = 2
                    return self.reply({})
                if command == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        if path not in {CONFIGURATION, ADVERTISED, CONNECTIONS}:
            return super().do_GET()
        with self.lock:
            if target.query or self.prefix or not self.is_admin() or self.revoked or path == CONNECTIONS:
                self.tuner_rejected.append("Unexpected tuner read")
                return self.reply({}, 403)
            if path == ADVERTISED:
                type(self).type_reads += 1
                return self.reply([{"Id": "m3u", "Name": "M3U Tuner"}, {"Id": "hdhomerun", "Name": "HDHomeRun"}])
            type(self).tuner_reads += 1
            return self.reply({"TunerHosts": self.hosts, "ListingProviders": [{"Id": "guide-kept"}]})

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != CONNECTIONS:
            return super().do_POST()
        with self.lock:
            if target.query or self.prefix or not self.is_admin() or self.revoked or self.headers.get_content_type() != "application/json":
                self.tuner_rejected.append("Unexpected tuner write")
                return self.reply({}, 403)
            proposed = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if proposed.get("Type") != "m3u":
                self.tuner_rejected.append("Unexpected tuner type")
                return self.reply({}, 400)
            if "Id" not in proposed:
                if proposed.get("Url") != "/srv/tv.m3u":
                    self.tuner_rejected.append("Unexpected synthetic M3U source")
                    return self.reply({}, 400)
                self.tuner_posts.append(deepcopy(proposed))
                created = {**proposed, "Id": "m3u-created", "DeviceId": "created-device"}
                self.hosts.append(created)
                return self.reply(created)
            if proposed.get("Id") != "m3u-one" or proposed.get("DeviceId") != "fixed-device":
                self.tuner_rejected.append("Unexpected saved tuner identity")
                return self.reply({}, 400)
            self.tuner_posts.append(deepcopy(proposed))
            self.hosts[0] = proposed
            return self.reply(proposed)


    def do_DELETE(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        with self.lock:
            if path != CONNECTIONS or self.prefix or not self.is_admin() or self.revoked:
                self.tuner_rejected.append("Unexpected tuner removal")
                return self.reply({}, 403)
            if parse_qs(target.query) != {"id": ["m3u-one"]} or self.headers.get("Content-Length") not in {None, "0"}:
                self.tuner_rejected.append("Unexpected exact tuner removal target")
                return self.reply({}, 400)
            if not any(host["Id"] == "m3u-one" for host in self.hosts):
                self.tuner_rejected.append("Duplicate tuner removal")
                return self.reply({}, 404)
            self.tuner_deletes.append("m3u-one")
            self.hosts[:] = [host for host in self.hosts if host["Id"] != "m3u-one"]
            self.send_response(204)
            self.end_headers()


class JellyfinTuners(TunerFixture, BRANDING["JellyfinBrandingFixture"]):
    pass


class EmbyTunerIsolation(TunerFixture, BRANDING["EmbyBrandingFixture"]):
    pass


class JellyfinTunerFiles(JellyfinTuners):
    file_reads = []
    validations = []
    file_rejections = []
    directory = "/srv/playlists"
    readable = directory + "/channel list.m3u"
    missing = directory + "/unavailable.m3u"

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/tuner-file-fixture/state":
            with self.lock:
                return self.reply({"browse": self.file_reads, "validations": self.validations,
                                   "posts": self.tuner_posts, "deletes": self.tuner_deletes,
                                   "rejected": self.file_rejections + self.tuner_rejected,
                                   "otherWrites": self.writes})
        if not target.path.startswith("/Environment/"):
            return super().do_GET()
        query = parse_qs(target.query)
        with self.lock:
            if not self.is_admin() or self.revoked:
                self.file_rejections.append("Unauthorized filesystem request")
                return self.reply({}, 403)
            if target.path == "/Environment/Drives" and not query:
                self.file_reads.append("drives")
                return self.reply([{"Name": "Fixture Drive", "Path": "/", "Type": "Directory"}])
            if target.path == "/Environment/DirectoryContents":
                for path, entries in {
                    "/": [{"Name": "Playlists", "Path": self.directory, "Type": "Directory"}],
                    self.directory: [
                        {"Name": "Local playlist", "Path": self.readable, "Type": "File"},
                        {"Name": "Unavailable playlist", "Path": self.missing, "Type": "File"},
                        {"Name": "Remote URL", "Path": "https://source.invalid/player.m3u", "Type": "File"},
                        {"Name": "Unclassified", "Path": self.directory + "/unknown.m3u", "Type": "Unknown"},
                    ],
                }.items():
                    if query == {"path": [path], "includeFiles": ["true"], "includeDirectories": ["true"]}:
                        self.file_reads.append(path)
                        return self.reply(entries)
            self.file_rejections.append("Unexpected filesystem browse")
            return self.reply({}, 400)

    def do_POST(self):
        target = urlsplit(self.path)
        if target.path != "/Environment/ValidatePath":
            return super().do_POST()
        with self.lock:
            if target.query or not self.is_admin() or self.revoked or self.headers.get_content_type() != "application/json":
                self.file_rejections.append("Unauthorized filesystem validation")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            path = body.get("Path")
            if path not in {self.readable, self.missing} or set(body) != {"Path", "IsFile", "ValidateWritable"} or body["IsFile"] is not True or body["ValidateWritable"] is not False:
                self.file_rejections.append("Unexpected exact read-only file validation")
                return self.reply({}, 400)
            self.validations.append(path)
            if path == self.missing:
                return self.reply({}, 404)
            self.send_response(204)
            self.end_headers()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--emby", action="store_true")
    mode.add_argument("--file-picker", action="store_true")
    args = parser.parse_args()
    fixture = EmbyTunerIsolation if args.emby else JellyfinTuners
    if args.file_picker:
        fixture = JellyfinTunerFiles
    with ThreadingHTTPServer(("127.0.0.1", 0), fixture) as server:
        print(f"MOONFIN_ADMIN_TUNER_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{fixture.prefix}", flush=True)
        server.serve_forever()
