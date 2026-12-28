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
MUSIC = "Field Notes In C"
TRACKS = [
    ("Books/Larkspur Book", "Larkspur Part One", "Larkspur Book", 1, 1),
    ("Books/Larkspur Book", SELECTED, "Larkspur Book", 1, 2),
    ("Books/Larkspur Book", NEXT, "Larkspur Book", 1, 3),
    ("Books/Larkspur Book", LAST, "Larkspur Book", 2, 1),
    ("Books/Larkspur Book", "Different Album Decoy", "Different Album", 1, 4),
    ("Books/Elsewhere Book", "Elsewhere Part One", "Elsewhere Book", 1, 1),
    ("Private Books/Restricted Book", "Restricted Part One", "Restricted Book", 1, 1),
]


def make_media(root, tracks, inline_chapters=False, chapterless=False, short_final_chapter=False, elapsed_sleep=False):
    chapter_metadata = root.parent / "chapter-metadata.txt"
    book_duration = 420 if elapsed_sleep else 40 if short_final_chapter else 75
    chapter_sections = ([(0, 12000, "Opening File"), (12000, 26000, "The Chosen Chapter"),
                 (26000, book_duration * 1000, "The Final Chapter")] if inline_chapters else
                [(0, 1250, "Opening File"), (1250, 7500, "The Chosen Chapter")])
    chapter_metadata.write_text(";FFMETADATA1\n" + "".join(
        f"[CHAPTER]\nTIMEBASE=1/1000\nSTART={start}\nEND={end}\ntitle={title}\n"
        for start, end, title in chapter_sections
    ))
    for folder, title, album, disc, track in tracks:
        directory = root / folder
        directory.mkdir(parents=True, exist_ok=True)
        duration = book_duration if (inline_chapters and title == SELECTED) or (chapterless and title in (SELECTED, NEXT)) else 7.5
        audio = ["-f", "lavfi", "-i", f"sine=frequency={240 + track * 45}:duration={duration}"]
        chapters = (["-i", str(chapter_metadata), "-map", "0:a", "-map_chapters", "1"]
                    if title == SELECTED and not chapterless else [])
        live.run("ffmpeg", "-hide_banner", "-loglevel", "error", *audio, *chapters,
                 "-metadata", f"title={title}", "-metadata", f"album={album}", "-metadata", "artist=Fixture Author",
                 "-metadata", f"disc={disc}", "-metadata", f"track={track}", "-c:a", "aac", "-b:a", "96k",
                 "-movflags", "+faststart", "-f", "mp4", str(directory / (title + ".m4b")))
    if chapterless:
        music = root / "Music/Fixture Artist/Field Notes Album" / (MUSIC + ".m4a")
        music.parent.mkdir(parents=True, exist_ok=True)
        live.run("ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
                 "sine=frequency=440:duration=35", "-metadata", f"title={MUSIC}",
                 "-metadata", "album=Field Notes Album", "-metadata", "album_artist=Fixture Artist",
                 "-metadata", "artist=Fixture Artist", "-c:a", "aac", "-b:a", "96k", str(music))
    episode = root / "Shows/Fixture Series/Season 01/Fixture Series S01E01.mp4"
    episode.parent.mkdir(parents=True)
    live.run("ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
             "testsrc2=duration=4:size=320x180:rate=24", "-f", "lavfi", "-i", "sine=frequency=500:duration=4",
             "-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "fast", "-c:a", "aac", str(episode))


def seed(upstream, tracks, inline_chapters=False, lone_file=False, chapterless=False):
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
    if chapterless:
        admin.add_library("Fixture Music", "music", "/media/Music")
    admin.request("/Library/Refresh", "POST")
    library_fields = admin.request(f"/Users/{admin_id}/Views")["Items"]
    library_ids = {library["Name"]: library["Id"] for library in library_fields}
    types = "AudioBook,Episode,Audio" if chapterless else "AudioBook,Episode"
    query = urlencode({"Recursive": "true", "IncludeItemTypes": types, "Fields": "ParentId,Chapters,MediaSources"})
    for _ in range(50):
        entries = admin.request(f"/Users/{admin_id}/Items?{query}")["Items"]
        by_title = {entry["Name"]: entry for entry in entries}
        episode = next((entry for entry in entries if entry["Type"] == "Episode"), None)
        if episode and (not chapterless or MUSIC in by_title) and all(title in by_title for _, title, _, _, _ in tracks):
            break
        time.sleep(1)
    else:
        raise RuntimeError("The actual Jellyfin fixtures did not appear in the library")

    profiles = {}
    selected_libraries = ["Fixture Books", "Fixture Shows"] + (["Fixture Music"] if chapterless else [])
    for key, name, libraries in (("selected", "fixture-audiobook-viewer", selected_libraries),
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

    titles = (SELECTED,) if lone_file else (SELECTED, NEXT, LAST)
    ordered = [by_title[title] for title in titles]
    selected = ordered[0]
    parent_id = selected["ParentId"]
    assert all(entry["Type"] == "AudioBook" and entry["MediaType"] == "Audio" and not entry["IsFolder"]
               and entry["ParentId"] == parent_id for entry in ordered)
    assert by_title["Elsewhere Part One"]["ParentId"] != parent_id
    if lone_file or chapterless:
        account = profiles["selected"]
        client = live.Jellyfin(upstream)
        client.authorization += f', Token="{account["token"]}"'
        parent = client.request(f'/Users/{account["userID"]}/Items/{parent_id}')
        direct_children = urlencode({
            "ParentId": parent_id, "Recursive": "false", "IncludeItemTypes": "Audio,AudioBook",
            "SortBy": "ParentIndexNumber,IndexNumber,SortName", "SortOrder": "Ascending",
        })
        siblings = client.request(f'/Users/{account["userID"]}/Items?{direct_children}')
        expected_titles = ([SELECTED] if lone_file else
                           ["Larkspur Part One", SELECTED, NEXT, "Different Album Decoy", LAST])
        assert siblings["TotalRecordCount"] == len(expected_titles)
        assert [entry["Id"] for entry in siblings["Items"]] == [by_title[title]["Id"] for title in expected_titles]
    chapter_ticks = [chapter["StartPositionTicks"] for chapter in selected.get("Chapters", [])]
    if chapterless:
        assert chapter_ticks == []
        assert selected["RunTimeTicks"] == 750_000_000
        assert by_title[MUSIC]["Type"] == "Audio" and by_title[MUSIC]["MediaType"] == "Audio"
        assert client.request(f'/Users/{account["userID"]}/Items/{by_title[MUSIC]["Id"]}')["Id"] == by_title[MUSIC]["Id"]
    elif inline_chapters:
        assert chapter_ticks == [0, 120_000_000, 260_000_000]
    else:
        assert 12_500_000 in chapter_ticks
    evidence = {"version": version, "parent": parent_id, "ordered": [entry["Id"] for entry in ordered],
                "otherBook": by_title["Elsewhere Part One"]["Id"], "restricted": by_title["Restricted Part One"]["Id"],
                "episode": episode["Id"], "viewer": profiles["selected"]["userID"],
                "chapterStarts": chapter_ticks, "runtimeTicks": selected["RunTimeTicks"]}
    if chapterless:
        evidence["music"] = by_title[MUSIC]["Id"]
        evidence["authorizedSiblingCount"] = siblings["TotalRecordCount"]
    else:
        evidence["chapterTicks"] = chapter_ticks[1]
    if lone_file:
        evidence["parentType"] = parent["Type"]
        evidence["parentCollectionType"] = parent.get("CollectionType")
    else:
        evidence["prior"] = by_title["Larkspur Part One"]["Id"]
        evidence["otherAlbum"] = by_title["Different Album Decoy"]["Id"]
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
        sibling_gate = getattr(self.server, "sibling_gate", None)
        if (self.command == "POST" and route == "/fixture/release-siblings"
                and sibling_gate is not None and self.headers.get("X-Moonfin-Fixture") == "release-siblings"):
            sibling_gate.set()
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
        lookup = None
        if route.endswith("/Items") and "ParentId" in query and query.get("SortBy") == ["ParentIndexNumber,IndexNumber,SortName"]:
            lookup = {"viewer": viewer, "parent": query["ParentId"][0],
                      "types": query.get("IncludeItemTypes", [""])[0]}
            with self.server.lock:
                self.server.receipt["lookups"].append(lookup)
            book = self.server.receipt["book"]
            if sibling_gate is not None and lookup["parent"] == book["parent"] and viewer == book["viewer"]:
                if not sibling_gate.wait(timeout=20):
                    return self.respond(504, b"{}")
        event = {"/Sessions/Playing": "start", "/Sessions/Playing/Stopped": "stop"}.get(route)
        if route == "/Sessions/Playing/Progress" and getattr(self.server, "records_progress", False):
            event = "progress"
        event_body = json.loads(body) if event else None
        received_ns = time.monotonic_ns() if event else None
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
        if lookup is not None and status == 200:
            with self.server.lock:
                lookup["authorizedSiblingCount"] = json.loads(payload).get("TotalRecordCount")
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
                                                         "paused": event_body.get("IsPaused"), "receivedNS": received_ns})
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
    parser.add_argument("--lone-file", action="store_true")
    parser.add_argument("--chapterless", action="store_true", help="Seed one long audiobook with no chapters and ordinary music.")
    parser.add_argument("--chapterless-siblings", action="store_true", help="Seed chapterless files with authorized siblings.")
    parser.add_argument("--short-final-chapter", action="store_true", help="Use a 40-second chaptered audiobook for natural timer expiry.")
    parser.add_argument("--elapsed-sleep", action="store_true", help="Use a seven-minute source for the native five-minute sleep timer.")
    args = parser.parse_args()
    if args.short_final_chapter and not args.inline_chapters:
        parser.error("--short-final-chapter requires --inline-chapters")
    if args.elapsed_sleep and (not args.inline_chapters or args.short_final_chapter or args.lone_file):
        parser.error("--elapsed-sleep requires the ordinary multi-file --inline-chapters fixture")
    if args.chapterless_siblings and (args.chapterless or args.inline_chapters or args.lone_file):
        parser.error("--chapterless-siblings uses its own multi-file fixture mode")
    if args.chapterless and (args.inline_chapters or args.lone_file or args.hold_inline_stop or args.reject_stop):
        parser.error("--chapterless uses its own lone-file fixture mode and ordinary Stop handling")
    if args.lone_file and (not args.inline_chapters or args.hold_inline_stop or args.reject_stop):
        parser.error("--lone-file requires --inline-chapters and ordinary Stop handling")
    lone_file = args.lone_file or args.chapterless
    tracks = [track for track in TRACKS if not lone_file or track[0] != "Books/Larkspur Book" or track[1] == SELECTED]
    if lone_file:
        tracks.append(("Books/Elsewhere Book", "Elsewhere Part Two", "Elsewhere Book", 1, 2))
    if args.hold_inline_stop and (not (args.inline_chapters or args.chapterless_siblings) or args.reject_stop):
        parser.error("--hold-inline-stop requires a multi-file fixture without --reject-stop")
    chapterless = args.chapterless or args.chapterless_siblings
    name = f"moonfin-audiobook-siblings-{uuid4().hex[:10]}"
    with tempfile.TemporaryDirectory(prefix="moonfin-book-stock-") as directory, ExitStack() as cleanup:
        media = Path(directory) / "media"
        make_media(media, tracks, args.inline_chapters, chapterless, args.short_final_chapter, args.elapsed_sleep)
        live.run("docker", "run", "--rm", "--pull", "never", "-d", "--name", name, "-p", "127.0.0.1::8096",
                 "-v", f"{media}:/media:ro", args.image, capture=True)
        cleanup.callback(live.run, "docker", "stop", name, capture=True)
        published = live.run("docker", "port", name, "8096/tcp", capture=True).strip()
        assert published.startswith("127.0.0.1:")
        upstream = "http://" + published
        profiles, book = seed(upstream, tracks, args.inline_chapters, lone_file, chapterless)
        with ThreadingHTTPServer(("127.0.0.1", args.port), Observer) as observer:
            observer.upstream = upstream
            observer.profiles = profiles
            observer.reject_stop = args.reject_stop
            observer.inline_stop_gate = Event() if args.hold_inline_stop else None
            observer.sibling_gate = Event() if args.chapterless_siblings else None
            observer.records_progress = args.inline_chapters or chapterless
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
