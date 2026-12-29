#!/usr/bin/env python3
"""Verify a playback-scoped named Chapters route on disposable stock Jellyfin."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import re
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
LIBRARY = "Named Chapters Stock Library"
TITLE = "Named Chapters Stock Feature"
VIEWER = "Named Chapters Stock Viewer"
CHAPTERS = ((0, "Opening Signal"), (24, "The Relay Room"), (58, "Last Beacon"))
RUNTIME = 100
EDL = "0 4 0\n34 38 0\n"
SEED = DIAGNOSTICS["LIBRARY"]["TV_LIBRARY_CARD_PLAY_SEED"]
TEST = "MoonfinNativeTVUITests/PlaybackInformationUITests/testStockAppleTVNamedChaptersUseTheOriginalAuthorizedSourceClock"
EDITION_TEST = "MoonfinNativeTVTests/PlaybackInformationTests/testNamedChaptersRequireVerifiedEditionWithoutChangingNavigationFallback"


def create_media(root, neutral, artwork=False, direct_play=False):
    folder = root / "media" / f"{TITLE} (2025)"
    (folder / "edl").mkdir(parents=True)
    original = root / "synthetic.mkv"
    if neutral:
        # Retain the authored HLS source that reproduced the native old-cursor rollback.
        bands = ",".join(f"drawbox=c={color}:t=fill:enable='between(t,{start},{start + 3})'"
                         for (start, _), color in zip(CHAPTERS, ("gray", "lime", "blue")))
        extra_audio = ["-f", "lavfi", "-i", f"sine=frequency=880:duration={RUNTIME}",
                       "-map", "0:v:0", "-map", "1:a:0", "-map", "2:a:0",
                       "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=jpn"] if artwork else []
        subprocess.run([
            "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", f"color=c=gray:s=640x360:r=24:d={RUNTIME}",
            "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo",
            *extra_audio, "-vf", bands, "-shortest", "-pix_fmt", "yuv420p", "-c:v", "libx264",
            "-preset", "ultrafast", "-c:a", "aac", str(original),
        ], check=True)
    else:
        DIAGNOSTICS["write_movie"](original, "libx264", "640x360", duration=RUNTIME, color="navy")
    metadata = root / "chapters.ffmetadata"
    ends = [start for start, _ in CHAPTERS[1:]] + [RUNTIME]
    metadata.write_text(";FFMETADATA1\n" + "".join(
        f"[CHAPTER]\nTIMEBASE=1/1000\nSTART={start * 1000}\nEND={end * 1000}\ntitle={name}\n"
        for (start, name), end in zip(CHAPTERS, ends)
    ))
    extension = "mp4" if direct_play else "mkv"
    rendition = folder / f"{folder.name}.{extension}"
    subprocess.run([
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-i", str(original), "-i", str(metadata),
        "-map", "0:v:0", "-map", "0:a", "-map_chapters", "1", "-c", "copy", str(rendition),
    ], check=True)
    original.unlink()
    metadata.unlink()
    chapter_probe = json.loads(subprocess.check_output([
        "ffprobe", "-hide_banner", "-v", "error", "-show_chapters", "-of", "json", str(rendition)
    ]))["chapters"]
    assert [(float(row["start_time"]), row["tags"]["title"]) for row in chapter_probe] == list(CHAPTERS)
    rendition.with_suffix(".nfo").write_text(f"<movie><title>{TITLE}</title><year>2025</year></movie>\n")
    rendition.with_suffix(".en.srt").write_text("1\n00:00:06,000 --> 00:00:16,000\nAuthorized subtitle\n")
    (folder / "edl" / (folder.name + ".edl")).write_text(EDL)


def prepare(address, artwork, direct_play=False):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    assert admin.request("/System/Info/Public")["Version"].startswith("12.4")
    if artwork:
        query = urlencode({"name": LIBRARY, "collectionType": "movies", "refreshLibrary": "false"})
        admin.request("/Library/VirtualFolders?" + query, "POST", {
            "LibraryOptions": {
                "PathInfos": [{"Path": "/media"}], "EnableInternetProviders": False, "EnableRealtimeMonitor": False,
                "EnableChapterImageExtraction": True, "ExtractChapterImagesDuringLibraryScan": True,
            },
        })
    else:
        admin.add_library(LIBRARY, "movies", "/media")
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    client = DVR["Jellyfin"](address)
    login = client.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    assert not login["User"]["Policy"]["IsAdministrator"]
    owner = login["User"]["Id"]
    client.authorization += ', Token="' + login["AccessToken"] + '"'
    admin.request("/Library/Refresh", "POST")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "SearchTerm": TITLE,
                       "Fields": "Chapters,MediaSources"})
    names = None
    for _ in range(45):
        items = client.request(f"/Users/{owner}/Items?{query}")["Items"]
        if len(items) == 1:
            item = client.request(f"/Users/{owner}/Items/{items[0]['Id']}?Fields=Chapters,MediaSources")
            if len(item.get("MediaSources", [])) == 1:
                source = item["MediaSources"][0]
                names = [(chapter["StartPositionTicks"], chapter["Name"])
                         for chapter in source.get("Chapters") or item.get("Chapters") or []]
                tags = [chapter.get("ImageTag") for chapter in item.get("Chapters", [])]
                exact_names = names == [(start * 10_000_000, name) for start, name in CHAPTERS]
                if exact_names and (not artwork or len(tags) == 3 and all(tags)):
                    break
        sleep(1)
    else:
        raise RuntimeError(f"Authorized stock item did not index the exact named chapters: {names!r}.")
    if direct_play:
        assert source["Container"] in {"mp4", "mov"}
    else:
        assert source["Container"] == "mkv"
    assert any(track["Type"] == "Video" and track["Codec"] == "h264" for track in source["MediaStreams"])
    assert client.request(f"/Plugins/Edl/ByItem/{item['Id']}?mediaSourceId={source['Id']}").decode().splitlines() == EDL.splitlines()
    library, = [row["Id"] for row in client.request(f"/Users/{owner}/Views")["Items"] if row["Name"] == LIBRARY]
    if artwork:
        assert len([track for track in source["MediaStreams"] if track["Type"] == "Audio"]) == 2
        assert item["Id"].lower() == source["Id"].lower() and len(set(tags)) == 3
        for ordinal, tag in enumerate(tags):
            query = urlencode({"tag": tag, "maxWidth": 440})
            image = client.request(f"/Items/{item['Id']}/Images/Chapter/{ordinal}?{query}")
            assert image.startswith(b"\xff\xd8")
            rgb = subprocess.check_output([
                "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-i", "pipe:",
                "-vf", "scale=1:1", "-frames:v", "1", "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:",
            ], input=image)
            assert len(rgb) == 3
            if ordinal == 0:
                assert max(rgb) - min(rgb) < 8
            else:
                assert rgb[ordinal] > 140 and all(rgb[ordinal] > other + 65 for index, other in enumerate(rgb) if index != ordinal)
            print(f"Authorized stock chapter artwork {ordinal} has authored RGB {tuple(rgb)}.", flush=True)
    return {"owner": owner, "library": library, "item": item["Id"], "source": source["Id"], "chapterPreviews": artwork,
            "chapters": [{"startTicks": ticks, "name": name, "tag": tags[index] if artwork else None}
                         for index, (ticks, name) in enumerate(names)]}, password


class NamedChaptersRelay(DIAGNOSTICS["DiagnosticRelay"]):
    def observe_response(self, path, query, body, status):
        fields = path.split("/")
        if (self.command == "GET" and len(fields) == 6 and fields[1] == "Items" and fields[3:5] == ["Images", "Chapter"]
                and fields[5].isdigit() and "apikey" not in query and "api_key" not in query):
            # Existing Details cards use their own key in the query. Playback artwork uses the active viewer header.
            token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            with self.server.lock:
                self.server.receipt["artworkRequests"].append({
                    "item": fields[2], "index": int(fields[5]), "tag": query.get("tag"), "status": status,
                    "authorized": bool(token and token[1] in self.server.tokens),
                })
        return super().observe_response(path, query, body, status)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        path = urlsplit(self.path).path
        if status == 200 and path.endswith(".m3u8") and body.startswith(b"#EXTM3U"):
            genuine = all(name.encode() not in body for _, name in CHAPTERS)
            with self.server.lock:
                self.server.receipt["manifests"].append({
                    "media": b"#EXTINF" in body,
                    "hasOriginalChapterNames": not genuine,
                    "containsDateRanges": b"#EXT-X-DATERANGE" in body,
                })
        return super().reply(status, body, content_type, headers)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--plugin-build", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--neutral", action="store_true", help="Use the source that reproduces the old-cursor rollback.")
    parser.add_argument("--chapter-previews", action="store_true", help="Verify readable stock chapter artwork in the native content tab.")
    parser.add_argument("--playback-info-tab", choices=("shown", "hidden"),
                        help="Verify the optional native diagnostics tab beside the existing content tabs.")
    parser.add_argument("--direct-play", action="store_true", help="Verify canonical Direct Play chapter artwork without HLS.")
    parser.add_argument("--paused-only", action="store_true", help="Use the native paused-only clickpad policy.")
    parser.add_argument("--scrub-after-chapter", action="store_true", help="Select a different native seek after the chapter.")
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error("--result-bundle must be fresh")
    if args.direct_play and not args.chapter_previews:
        parser.error("--direct-play requires --chapter-previews")
    if args.direct_play and args.playback_info_tab == "hidden":
        parser.error("--direct-play exercises the visible Playback Info tab")
    if args.playback_info_tab and not args.chapter_previews:
        parser.error("--playback-info-tab requires --chapter-previews")
    with TemporaryDirectory(prefix="moonfin-stock-named-chapters-") as temp:
        root = Path(temp)
        create_media(root, args.neutral or args.chapter_previews, artwork=args.chapter_previews, direct_play=args.direct_play)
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
            stock, password = prepare(address, args.chapter_previews, direct_play=args.direct_play)
            stock.update(neutral=args.neutral, pausedOnly=args.paused_only, scrubAfterChapter=args.scrub_after_chapter,
                         directPlay=args.direct_play)
            if args.playback_info_tab:
                stock["playbackInfoTab"] = args.playback_info_tab
            print("Stock authorized source and exact named Chapters verified with real EDL.", flush=True)
            with ThreadingHTTPServer(("127.0.0.1", 0), NamedChaptersRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.viewer_id = stock["owner"]
                relay.fixture_item = stock["item"]
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.lock, relay.released = Lock(), Event()
                relay.receipt = {"events": [], "manifests": [], "artworkRequests": []}
                relay.tokens = set()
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
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED": stock["library"],
                    "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_STOCK_NAMED_CHAPTERS": json.dumps(stock),
                })
                try:
                    subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", "MoonfinNativeTV", "-destination", f"id={args.device}",
                        "-derivedDataPath", str(args.derived_data), "-resultBundlePath", str(args.result_bundle),
                        "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO", f"-only-testing:{SEED}", f"-only-testing:{EDITION_TEST}",
                        f"-only-testing:{TEST}",
                    ], env=env, check=True)
                    result = json.loads(subprocess.check_output([
                        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle),
                    ]))
                    assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (3, 0, 0)
                finally:
                    relay.shutdown()
                    thread.join()
                    print(json.dumps(relay.receipt, sort_keys=True), flush=True)
                    print(json.dumps({"stockHLSVideoProcessing": DIAGNOSTICS["video_processing"](root / "config")}), flush=True)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
