#!/usr/bin/env python3
"""Verify separately downloaded embedded PGS on an exact stock Jellyfin Mobile MP4."""

import argparse
from contextlib import ExitStack
from hashlib import sha256
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
from struct import unpack_from
import subprocess
import tempfile
from threading import Lock, Thread
from urllib.parse import parse_qs, urlencode, urlsplit

HERE = Path(__file__).resolve().parent
EDITION = runpy.run_path(str(HERE / "run-download-edition-fixture.py"))
DVR = runpy.run_path(str(HERE / "run-live-jellyfin-dvr.py"))
BITMAP = runpy.run_path(str(HERE / "run-silo-bitmap-subtitle-fixture.py"))
BROWSE = runpy.run_path(str(HERE / "run-live-jellyfin-library-browse-search.py"))
WAIT = runpy.run_path(str(HERE / "run-live-jellyfin-iphone-syncplay-queue.py"))["wait_for"]
TEST = "MoonfinNativeUITests/OfflineDownloadEditionUITests/testStockMobileDownloadRendersTheExactEmbeddedPGSOffline"
SEED = "MoonfinNativeTests/LiveJellyfinPlaybackTests/testSeedStockMobileBitmapViewer"
TITLES = ("Mobile Island Original", "Mobile Harbor Original")
USER = "mobile-bitmap-viewer"
run = EDITION["run"]


def source_movie(root, title, first_at):
    folder = root / "media" / (title + " (2025)")
    folder.mkdir(parents=True)
    (folder / "movie.nfo").write_text(f"<movie><title>{title}</title><year>2025</year></movie>")
    subtitle = folder / "source.sup"
    text = folder / "source.srt"
    caption = f"Independent subtitle for {title}"
    BITMAP["write_bitmap"](subtitle, display_times=(first_at, first_at + 5), clear_time=first_at + 8)
    text.write_text(f"1\n00:00:03,000 --> 00:00:08,000\n{caption}\n")
    target = folder / (title + " (2025).mkv")
    run("ffmpeg", "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", "color=c=lime:s=960x540:r=25:d=5",
        "-f", "lavfi", "-i", "color=c=0x249a22:s=960x540:r=25:d=6",
        "-f", "lavfi", "-i", "color=c=blue:s=960x540:r=25:d=6",
        "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=17",
        "-itsoffset", str(first_at), "-f", "sup", "-i", str(subtitle), "-i", str(text),
        "-filter_complex", "[0:v][1:v][2:v]concat=n=3:v=1:a=0[outv]",
        "-map", "[outv]", "-map", "3:a", "-map", "4:s", "-map", "5:s",
        "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "aac", "-c:s", "copy",
        "-metadata:s:s:0", "language=jpn", "-metadata:s:s:1", "language=eng",
        "-disposition:s:0", "default+forced", "-disposition:s:1", "0", str(target))
    authored = subtitle.read_bytes()
    subtitle.unlink()
    text.unlink()
    return authored, caption


def cue_clock(data):
    offset = 0
    points = []
    while offset < len(data):
        marker, pts, _, kind, size = unpack_from(">2sIIBH", data, offset)
        assert marker == b"PG" and offset + size + 13 <= len(data)
        if kind == 0x16:
            points.append((pts / 90_000, data[offset + 23]))
        offset += size + 13
    return points


