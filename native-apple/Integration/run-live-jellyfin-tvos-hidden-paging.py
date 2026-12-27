#!/usr/bin/env python3
"""Exercise entirely filtered Apple TV Home pages on disposable stock Jellyfin."""

import argparse
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
import time
from urllib.parse import urlencode, urlsplit


NATIVE = Path(__file__).resolve().parents[1]
HIDE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-home-hide.py"))
DVR = HIDE["DVR"]
ACTIVITY = HIDE["ACTIVITY"]
HOST = "MoonfinNativeTVTests/JellyfinTVHomeMediaBarFixtureTests/testSeedStockJellyfinHiddenHomePagingViewer"
UI = "MoonfinNativeTVUITests/NativeMediaBarUITests/testStockJellyfinHiddenHomePagesKeepTheirRawOffsets"
USERNAME = "Hidden Home Paging Viewer"
PAGE_SIZE = 18
COUNT = 40
LATER_NEXT_UP_COUNT = 58


def make_media(root, next_up_count):
    clip = root / "fixture.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=navy:s=160x90:r=12:d=90",
        "-f", "lavfi", "-i", "anullsrc=channel_layout=stereo:sample_rate=48000", "-shortest", "-threads", "2",
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", str(clip),
    ], check=True)
    for index in range(COUNT):
        movie = f"Paging Resume Movie {index:02}"
        folder = root / "media" / "movies" / f"{movie} (2025)"
        folder.mkdir(parents=True)
        stem = folder / folder.name
        os.link(clip, stem.with_suffix(".mp4"))
        stem.with_suffix(".nfo").write_text(
            f"<movie><title>{movie}</title><year>2025</year><plot>{movie} stock paging synopsis.</plot></movie>\n"
        )
    for index in range(next_up_count):
        series = f"Paging Next Up Series {index:02}"
        show = root / "media" / "shows" / f"{series} (2025)"
        season = show / "Season 01"
        season.mkdir(parents=True)
        (show / "tvshow.nfo").write_text(f"<tvshow><title>{series}</title><year>2025</year></tvshow>\n")
        for number, title in ((1, f"Prior Episode {index:02}"), (2, f"Paging Next Up Episode {index:02}")):
            episode = season / f"{series} S01E{number:02}"
            os.link(clip, episode.with_suffix(".mp4"))
            episode.with_suffix(".nfo").write_text(
                f"<episodedetails><title>{title}</title><season>1</season><episode>{number}</episode>"
                f"<aired>2025-01-0{number}</aired><plot>{title} stock paging synopsis.</plot></episodedetails>\n"
            )


def actual_pages(viewer, viewer_id, endpoint, count):
    path = ("/UserItems/Resume?MediaTypes=Video" if endpoint == "resume" else f"/Shows/NextUp?UserId={viewer_id}")
    found = []
    for offset in range(0, count, PAGE_SIZE):
        scope = urlencode({"Limit": PAGE_SIZE, "StartIndex": offset})
        page = viewer.request(f"{path}&{scope}")
        assert page["TotalRecordCount"] == count, (endpoint, page["TotalRecordCount"])
        assert len(page["Items"]) == min(count - offset, PAGE_SIZE)
        found.extend({"id": item["Id"], "title": item["Name"], "series": item.get("SeriesId")} for item in page["Items"])
    assert len({item["id"] for item in found}) == count
    return found


def prepare(address, exhaust, next_up_count, standalone, hold_first):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    if not version.startswith("12.4"):
        raise RuntimeError(f"Expected stock Jellyfin 12.4, got {version}.")
    viewer, viewer_id, password = HIDE["ordinary_viewer"](admin, address, USERNAME)
    config = admin.request("/System/Configuration")
    config["MinResumeDurationSeconds"] = 0
    admin.request("/System/Configuration", "POST", config)
    admin.add_library("Paging Movies", "movies", "/media/movies")
    admin.add_library("Paging Shows", "tvshows", "/media/shows")
    admin.request("/Library/Refresh", "POST")
    titles = {f"Paging Resume Movie {index:02}" for index in range(COUNT)}
    for prefix in ("Prior Episode", "Paging Next Up Episode"):
        titles.update(f"{prefix} {index:02}" for index in range(next_up_count))
    for _ in range(55):
        request = f"/Users/{viewer_id}/Items?Recursive=true&IncludeItemTypes=Movie,Episode"
        items = {entry["Name"]: entry["Id"] for entry in viewer.request(request)["Items"]}
        if titles.issubset(items):
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index all controlled Home paging media.")
    now = datetime.now(timezone.utc)
    for index in range(next_up_count):
        played_at = (now - timedelta(minutes=index)).isoformat()
        prior = items[f"Prior Episode {index:02}"]
        viewer.request(f"/UserPlayedItems/{prior}?" + urlencode({"DatePlayed": played_at}), "POST")
    for index in range(COUNT):
        played_at = (now - timedelta(minutes=index)).isoformat()
        movie = items[f"Paging Resume Movie {index:02}"]
        viewer.request(f"/UserItems/{movie}/UserData", "POST",
                       {"PlaybackPositionTicks": 220_000_000 + index * 10_000, "LastPlayedDate": played_at})
    resume = actual_pages(viewer, viewer_id, "resume", COUNT)
    next_up = actual_pages(viewer, viewer_id, "nextUp", next_up_count)
    assert all(item["series"] for item in next_up) and all(not item["series"] for item in resume)
    hidden_count = COUNT if exhaust else 2 * PAGE_SIZE
    hidden = [] if standalone else [f"item:{item['id']}" for item in resume[:hidden_count]]
    for item in next_up[:hidden_count]:
        hidden.extend((f"series:{item['series']}", f"nextUp:series:{item['series']}"))
    stock = {"version": version, "viewer": viewer_id, "exhaust": exhaust, "hidden": hidden,
             "standalone": standalone, "holdsFirstPage": hold_first,
             "visibleResume": resume[:PAGE_SIZE] if standalone else resume[hidden_count:hidden_count + PAGE_SIZE],
             "visibleNextUp": next_up[hidden_count:hidden_count + PAGE_SIZE],
             "rawResume": resume, "rawNextUp": next_up, "details": {}}
    for item in stock["visibleNextUp"]:
        data = viewer.request(f"/Users/{viewer_id}/Items/{item['id']}")
        stock["details"][item["id"]] = data["Overview"]
    if hold_first:
        item = stock["visibleResume"][0]
        stock["details"][item["id"]] = viewer.request(f"/Users/{viewer_id}/Items/{item['id']}")["Overview"]
    return stock, password


