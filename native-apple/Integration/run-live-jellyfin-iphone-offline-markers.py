#!/usr/bin/env python3
"""Verify download-owned skip markers on real Jellyfin Originals with iPhone disconnected."""

import argparse
import hashlib
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
from runpy import run_path
import secrets
from tempfile import TemporaryDirectory
from threading import Lock, Thread
import time
from urllib.parse import parse_qs, urlsplit
from zipfile import ZipFile

NATIVE = Path(__file__).resolve().parents[1]
DOWNLOAD = run_path(str(NATIVE / "Integration/run-download-edition-fixture.py"))
MARKER = run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-intro.py"))
BOOT = run_path(str(NATIVE / "Integration/run-live-jellyfin-dvr.py"))["initialize_server"]
RUN = DOWNLOAD["run"]
SHOW = "Offline Marker Current"
VIEWER = "offline-marker-viewer"
TITLES = ["The Ruby Introduction", "The Purple Neighbor"]
SELECTOR = "MoonfinNativeUITests/OfflineDownloadEditionUITests/testStockDownloadedOriginalPreservesAuthorizedMarkersWhenOffline"
DURATION = 65


def author(root):
    show = root / SHOW
    season = show / "Season 01"
    season.mkdir(parents=True)
    (show / "tvshow.nfo").write_text(f"<tvshow><title>{SHOW}</title><year>2025</year></tvshow>\n")
    films = []
    for ordinal, title in enumerate(TITLES, start=1):
        stem = season / f"{SHOW} S01E{ordinal:02}"
        stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{title}</title><season>1</season><episode>{ordinal}</episode></episodedetails>\n")
        chapters = root.parent / f"chapters-{ordinal}.txt"
        marks = [("Intro", 0, 12), ("Story 1", 12, 22), ("Commercial", 22, 38), ("Story 2", 38, 54),
                 ("Credits", 54, DURATION)] if ordinal == 1 else [("Story", 0, DURATION)]
        MARKER["write_marker_chapters"](chapters, marks)
        video = (f"color=red:size=320x180:rate=24:duration={DURATION},"
                 "drawbox=c=blue:t=fill:enable='between(t,12,21.99)',"
                 "drawbox=c=yellow:t=fill:enable='between(t,22,37.99)',"
                 "drawbox=c=lime:t=fill:enable='gte(t,38)'") if ordinal == 1 else f"color=magenta:size=320x180:rate=24:duration={DURATION}"
        path = stem.with_suffix(".mp4")
        RUN("ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", video,
            "-f", "lavfi", "-i", f"sine=frequency={400 + ordinal * 85}:duration={DURATION}",
            "-f", "ffmetadata", "-i", str(chapters), "-map", "0:v", "-map", "1:a", "-map_chapters", "2",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-movflags", "+faststart", str(path))
        films.append(path)
    return films


def live_catalog(admin, viewer, owner, clips):
    admin.add_library("Offline Marker Series", "tvshows", "/media")
    admin.request("/Library/Refresh", "POST")
    for _ in range(55):
        items = viewer.request(f"/Users/{owner}/Items?Recursive=true&IncludeItemTypes=Episode&Fields=MediaSources,Chapters")["Items"]
        selected = {item["Name"]: item for item in items if item["Name"] in TITLES}
        if len(selected) == 2 and all(item.get("Chapters") for item in selected.values()):
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not produce the exact MP4 Episodes and authored Chapters.")
    data = []
    for title, clip in zip(TITLES, clips):
        item = selected[title]
        source, = item["MediaSources"]
        assert source["Id"] == item["Id"] and source["Container"] == "mp4"
        assert item["RunTimeTicks"] == DURATION * 10_000_000
        saved = viewer.request(f"/Items/{item['Id']}/Download")
        assert hashlib.sha256(saved).digest() == hashlib.sha256(clip.read_bytes()).digest()
        data.append(dict(id=item["Id"], title=title, source=source["Id"], runtime=item["RunTimeTicks"],
                         sha256=hashlib.sha256(saved).hexdigest()))

    task, = [entry for entry in admin.request("/ScheduledTasks") if entry["Name"] == "Media Segment Scan"]
    admin.request(f"/ScheduledTasks/Running/{task['Id']}", "POST")
    expected = {"Intro": (0, 120_000_000), "Commercial": (220_000_000, 380_000_000), "Outro": (540_000_000, 650_000_000)}
    first, sibling = data
    for _ in range(45):
        markers = viewer.request(f"/MediaSegments/{first['id']}")["Items"]
        if {m["Type"]: (m["StartTicks"], m["EndTicks"]) for m in markers} == expected:
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Chapter Segments did not publish the exact Intro, Commercial and Outro ranges.")
    assert all(m["ItemId"] == first["id"] for m in markers)
    assert viewer.request(f"/MediaSegments/{sibling['id']}")["Items"] == []
    return data, markers


class Relay(MARKER["CINEMA"]["Relay"]):
    def stop_hold_item(self):
        return None

    def event(self, request, details):
        parts = request.path.strip("/").split("/")
        query = parse_qs(request.query)
        fields = dict(authorized='Token="' in self.headers.get("Authorization", ""))
        if len(parts) == 2 and parts[0] == "MediaSegments":
            return dict(kind="segments", item=parts[1], **fields)
        if len(parts) == 3 and parts[0] == "Items" and parts[2] == "Download":
            return dict(kind="download", item=parts[1], source=query.get("MediaSourceId", [None])[0], **fields)
        return super().event(request, details)

    def dispatch(self):
        request = urlsplit(self.path)
        route = request.path
        if route in ("/fixture/offline-markers", "/fixture/offline-markers/disconnect"):
            if self.headers.get("X-Moonfin-Fixture-Key") != self.server.control_key:
                return self.status(404)
            if route.endswith("/disconnect") and self.command == "POST":
                with self.server.lock:
                    self.server.offline = True
                return self.status(204)
            return self.status(200, json.dumps(snapshot(self.server)).encode())
        if self.server.offline:
            event = self.event(request, {})
            if event is not None:
                with self.server.lock:
                    self.server.receipt["blockedPlayback"].append(event)
            return self.status(503)
        if route == "/MediaSegments/" + self.server.clips[1]["id"] and self.command == "GET":
            event = self.event(request, {})
            with self.server.lock:
                self.server.receipt["transport"].append({**event, "status": 200, "substituted": True})
            return self.status(200, json.dumps({"Items": self.server.markers}).encode())
        return super().dispatch()

def snapshot(relay):
    try:
        folder = DOWNLOAD["local_download_folder"](relay.device)
        records = json.loads((folder / "index.json").read_text())
    except (FileNotFoundError, json.JSONDecodeError):
        records = []
    own = {clip["id"]: clip for clip in relay.clips}
    local = []
    for record in records:
        item = record.get("itemID")
        if record.get("accountID") != relay.account or item not in own:
            continue
        file = folder / record["fileName"]
        exact = file.is_file() and hashlib.sha256(file.read_bytes()).hexdigest() == own[item]["sha256"]
        snapshot = record.get("jellyfinOfflineMarkers")
        local.append(dict(item=item, source=record.get("mediaSourceID"), runtime=record.get("runtimeTicks"),
                          exact=exact, bookmark=record.get("positionTicks"), hasMarkers=bool(snapshot and snapshot["segments"])))
    with relay.lock:
        return dict(offline=relay.offline, local=local, **json.loads(json.dumps(relay.receipt)))

def run_ui(options, admin, owner, password, clips, markers):
    with ThreadingHTTPServer(("127.0.0.1", 0), Relay) as relay:
        relay.stock_port = urlsplit(admin.address).port
        relay.lock = Lock()
        relay.clips, relay.markers = clips, markers
        relay.receipt = dict(transport=[], blockedPlayback=[], intros=[])
        relay.control_key = secrets.token_urlsafe(24)
        relay.offline = False
        relay.device = options.device
        address = f"http://127.0.0.1:{relay.server_port}"
        relay.account = f"jellyfin|{address}|{owner}"
        worker = Thread(target=relay.serve_forever, daemon=True)
        worker.start()
        environment = dict(os.environ, TEST_RUNNER_MOONFIN_EDITION_URL=address, TEST_RUNNER_MOONFIN_EDITION_USER=VIEWER,
                           TEST_RUNNER_MOONFIN_EDITION_PASSWORD=password, TEST_RUNNER_MOONFIN_OFFLINE_MARKERS_KEY=relay.control_key,
                           TEST_RUNNER_MOONFIN_OFFLINE_MARKER_ITEMS=json.dumps(clips))
        try:
            RUN("xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNative",
                "-destination", "id=" + options.device, "-derivedDataPath", str(options.derived_data.resolve()),
                "-resultBundlePath", str(options.result.resolve()), "-parallel-testing-enabled", "NO",
                "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", "-only-testing:" + SELECTOR,
                environment=environment)
            summary = json.loads(RUN("xcrun", "xcresulttool", "get", "test-results", "summary", "--path",
                                     str(options.result.resolve()), capture=True))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (1, 0, 0)
        finally:
            options.receipt.write_text(json.dumps(dict(stockClips=clips, stockMarkers=markers, **snapshot(relay)), indent=2) + "\n")
            relay.shutdown()
            worker.join()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--chapter-segments", required=True, type=Path)
    parser.add_argument("--probe", action="store_true")
    parser.add_argument("--device")
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result", type=Path)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if not args.probe and not all((args.device, args.derived_data, args.result)):
        parser.error("The signed workflow requires --device, --derived-data and --result.")
    assert hashlib.sha256(args.chapter_segments.read_bytes()).hexdigest() == MARKER["CHAPTER_SHA256"]
    with TemporaryDirectory(prefix="moonfin-stock-iphone-offline-markers-") as fixture:
        root = Path(fixture)
        config, cache, media = (root / name for name in ("config", "cache", "media"))
        cache.mkdir()
        plugin = config / "plugins" / "chapter-segments"
        plugin.mkdir(parents=True)
        with ZipFile(args.chapter_segments) as archive:
            for name in ("Jellyfin.Plugin.ChapterSegments.dll", "meta.json"):
                (plugin / name).write_bytes(archive.read(name))
        clips = author(media)
        container = RUN("docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
                        "--label", "org.moonfin.fixture=iphone-offline-markers",
                        "--mount", f"type=bind,source={config},target=/config",
                        "--mount", f"type=bind,source={cache},target=/cache",
                        "--mount", f"type=bind,source={media},target=/media,readonly",
                        "ghcr.io/jellyfin/jellyfin:12.4", capture=True)
        try:
            owned = os.environ.get("MOONFIN_TEST_STOCK_CONTAINER_IDS")
            if owned:
                with Path(owned).open("a") as handle:
                    handle.write(f"{container} {root}\n")
            admin = DOWNLOAD["Jellyfin"]("http://" + RUN("docker", "port", container, "8096/tcp", capture=True))
            BOOT(admin, secrets.token_urlsafe(18))
            viewer, owner, password = DOWNLOAD["ordinary_downloader"](admin, VIEWER)
            data, markers = live_catalog(admin, viewer, owner, clips)
            if args.probe:
                args.receipt.write_text(json.dumps(dict(version=viewer.request("/System/Info/Public")["Version"],
                                                        clips=data, markers=markers), indent=2) + "\n")
            else:
                run_ui(args, admin, owner, password, data, markers)
        finally:
            RUN("docker", "stop", container, capture=True)


if __name__ == "__main__":
    main()