def stock(cleanup):
    root = Path(cleanup.enter_context(tempfile.TemporaryDirectory(prefix="moonfin-stock-mobile-pgs-")))
    authored = {title: source_movie(root, title, first_at) for title, first_at in zip(TITLES, (2.5, 3.25))}
    for folder in ("config", "cache"):
        (root / folder).mkdir()
    container = run("docker", "run", "--detach", "--rm", "--label", "org.moonfin.fixture=iphone-mobile-pgs",
                    "--publish", "127.0.0.1::8096", "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                    "--mount", f"type=bind,source={root / 'config'},target=/config",
                    "--mount", f"type=bind,source={root / 'cache'},target=/cache", "ghcr.io/jellyfin/jellyfin:12.4", capture=True)
    cleanup.callback(run, "docker", "stop", container, capture=True)
    if owned := os.environ.get("MOONFIN_TEST_STOCK_RESOURCES"):
        with Path(owned).open("a") as output:
            output.write(json.dumps({"container": container, "root": str(root)}) + "\n")
    address = "http://" + run("docker", "port", container, "8096/tcp", capture=True)
    admin = EDITION["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    admin.add_library("Mobile Caption Verification", "movies", "/media")
    viewer, user_id, password = EDITION["ordinary_downloader"](admin, USER)
    admin.request("/Library/Refresh", "POST")
    query = urlencode(dict(Recursive="true", IncludeItemTypes="Movie", Fields="MediaSources"))

    def fixture_movies():
        rows = {row["Name"]: row for row in viewer.request(f"/Users/{user_id}/Items?{query}")["Items"] if row["Name"] in TITLES}
        if not all(title in rows for title in TITLES):
            return None
        for row in rows.values():
            if not row.get("MediaSources"):
                return None
            codecs = {track["Codec"].lower() for track in row["MediaSources"][0]["MediaStreams"] if track.get("Codec")}
            if codecs.isdisjoint({"pgssub", "hdmv_pgs_subtitle"}) or codecs.isdisjoint({"subrip", "srt"}):
                return None
        return rows

    movies = WAIT(fixture_movies, "Stock did not index both exact embedded bitmap Movies.", timeout=50)
    assets = []
    for title in TITLES:
        album = movies[title]
        item = album["Id"]
        fresh = viewer.request(f"/Users/{user_id}/Items/{item}?Fields=MediaSources")
        source, = fresh["MediaSources"]
        assert source["Id"] == item and source["Container"] == "mkv"
        tracks = source["MediaStreams"]
        pgs, = [track for track in tracks if track["Codec"].lower() in {"pgssub", "hdmv_pgs_subtitle"} and not track["IsExternal"]]
        text, = [track for track in tracks if track["Codec"].lower() in {"subrip", "srt"} and not track["IsExternal"]]
        prefix = f"/Videos/{item}/{item}/Subtitles"
        pgs_route = f"{prefix}/{pgs['Index']}/0/Stream.pgssub"
        text_route = f"{prefix}/{text['Index']}/Stream.js"
        data = viewer.request(pgs_route)
        text_result = viewer.request(text_route)
        expected, title_text = authored[title]
        assert cue_clock(data) == cue_clock(expected)
        assert title_text in [cue["Text"] for cue in text_result["TrackEvents"]]
        assets.append(dict(item=item, title=title, source=source["Id"], bitmap=pgs["Index"], text=text["Index"],
                           caption=title_text, bitmapRoute=pgs_route, textRoute=text_route,
                           bitmapDigest=sha256(data).hexdigest(), cues=cue_clock(data)))
    assert assets[0]["bitmap"] == assets[1]["bitmap"] and assets[0]["bitmapDigest"] != assets[1]["bitmapDigest"]
    return address, user_id, password, admin.request("/System/Info/Public")["Version"], assets


def verify_movie(local):
    summary = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-show_streams", "-of", "json", str(local)]))
    video, = [row for row in summary["streams"] if row["codec_type"] == "video"]
    audio, = [row for row in summary["streams"] if row["codec_type"] == "audio"]
    assert not any(row["codec_type"] == "subtitle" for row in summary["streams"])
    assert (video["width"], video["height"], video["codec_name"], audio["codec_name"]) == (640, 360, "h264", "aac")
    start, duration = float(video["start_time"]), float(video["duration"])
    assert abs(start) <= 0.04 and abs(duration - 17.0) <= 0.08
    return dict(video=video["codec_name"], audio=audio["codec_name"], width=video["width"], height=video["height"],
                start=start, duration=duration, digest=sha256(local.read_bytes()).hexdigest())


class MobileRelay(BROWSE["LibraryRelay"]):
    def authorized(self):
        auth = re.search(r'\bToken="([^\"]+)"', self.headers.get("Authorization", ""))
        return auth is not None and auth[1] in self.server.tokens

    def local_records(self):
        server = self.server
        # The UI test can replace the hosted seed's app container on its first launch.
        try:
            folder = EDITION["local_download_folder"](server.device)
        except subprocess.CalledProcessError:
            return None, []
        index = folder / "index.json"
        if not index.is_file():
            return folder, []
        with index.open() as data:
            records = [row for row in json.load(data) if row.get("accountID") == server.owner and row.get("itemID") in server.assets]
        return folder, records

    def verify_local_files(self, folder, records):
        verified = []
        for record in records:
            asset = self.server.assets[record["itemID"]]
            assert record["mediaSourceID"] == asset["source"] and record["quality"] == "mobile360p"
            file = folder / record["fileName"]
            verify = verify_movie(file)
            subtitle_ids = {row["id"] for row in record.get("offlineCaptions", [])}
            assert asset["text"] in subtitle_ids
            text_file = file.with_name(file.name + f".caption-{asset['text']}.js")
            assert asset["caption"].encode() in text_file.read_bytes()
            if asset["item"] == self.server.good_item:
                assert subtitle_ids == {asset["bitmap"], asset["text"]}
                bitmap = next(row for row in record["offlineCaptions"] if row["id"] == asset["bitmap"])
                assert bitmap["extractedFromMediaSourceID"] == asset["source"]
                local_bitmap = file.with_name(file.name + f".caption-{asset['bitmap']}.pgssub")
                assert sha256(local_bitmap.read_bytes()).hexdigest() == asset["bitmapDigest"]
                verify["bitmapDigest"] = asset["bitmapDigest"]
            else:
                assert subtitle_ids == {asset["text"]}
                assert not file.with_name(file.name + f".caption-{asset['bitmap']}.pgssub").exists()
            verified.append(dict(item=asset["item"], source=asset["source"], captionIDs=sorted(subtitle_ids), **verify))
        return verified

    def exchange(self):
        route = urlsplit(self.path)
        server = self.server
        if route.path in {"/fixture/mobile-pgs-state", "/fixture/mobile-pgs-offline"}:
            action = route.path.rsplit("-", 1)[1]
            if (self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key
                    or self.command != ("GET" if action == "state" else "POST")):
                return self.reply(404)
            folder, local = self.local_records()
            saved = [dict(item=row.get("itemID"), source=row.get("mediaSourceID"),
                          captions=[caption["id"] for caption in row.get("offlineCaptions", [])]) for row in local]
            with server.lock:
                server.receipt["saved"] = saved
                if action == "offline":
                    assert folder is not None
                    server.receipt["verified"] = self.verify_local_files(folder, local)
                    assert len(server.receipt["verified"]) == 2
                    server.receipt["offline"] = True
                return self.reply(200, json.dumps(server.receipt).encode())
        if server.receipt["offline"]:
            bookmark_query = {"EnableUserData": ["true"], "EnableImages": ["false"]}
            authorized_bookmark = (self.command == "GET" and route.path in server.downloaded_bookmark_paths
                                   and parse_qs(route.query) == bookmark_query and self.authorized())
            with server.lock:
                observed = dict(method=self.command, endpoint=route.path, forwarded=False)
                server.receipt["offlineRequests"].append(observed)
                if authorized_bookmark:
                    server.receipt["blockedBookmarkReads"].append({**observed, "query": bookmark_query})
                    if route.path not in server.receipt["shellRefreshEndpoints"]:
                        server.receipt["shellRefreshEndpoints"].append(route.path)
            return self.reply(503)
        return super().exchange()

    def catalog_rejection(self, path, query):
        return None

    def request_rejection(self, path, query, body):
        fixture = self.server
        if self.command == "GET" and path == fixture.assets[fixture.bad_item]["bitmapRoute"] and self.authorized():
            with fixture.lock:
                fixture.receipt["captionReads"].append(dict(path=path, status=403, authorized=True))
            return 403
        return None

    def observe_response(self, path, query, body, status):
        fixture = self.server
        if path.endswith("/stream.mp4") and self.command == "GET":
            with fixture.lock:
                fixture.receipt["downloads"].append(dict(item=path.split("/")[2], source=query.get("mediasourceid"),
                    subtitles=query.get("subtitlestreamindex"), width=query.get("maxwidth"), status=status,
                    conversionSession=query.get("playsessionid"), authorized=self.authorized()))
        elif "/Subtitles/" in path and self.command == "GET":
            with fixture.lock:
                fixture.receipt["captionReads"].append(dict(path=path, status=status, authorized=self.authorized()))
        elif path.startswith("/Sessions/Playing"):
            with fixture.lock:
                fixture.receipt["onlinePlaybackReports"].append(path)

    do_GET = do_POST = do_HEAD = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    parser.add_argument("--xctestrun", type=Path, required=True)
    parser.add_argument("--result", type=Path, required=True)
    parser.add_argument("--seed-result", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    options = parser.parse_args()
    with ExitStack() as cleanup:
        address, viewer, password, version, assets = stock(cleanup)
        server = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), MobileRelay))
        endpoint = f"http://127.0.0.1:{server.server_port}"
        server.upstream = urlsplit(address)
        server.viewer_id, server.tokens, server.lock = viewer, set(), Lock()
        server.device, server.fixture_key = options.device, secrets.token_urlsafe(24)
        server.owner, server.assets = f"jellyfin|{endpoint}|{viewer}", {row["item"]: row for row in assets}
        server.good_item, server.bad_item = [row["item"] for row in assets]
        server.downloaded_bookmark_paths = {f"/Users/{viewer}/Items/{item}" for item in server.assets}
        shell_refresh_endpoints = [f"/Users/{viewer}/Items/Latest", f"/Users/{viewer}/Views", "/Users/Me",
                                   "/Shows/NextUp", "/UserItems/Resume"]
        server.receipt = dict(version=version, assets=assets, offline=False, offlineRequests=[], downloads=[], captionReads=[],
                              shellRefreshEndpoints=shell_refresh_endpoints, blockedBookmarkReads=[], onlinePlaybackReports=[], saved=[], verified=[])
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(server.shutdown)
        account_environment = dict(MOONFIN_EDITION_URL=endpoint, MOONFIN_EDITION_USER=USER,
                                   MOONFIN_EDITION_PASSWORD=password, MOONFIN_MOBILE_PGS_OWNER=viewer)
        environment = dict(os.environ, TEST_RUNNER_MOONFIN_EDITION_URL=endpoint,
                           TEST_RUNNER_MOONFIN_MOBILE_PGS_KEY=server.fixture_key,
                           TEST_RUNNER_MOONFIN_MOBILE_PGS_VIEWER=USER)
        try:
            EDITION["run_hosted_test"](options.device, options.xctestrun.resolve(), options.seed_result.resolve(),
                                       account_environment, SEED)
            run("xcodebuild", "test-without-building", "-xctestrun", str(options.xctestrun.resolve()),
                "-destination", f"id={options.device}", "-parallel-testing-enabled", "NO", f"-only-testing:{TEST}",
                "-resultBundlePath", str(options.result.resolve()), environment=environment)
        finally:
            with server.lock:
                options.receipt.write_text(json.dumps(server.receipt, indent=2) + "\n")
    result = json.loads(run("xcrun", "xcresulttool", "get", "test-results", "summary", "--path",
                            str(options.result.resolve()), capture=True))
    assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (1, 0, 0)


if __name__ == "__main__":
    main()