class PagingRelay(ACTIVITY["ActivityRelay"]):
    def request_rejection(self, path, query, body):
        if not self.server.hold_first or path != "/Shows/NextUp" or query.get("startindex") != "18":
            return None
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            if self.server.receipt["held"] or not token or token[1] not in self.server.tokens:
                return None
            self.server.receipt["held"] = True
        return None if self.server.released.wait(25) else 504

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        kind = {"/UserItems/Resume": "resume", "/Shows/NextUp": "nextUp"}.get(path)
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            authorized = bool(token and token[1] in self.server.tokens)
            if kind and self.command == "GET":
                scope = (query.get("userid") == self.server.viewer_id if kind == "nextUp"
                         else query.get("mediatypes") == "Video" and "userid" not in query)
                self.server.receipt["pages"].append({"source": kind, "offset": int(query.get("startindex", "0")),
                                                     "limit": int(query.get("limit", "0")), "status": status,
                                                     "authorized": authorized and scope})
            elif "startindex" in query and query["startindex"] != "0":
                self.server.receipt["otherPaging"].append(dict(path=path, status=status))

    do_DELETE = ACTIVITY["ActivityRelay"].exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Exact dedicated Apple TV simulator ID.")
    parser.add_argument("--case", choices=("later-visible", "exhausted"), required=True)
    parser.add_argument("--layout", choices=("combined", "standalone"), default="combined")
    parser.add_argument("--hold-first", action="store_true", help="Hold the first standalone Next Up continuation until Details opens.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.hold_first and (args.layout != "standalone" or args.case != "later-visible"):
        parser.error("--hold-first requires the later-visible standalone case.")
    with TemporaryDirectory(prefix="moonfin-stock-tv-hidden-paging-") as temporary:
        root = Path(temporary)
        for name in ("media", "config", "cache"):
            (root / name).mkdir()
        exhaust = args.case == "exhausted"
        next_up_count = COUNT if exhaust else LATER_NEXT_UP_COUNT
        make_media(root, next_up_count)
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--label", "org.moonfin.fixture=stock-tv-hidden-paging",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = prepare(address, exhaust, next_up_count, args.layout == "standalone", args.hold_first)
            with ThreadingHTTPServer(("127.0.0.1", 0), PagingRelay) as relay:
                relay.upstream = urlsplit(address)
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.viewer_id = stock["viewer"]
                relay.tokens = set()
                relay.lock = Lock()
                relay.hold_first = args.hold_first
                relay.released = Event()
                relay.receipt = {"transport": [], "details": [], "edl": [], "pages": [], "otherPaging": [], "held": False}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                environment = dict(os.environ, **{
                    "TEST_RUNNER_MOONFIN_TV_HIDDEN_PAGING_URL": f"http://127.0.0.1:{relay.server_port}",
                    "TEST_RUNNER_MOONFIN_TV_HIDDEN_PAGING_USERNAME": USERNAME,
                    "TEST_RUNNER_MOONFIN_TV_HIDDEN_PAGING_PASSWORD": password,
                    "TEST_RUNNER_MOONFIN_TV_HIDDEN_PAGING_KEY": relay.fixture_key,
                    "TEST_RUNNER_MOONFIN_TV_HIDDEN_PAGING_STOCK": json.dumps(stock),
                })
                try:
                    status = subprocess.run([
                        "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                        "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                        "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath",
                        str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                        "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                        "-only-testing:" + HOST, "-only-testing:" + UI,
                    ], env=environment).returncode
                    if status == 0:
                        summary = json.loads(subprocess.check_output([
                            "xcrun", "xcresulttool", "get", "test-results", "summary",
                            "--path", str(args.result_bundle.resolve()),
                        ]))
                        assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
                finally:
                    with relay.lock:
                        args.receipt.write_text(json.dumps({"stock": stock, **relay.receipt}, indent=2) + "\n")
                    relay.shutdown()
                    thread.join()
        finally:
            subprocess.check_output(["docker", "stop", container])
    return status


if __name__ == "__main__":
    raise SystemExit(main())
