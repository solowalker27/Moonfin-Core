#!/usr/bin/env python3
"""Verify explicit pre-play Subtitles Off with a native MP4 and an incompatible MP4."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import shutil
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
from time import sleep
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
DIAGNOSTICS = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-playback-info.py"))
DVR = DIAGNOSTICS["DVR"]
VIEWER = "Native Movie Subtitles Viewer"
LIBRARY = "Native Movie Subtitle Fixtures"
MOVIES = (
    {"title": "North Signal Test Feature", "codec": "h264", "encoder": "libx264", "start": 4},
    {"title": "West Signal Test Feature", "codec": "mpeg4", "encoder": "mpeg4", "start": 9},
)
AVKIT = "MoonfinNativeTests/PlaybackInformationTests/testStockJellyfinIPhoneMovieOffClearsTheExactNativeLegibleGroup"
UI = "MoonfinNativeUITests/PlaybackInformationUITests/testStockJellyfinIPhoneMovieDetailsOffKeepsTheExactNativeSource"


class NativeMovieRelay(DIAGNOSTICS["DiagnosticRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        fields = urlsplit(self.path).path.strip("/").split("/")
        if status == 200 and self.command == "POST" and len(fields) == 3 and fields[0] == "Items" and fields[2] == "PlaybackInfo":
            info = json.loads(body)
            with self.server.lock:
                for event in reversed(self.server.receipt["events"]):
                    if event["event"] == "negotiate" and event["item"] == fields[1] and event["session"] is None:
                        event["session"] = info.get("PlaySessionId")
                        break
        super().reply(status, body, content_type, headers)


def write_movies(root):
    media = root / "media"
    for movie in MOVIES:
        folder = media / f"{movie['title']} (2025)"
        (folder / "edl").mkdir(parents=True)
        plain = root / "plain.mp4"
        captions = root / "embedded.srt"
        stem = folder.name
        captions.write_text("1\n00:00:03,000 --> 00:00:35,000\nAuthorized embedded movie caption\n")
        DIAGNOSTICS["write_movie"](plain, movie["encoder"], "640x360", duration=42, color="navy", dual_audio=True)
        subprocess.run([
            "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-i", str(plain), "-i", str(captions),
            "-map", "0", "-map", "1:0", "-c", "copy", "-c:s", "mov_text",
            "-metadata:s:s:0", "language=eng", "-metadata:s:s:0", "handler_name=Movie English",
            "-disposition:s:0", "default", "-movflags", "+faststart", str(folder / f"{stem}.mp4"),
        ], check=True)
        plain.unlink()
        captions.unlink()
        (folder / f"{stem}.nfo").write_text(f"<movie><title>{movie['title']}</title><year>2025</year></movie>\n")
        (folder / f"{stem}.de.srt").write_text("1\n00:00:03,000 --> 00:00:35,000\nExternal decoy cue\n")
        (folder / "edl" / f"{stem}.edl").write_text(f"0 {movie['start']} 0\n")


def prepare(address):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    assert admin.request("/System/Info/Public")["Version"].startswith("12.4")
    admin.add_library(LIBRARY, "movies", "/media")
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    user = login["User"]
    assert not user["Policy"]["IsAdministrator"]
    viewer.authorization += ', Token="' + login["AccessToken"] + '"'
    user_id = user["Id"]
    sleep(2)
    admin.request("/Library/Refresh", "POST")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "Fields": "MediaSources"})
    for _ in range(45):
        items = viewer.request(f"/Users/{user_id}/Items?{query}")["Items"]
        by_title = {row["Name"]: row for row in items if len(row.get("MediaSources", [])) == 1}
        if all(movie["title"] in by_title for movie in MOVIES):
            break
        sleep(1)
    else:
        raise RuntimeError("The ordinary viewer did not receive both stock Movies.")
    candidates = []
    for movie in MOVIES:
        item = by_title[movie["title"]]
        source, = item["MediaSources"]
        assert source["Id"].casefold() == item["Id"].casefold()
        assert source["Container"] == "mp4"
        assert any(track["Codec"] == movie["codec"] and track["Type"] == "Video" for track in source["MediaStreams"])
        assert any(track["Codec"] == "mov_text" and not track["IsExternal"] for track in source["MediaStreams"])
        assert any(track["Codec"] in {"srt", "subrip"} and track["IsExternal"] for track in source["MediaStreams"])
        assert viewer.request(f"/Plugins/Edl/ByItem/{item['Id']}?mediaSourceId={source['Id']}").decode().strip() == f"0 {movie['start']} 0"
        candidates.append(dict(title=movie["title"], item=item["Id"], source=source["Id"], startTicks=movie["start"] * 10_000_000))
    print("Verified canonical stock MP4 sources, actual embedded MOV_TEXT and external SRT, and distinct real EDLs.", flush=True)
    return user_id, password, candidates


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--plugin-build", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--fallback-only", action="store_true",
                        help="Check only the incompatible Movie’s exact server fallback.")
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("--result-bundle must be fresh")
    with TemporaryDirectory(prefix="moonfin-stock-movie-subtitles-off-") as temp:
        root = Path(temp)
        write_movies(root)
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        (root / "cache").mkdir()
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            viewer, password, candidates = prepare(address)
            with ThreadingHTTPServer(("127.0.0.1", 0), NativeMovieRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.viewer_id = viewer
                relay.fixture_item = candidates[1]["item"]
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.lock, relay.released = Lock(), Event()
                relay.receipt, relay.tokens = {"events": []}, set()
                relay.quality_stop = None
                relay.inline_scrub = None
                relay.inline_capture = None
                relay.recognizes_subtitle_reads = True
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                env = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": VIEWER,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_IPHONE_MOVIE_SUBTITLES_OFF": json.dumps(candidates),
                    "TEST_RUNNER_MOONFIN_IPHONE_MOVIE_SUBTITLES_OFF_FALLBACK": "1" if args.fallback_only else "",
                })
                tests = (UI,) if args.fallback_only else (AVKIT, UI)
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", "MoonfinNative", "-destination", f"id={args.device}",
                        "-derivedDataPath", str(args.derived_data), "-resultBundlePath", str(args.result_bundle),
                        "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", *(f"-only-testing:{test}" for test in tests),
                    ], env=env, check=True)
                    summary = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle),
                    ]))
                    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
                finally:
                    relay.shutdown()
                    thread.join()
                    print(json.dumps(relay.receipt, sort_keys=True), flush=True)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
