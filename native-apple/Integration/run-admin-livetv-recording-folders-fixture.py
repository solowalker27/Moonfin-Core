#!/usr/bin/env python3
"""Serve isolated Jellyfin recording directories and exact validation phases."""

from copy import deepcopy
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit
import json
import runpy


DEFAULTS = runpy.run_path(str(Path(__file__).with_name("run-admin-livetv-recording-defaults-fixture.py")))
CONFIGURATION = "/System/Configuration/livetv"
ENVIRONMENT = "/Environment/"


class RecordingFolders(DEFAULTS["Jellyfin"]):
    browse = []
    validations = []
    folder_rejections = []
    initial = "/recordings"
    selected = initial + "/daily + archive"
    read_only = initial + "/read-only"
    file = initial + "/movie.mkv"
    concurrent_movie = "/movies/current"
    movie_choice = concurrent_movie + "/selected"
    values = {
        **deepcopy(DEFAULTS["RecordingDefaults"].values),
        "MovieRecordingPath": "/movies",
        "SeriesRecordingPath": "/series",
    }

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path.startswith("/recording-folders-fixture/"):
            with self.lock:
                action = target.path.rsplit("/", 1)[-1]
                if action == "state":
                    return self.reply({"reads": self.config_reads, "browse": self.browse, "validations": self.validations,
                                       "posts": self.config_posts, "rejected": self.folder_rejections + self.config_rejections,
                                       "otherWrites": self.writes})
                if action == "concurrent":
                    self.values["MovieRecordingPath"] = self.concurrent_movie
                    self.values["Future"]["revision"] = 2
                    self.values["GuideDays"] = 6
                    return self.reply({})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        if not target.path.startswith(ENVIRONMENT):
            return super().do_GET()
        query = parse_qs(target.query)
        with self.lock:
            if not self.is_admin() or self.revoked:
                self.folder_rejections.append("Unauthorized directory listing")
                return self.reply({}, 403)
            entries = {self.initial: [self.selected, self.read_only], self.concurrent_movie: [self.movie_choice],
                       self.selected: [], self.read_only: [], self.movie_choice: []}
            for path, folders in entries.items():
                if target.path == ENVIRONMENT + "DirectoryContents" and query == {
                    "path": [path], "includeFiles": ["false"], "includeDirectories": ["true"],
                }:
                    self.browse.append(path)
                    return self.reply([{"Name": folder.rsplit("/", 1)[-1], "Path": folder, "Type": "Directory"}
                                       for folder in folders])
            self.folder_rejections.append("Unexpected folder listing path")
            return self.reply({}, 400)

    def do_POST(self):
        target = urlsplit(self.path)
        if target.path not in {CONFIGURATION, ENVIRONMENT + "ValidatePath"}:
            return super().do_POST()
        with self.lock:
            if target.query or not self.is_admin() or self.revoked or self.headers.get_content_type() != "application/json":
                self.folder_rejections.append("Unauthorized recording-folder operation")
                return self.reply({}, 403)
            proposed = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if target.path == CONFIGURATION:
                if proposed != {**self.values, "RecordingPath": self.selected}:
                    self.folder_rejections.append("Save wrote unrelated recording settings")
                    return self.reply({}, 400)
                self.config_posts.append(deepcopy(proposed))
                self.values.update(proposed)
            else:
                path = proposed.get("Path")
                if path not in {self.selected, self.read_only, self.file, self.movie_choice}:
                    self.folder_rejections.append("Unexpected directory validation target")
                    return self.reply({}, 400)
                if (set(proposed) == {"Path", "IsFile", "ValidateWritable"}
                        and proposed["IsFile"] is False and proposed["ValidateWritable"] is False):
                    self.validations.append({"path": path, "phase": "directory"})
                    if path == self.file:
                        return self.reply({}, 404)
                elif set(proposed) == {"Path", "ValidateWritable"} and proposed["ValidateWritable"] is True:
                    if not self.validations or self.validations[-1] != {"path": path, "phase": "directory"} or path == self.file:
                        self.folder_rejections.append("Writable probe requires a verified directory")
                        return self.reply({}, 400)
                    self.validations.append({"path": path, "phase": "writable"})
                    if path == self.read_only:
                        return self.reply({}, 500)
                else:
                    self.folder_rejections.append("Expected separate directory and writable checks")
                    return self.reply({}, 400)
            self.send_response(204)
            self.end_headers()


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), RecordingFolders) as server:
        print(f"MOONFIN_ADMIN_RECORDING_FOLDERS_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
