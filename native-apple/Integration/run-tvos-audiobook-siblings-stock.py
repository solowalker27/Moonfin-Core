#!/usr/bin/env python3
"""Real Jellyfin Books, normal viewers, and redacted playback observations."""
import argparse
from contextlib import ExitStack
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import importlib.util
import json
from pathlib import Path
import secrets
import signal
import tempfile
from threading import Event, Lock
import time
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import Request, urlopen
from uuid import uuid4


SPEC = importlib.util.spec_from_file_location("live_jellyfin", Path(__file__).with_name("run-live-jellyfin.py"))
live = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(live)

SELECTED = "Larkspur Part Two"
NEXT = "Larkspur Zulu Part Three"
LAST = "Larkspur Alpha Part Four"
TRACKS = [
    ("Books/Larkspur Book", "Larkspur Part One", "Larkspur Book", 1, 1),
    ("Books/Larkspur Book", SELECTED, "Larkspur Book", 1, 2),
    ("Books/Larkspur Book", NEXT, "Larkspur Book", 1, 3),
    ("Books/Larkspur Book", LAST, "Larkspur Book", 2, 1),
    ("Books/Larkspur Book", "Different Album Decoy", "Different Album", 1, 4),
    ("Books/Elsewhere Book", "Elsewhere Part One", "Elsewhere Book", 1, 1),
    ("Private Books/Restricted Book", "Restricted Part One", "Restricted Book", 1, 1),
]


def make_media(root, inline_chapters=False):
    chapter_metadata = root.parent / "chapter-metadata.txt"
    chapter_sections = ([(0, 12000, "Opening File"), (12000, 26000, "The Chosen Chapter"),
                 (26000, 75000, "The Final Chapter")] if inline_chapters else
                [(0, 1250, "Opening File"), (1250, 7500, "The Chosen Chapter")])
    chapter_metadata.write_text(";FFMETADATA1\n" + "".join(
        f"[CHAPTER]\nTIMEBASE=1/1000\nSTART={start}\nEND={end}\ntitle={title}\n"
        for start, end, title in chapter_sections
    ))
    for folder, title, album, disc, track in TRACKS:
        directory = root / folder
        directory.mkdir(parents=True, exist_ok=True)
        duration = 75 if inline_chapters and title == SELECTED else 7.5
        audio = ["-f", "lavfi", "-i", f"sine=frequency={240 + track * 45}:duration={duration}"]
        chapters = ["-i", str(chapter_metadata), "-map", "0:a", "-map_chapters", "1"] if title == SELECTED else []
        live.run("ffmpeg", "-hide_banner", "-loglevel", "error", *audio, *chapters,
                 "-metadata", f"title={title}", "-metadata", f"album={album}", "-metadata", "artist=Fixture Author",
                 "-metadata", f"disc={disc}", "-metadata", f"track={track}", "-c:a", "aac", "-b:a", "96k",
                 "-movflags", "+faststart", "-f", "mp4", str(directory / (title + ".m4b")))
    episode = root / "Shows/Fixture Series/Season 01/Fixture Series S01E01.mp4"
    episode.parent.mkdir(parents=True)
    live.run("ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
             "testsrc2=duration=4:size=320x180:rate=24", "-f", "lavfi", "-i", "sine=frequency=500:duration=4",
             "-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "fast", "-c:a", "aac", str(episode))


def seed(upstream, inline_chapters=False):
    admin = live.Jellyfin(upstream)
    for _ in range(45):
        try:
            admin.request("/Startup/Configuration")
            version = admin.request("/System/Info/Public")["Version"]
            break
        except (OSError, RuntimeError):
            time.sleep(1)
    else:
        raise RuntimeError("The disposable Jellyfin server did not start")
    name = "fixture-bootstrap"
    password = secrets.token_urlsafe(20)
    admin.request("/Startup/Configuration", "POST", {
        "UICulture": "en-US", "MetadataCountryCode": "US", "PreferredMetadataLanguage": "en"
    })
    admin.request("/Startup/FirstUser")
    admin.request("/Startup/User", "POST", {"Name": name, "Password": password})
    admin.request("/Startup/RemoteAccess", "POST", {"EnableRemoteAccess": True, "EnableAutomaticPortMapping": False})
    admin.request("/Startup/Complete", "POST")
    login = admin.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
    admin.authorization += f', Token="{login["AccessToken"]}"'
    admin_id = login["User"]["Id"]
    admin.add_library("Fixture Books", "books", "/media/Books")
    admin.add_library("Restricted Books", "books", "/media/Private Books")
    admin.add_library("Fixture Shows", "tvshows", "/media/Shows")
    admin.request("/Library/Refresh", "POST")
    library_fields = admin.request(f"/Users/{admin_id}/Views")["Items"]
    library_ids = {library["Name"]: library["Id"] for library in library_fields}
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "AudioBook,Episode", "Fields": "ParentId,Chapters,MediaSources"})
    for _ in range(50):
        entries = admin.request(f"/Users/{admin_id}/Items?{query}")["Items"]
        by_title = {entry["Name"]: entry for entry in entries}
        episode = next((entry for entry in entries if entry["Type"] == "Episode"), None)
        if episode and all(title in by_title for _, title, _, _, _ in TRACKS):
            break
        time.sleep(1)
    else:
        raise RuntimeError("The actual Jellyfin fixtures did not appear in the library")

    profiles = {}
    for key, name, libraries in (("selected", "fixture-audiobook-viewer", ["Fixture Books", "Fixture Shows"]),
                                 ("other", "fixture-other-viewer", ["Restricted Books"])):
        password = secrets.token_urlsafe(20)
        user = admin.request("/Users/New", "POST", {"Name": name, "Password": password})
        policy = user["Policy"]
        policy["EnableAllFolders"] = False
        policy["EnabledFolders"] = [library_ids[library] for library in libraries]
        admin.request(f'/Users/{user["Id"]}/Policy', "POST", policy)
        viewer = live.Jellyfin(upstream)
        login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
        assert login["User"]["Policy"]["IsAdministrator"] is False
        profile = {"userID": login["User"]["Id"], "name": login["User"]["Name"], "token": login["AccessToken"]}
        viewer.authorization += f', Token="{profile["token"]}"'
        profiles[key] = profile
        folders = viewer.request(f'/Users/{profile["userID"]}/Views')["Items"]
        assert {folder["Name"] for folder in folders} == set(libraries)
        allowed_title = SELECTED if key == "selected" else "Restricted Part One"
        denied_title = "Restricted Part One" if key == "selected" else SELECTED
        allowed_id = by_title[allowed_title]["Id"]
        denied_id = by_title[denied_title]["Id"]
        assert viewer.request(f'/Users/{profile["userID"]}/Items/{allowed_id}')["Id"] == allowed_id
        try:
            viewer.request(f'/Users/{profile["userID"]}/Items/{denied_id}')
        except RuntimeError as denied:
            if not str(denied).endswith(("HTTP 403", "HTTP 404")):
                raise
        else:
            raise RuntimeError("A disposable viewer could read the wrong book library")

    selected, following, last = (by_title[title] for title in (SELECTED, NEXT, LAST))
    assert all(entry["Type"] == "AudioBook" and entry["MediaType"] == "Audio" and not entry["IsFolder"]
               for entry in (selected, following, last))
    assert selected["ParentId"] == following["ParentId"] == last["ParentId"]
    assert by_title["Elsewhere Part One"]["ParentId"] != selected["ParentId"]
    chapter_ticks = [chapter["StartPositionTicks"] for chapter in selected.get("Chapters", [])]
    if inline_chapters:
        assert chapter_ticks == [0, 120_000_000, 260_000_000]
    else:
        assert 12_500_000 in chapter_ticks
    evidence = {"version": version, "parent": selected["ParentId"], "ordered": [entry["Id"] for entry in (selected, following, last)],
                "prior": by_title["Larkspur Part One"]["Id"], "otherAlbum": by_title["Different Album Decoy"]["Id"],
                "otherBook": by_title["Elsewhere Part One"]["Id"], "restricted": by_title["Restricted Part One"]["Id"],
                "episode": episode["Id"], "viewer": profiles["selected"]["userID"], "chapterTicks": chapter_ticks[1],
                "chapterStarts": chapter_ticks}
    return profiles, evidence


