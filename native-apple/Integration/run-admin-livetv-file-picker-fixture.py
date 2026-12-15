#!/usr/bin/env python3
"""Serve an isolated Jellyfin filesystem and XMLTV editor on loopback."""

from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit
import json
import runpy


GUIDE = runpy.run_path(str(Path(__file__).with_name("run-admin-livetv-guide-fixture.py")))
ENV = "/Environment/"
FILES = "/srv/"


class GuideFileFixture(GUIDE["JellyfinGuide"]):
    browser_calls = []
    validation_calls = []
    browser_rejections = []

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/guide-file-fixture/state":
            with self.lock:
                return self.reply({"browse": self.browser_calls, "validations": self.validation_calls,
                                   "posts": self.guide_posts, "rejected": self.browser_rejections + self.guide_rejected,
                                   "otherWrites": self.writes})
        if target.path == "/guide-file-fixture/revoke":
            with self.lock:
                type(self).revoked = True
                return self.reply({})
        if not target.path.startswith(ENV):
            return super().do_GET()
        query = parse_qs(target.query)
        route = target.path.removeprefix(ENV)
        with self.lock:
            if not self.is_admin() or self.revoked:
                self.browser_rejections.append("Unauthorized filesystem request")
                return self.reply({}, 403)
            if route == "Drives" and not query:
                self.browser_calls.append("drives")
                return self.reply([{"Name": "Fixture Drive", "Path": "/", "Type": "Directory"}])
            if route == "ParentPath" and query == {"path": [FILES + "archive"]}:
                self.browser_calls.append("parent " + FILES + "archive")
                return self.reply(FILES.rstrip("/"))
            candidates = query.get("path", [])
            if route == "DirectoryContents" and len(candidates) == 1:
                path = candidates[0]
                if query == {"path": [path], "includeFiles": ["true"], "includeDirectories": ["true"]}:
                    entries = {
                        "/": [{"Name": "Guide Folder", "Path": "/srv", "Type": "Directory"}],
                        "/srv": [
                            {"Name": "Archive", "Path": FILES + "archive", "IsDirectory": True},
                            {"Name": "Updated XMLTV", "Path": FILES + "edited.xml", "Type": "File"},
                            {"Name": "Unavailable XMLTV", "Path": FILES + "missing.xml", "Type": "File"},
                            {"Name": "Remote URL", "Path": "https://source.invalid/remote.xml", "Type": "File"},
                            {"Name": "Unclassified", "Path": FILES + "unknown.xml", "Type": "Unknown"},
                        ],
                        FILES + "archive": [],
                    }
                    if path in entries:
                        self.browser_calls.append("directory " + path)
                        return self.reply(entries[path])
            self.browser_rejections.append("Unexpected exact filesystem browse query")
            return self.reply({}, 400)

    def do_POST(self):
        target = urlsplit(self.path)
        if target.path != ENV + "ValidatePath":
            return super().do_POST()
        with self.lock:
            if target.query or not self.is_admin() or self.revoked or self.headers.get_content_type() != "application/json":
                self.browser_rejections.append("Unauthorized file validation")
                return self.reply({}, 403)
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            chosen = body.get("Path")
            if chosen not in {FILES + "edited.xml", FILES + "missing.xml"} or body != {
                    "Path": chosen, "ValidateWritable": False, "IsFile": True} or body.get("IsFile") is not True or body.get("ValidateWritable") is not False:
                self.browser_rejections.append("Unexpected exact file validation payload")
                return self.reply({}, 400)
            self.validation_calls.append(chosen)
            if chosen == FILES + "missing.xml":
                return self.reply({}, 404)
            self.send_response(204)
            self.end_headers()


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), GuideFileFixture) as server:
        print(f"MOONFIN_ADMIN_GUIDE_FILE_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
