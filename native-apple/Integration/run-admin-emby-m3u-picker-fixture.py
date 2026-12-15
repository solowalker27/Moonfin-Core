#!/usr/bin/env python3
"""Serve scoped Emby server file browsing and one synthetic authorized M3U save."""

from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


SAVES = runpy.run_path(str(Path(__file__).with_name("run-admin-emby-m3u-fixture.py")))
DRIVES = "/Environment/Drives"
DIRECTORY = "/Environment/DirectoryContents"
PARENT = "/Environment/ParentPath"
VALIDATE = "/Environment/ValidatePath"
FOLDER = "/fixture"
SUBFOLDER = "/fixture/staging + folder"
FILE = "/fixture/new.m3u"
MISSING_FILE = "/fixture/gone.m3u"


class EmbyM3UFilePicker(SAVES["EmbyM3UTuners"]):
    browse = []
    validations = []
    rejects = []

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/emby-m3u-picker-fixture/"):
            with self.lock:
                action = path.rsplit("/", 1)[-1]
                if action == "state":
                    return self.reply({"browses": self.browse, "validations": self.validations, "fileRejects": self.rejects,
                                       "posts": self.mutations, "unexpected": self.unexpected, "otherWrites": self.writes})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        if path not in {DRIVES, DIRECTORY, PARENT}:
            return super().do_GET()
        with self.lock:
            if not target.path.startswith(self.prefix + "/") or not self.is_admin() or self.revoked:
                self.unexpected.append("Unauthorized filesystem GET")
                return self.reply({}, 403)
            query = parse_qs(target.query)
            if path == DRIVES and not query:
                self.browse.append("drives")
                return self.reply([{"Name": "Fixture Drive", "Path": FOLDER, "Type": "Directory"},
                                   {"Name": "Remote Spoof", "Path": "https://untrusted.invalid/", "Type": "Directory"}])
            if path == DIRECTORY and query.get("Path") in ([FOLDER], [SUBFOLDER]):
                directory = query["Path"][0]
                if query == {"Path": [directory], "IncludeFiles": ["true"], "IncludeDirectories": ["true"]}:
                    self.browse.append("directory:" + directory)
                    if directory == SUBFOLDER:
                        return self.reply([{"Name": "Nested Playlist", "Path": SUBFOLDER + "/nested.m3u", "Type": "File"}])
                    return self.reply([{"Name": "Staging Folder", "Path": SUBFOLDER, "Type": "Directory"},
                                       {"Name": "Ready Playlist", "Path": FILE, "Type": "File"},
                                       {"Name": "Gone Playlist", "Path": MISSING_FILE, "Type": "File"},
                                       {"Name": "Conflicting Row", "Path": FOLDER + "/ambiguous.m3u",
                                        "Type": "File", "IsDirectory": True}])
            if path == PARENT and query == {"Path": [SUBFOLDER]}:
                self.browse.append("parent:" + SUBFOLDER)
                parent = FOLDER.encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(parent)))
                self.end_headers()
                self.wfile.write(parent)
                return
            self.unexpected.append(f"Unexpected filesystem GET {target.path}")
            return self.reply({}, 400)

    def do_POST(self):
        target = urlsplit(self.path)
        if target.path.removeprefix(self.prefix) != VALIDATE:
            return super().do_POST()
        with self.lock:
            if (target.path != self.prefix + VALIDATE or target.query or not self.is_admin() or self.revoked
                    or self.headers.get_content_type() != "application/json"):
                self.unexpected.append("Unexpected file validator scope")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            path = body.get("Path")
            if path not in {FILE, MISSING_FILE} or body != {"Path": path, "IsFile": True, "ValidateWriteable": False}:
                self.unexpected.append("Unexpected file validator flags")
                return self.reply({}, 400)
            self.validations.append(body)
            if path == MISSING_FILE:
                self.rejects.append(path)
                return self.reply({}, 404)
            self.send_response(204)
            self.end_headers()


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), EmbyM3UFilePicker) as server:
        print(f"MOONFIN_ADMIN_EMBY_M3U_PICKER_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{EmbyM3UFilePicker.prefix}", flush=True)
        server.serve_forever()