class Observer(BaseHTTPRequestHandler):
    def log_message(self, *_):
        return

    def respond(self, status, body, headers=None):
        self.send_response(status)
        if headers:
            for name in ("Content-Type", "Content-Range", "Accept-Ranges", "ETag", "Last-Modified"):
                if name in headers:
                    self.send_header(name, headers[name])
        else:
            self.send_header("Content-Type", "application/json")
        length = headers.get("Content-Length", str(len(body))) if self.command == "HEAD" and headers else str(len(body))
        self.send_header("Content-Length", length)
        self.end_headers()
        if body and self.command != "HEAD":
            try:
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def handle_request(self):
        target = urlsplit(self.path)
        route = target.path
        stop_gate = getattr(self.server, "inline_stop_gate", None)
        if (self.command == "POST" and route == "/fixture/release-inline-stop"
                and stop_gate is not None and self.headers.get("X-Moonfin-Fixture") == "release-inline-stop"):
            stop_gate.set()
            return self.respond(200, b"{}")
        if self.command == "GET" and route in ("/fixture/profiles", "/fixture/state"):
            with self.server.lock:
                value = self.server.profiles if route.endswith("profiles") else self.server.receipt
                payload = json.dumps(value).encode()
            return self.respond(200, payload)
        if route.startswith("/fixture/") or not self.path.startswith("/") or self.path.startswith("//"):
            return self.respond(404, b"{}")
        query = parse_qs(target.query)
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        scopes = self.server.profiles
        header = self.headers.get("Authorization", "")
        viewer = next((profile["userID"] for profile in scopes.values()
                       if f'Token="{profile["token"]}"' in header or query.get("api_key") == [profile["token"]]), None)
        if route.endswith("/Items") and "ParentId" in query and query.get("SortBy") == ["ParentIndexNumber,IndexNumber,SortName"]:
            with self.server.lock:
                self.server.receipt["lookups"].append({"viewer": viewer, "parent": query["ParentId"][0],
                                                       "types": query.get("IncludeItemTypes", [""])[0]})
        event = {"/Sessions/Playing": "start", "/Sessions/Playing/Stopped": "stop"}.get(route)
        if route == "/Sessions/Playing/Progress" and getattr(self.server, "records_progress", False):
            event = "progress"
        event_body = json.loads(body) if event else None
        if event == "stop":
            with self.server.lock:
                self.server.receipt["transport"].append({"event": "stopRequested", "item": event_body["ItemId"],
                                                         "session": event_body.get("PlaySessionId"), "viewer": viewer,
                                                         "position": event_body.get("PositionTicks")})
        if event == "stop" and self.server.reject_stop and event_body["ItemId"] == self.server.receipt["book"]["ordered"][0]:
            with self.server.lock:
                self.server.receipt["transport"].append({"event": "stopRejected", "item": event_body["ItemId"],
                                                         "session": event_body.get("PlaySessionId"), "viewer": viewer})
            return self.respond(503, b"{}")
        if event == "stop" and stop_gate is not None and event_body["ItemId"] == self.server.receipt["book"]["ordered"][0]:
            if not stop_gate.wait(timeout=15):
                return self.respond(504, b"{}")

        if route.startswith("/Items/") and route.endswith("/PlaybackInfo"):
            with self.server.lock:
                self.server.receipt["transport"].append({"event": "negotiate", "item": route.split("/")[2],
                                                         "viewer": viewer})
        headers = {key: self.headers[key] for key in ("Authorization", "Content-Type", "User-Agent", "Range") if key in self.headers}
        request = Request(self.server.upstream + self.path, data=body or None, headers=headers, method=self.command)
        try:
            with urlopen(request, timeout=15) as response:
                status, reply_headers, payload = response.status, response.headers, response.read()
        except HTTPError as error:
            status, reply_headers, payload = error.code, error.headers, error.read()
        except OSError:
            return self.respond(502, b"{}")
        path = route.split("/")
        if (self.command == "GET" and getattr(self.server, "records_lyrics", False)
                and len(path) == 4 and path[1] == "Audio" and path[3] == "Lyrics"):
            with self.server.lock:
                self.server.receipt["lyricLookups"].append({"item": path[2], "viewer": viewer, "status": status})
        if event:
            if event == "stop":
                time.sleep(0.45)
            with self.server.lock:
                self.server.receipt["transport"].append({"event": event, "item": event_body["ItemId"],
                                                         "session": event_body.get("PlaySessionId"),
                                                         "source": event_body.get("MediaSourceId"), "viewer": viewer,
                                                         "position": event_body["PositionTicks"], "status": status,
                                                         "paused": event_body.get("IsPaused")})
        return self.respond(status, payload, reply_headers)

    do_GET = handle_request
    do_POST = handle_request
    do_HEAD = handle_request


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", default="ghcr.io/jellyfin/jellyfin:12.4")
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--reject-stop", action="store_true")
    parser.add_argument("--inline-chapters", action="store_true")
    parser.add_argument("--hold-inline-stop", action="store_true")
    args = parser.parse_args()
    if args.hold_inline_stop and (not args.inline_chapters or args.reject_stop):
        parser.error("--hold-inline-stop requires --inline-chapters without --reject-stop")
    name = f"moonfin-audiobook-siblings-{uuid4().hex[:10]}"
    with tempfile.TemporaryDirectory(prefix="moonfin-book-stock-") as directory, ExitStack() as cleanup:
        media = Path(directory) / "media"
        make_media(media, args.inline_chapters)
        live.run("docker", "run", "--rm", "--pull", "never", "-d", "--name", name, "-p", "127.0.0.1::8096",
                 "-v", f"{media}:/media:ro", args.image, capture=True)
        cleanup.callback(live.run, "docker", "stop", name, capture=True)
        published = live.run("docker", "port", name, "8096/tcp", capture=True).strip()
        assert published.startswith("127.0.0.1:")
        upstream = "http://" + published
        profiles, book = seed(upstream, args.inline_chapters)
        with ThreadingHTTPServer(("127.0.0.1", args.port), Observer) as observer:
            observer.upstream = upstream
            observer.profiles = profiles
            observer.reject_stop = args.reject_stop
            observer.inline_stop_gate = Event() if args.hold_inline_stop else None
            observer.records_progress = args.inline_chapters
            observer.lock = Lock()
            observer.receipt = {"book": book, "lookups": [], "transport": []}
            print(f"http://127.0.0.1:{observer.server_port}", flush=True)
            print(f"Disposable stock Jellyfin {book['version']} in {name}", flush=True)
            observer.serve_forever()


if __name__ == "__main__":
    def stop(*_):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, stop)
    try:
        main()
    except KeyboardInterrupt:
        pass
