#!/usr/bin/env python3
"""Verify original-edition download selection against disposable stock Jellyfin and synthetic media."""

import argparse
import hashlib
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
from runpy import run_path
import secrets
import shutil
import subprocess
import tempfile
from threading import Event, Lock, Thread
import time
from urllib.parse import parse_qs, urlencode, urlsplit


ROOT = Path(__file__).resolve().parents[1]
Jellyfin = run_path(ROOT / "Integration/run-live-jellyfin.py")["Jellyfin"]
TITLE = "Moonfin Alternate Edition Fixture"
STEM = f"{TITLE} (2025)"
TEST = "MoonfinNativeUITests/OfflineDownloadEditionUITests"
REPAIR_TEST = ("MoonfinNativeTests/LiveJellyfinPlaybackTests/"
               "testStockJellyfinRepairsEmbeddedTextForTheDownloadedAlternate")
NOTICE_TEST = ("MoonfinNativeTests/LiveDownloadTerminalNoticeTests/"
               "testStockRecoveredOriginalDefersItsNoticeUntilTheExactOwnerReturns")
LOCAL_FIRST_SEED = ("MoonfinNativeTests/OfflineDownloadEditionTests/"
                    "testSeedStockOriginalForMovieDetailsLocalFirst")
LOCAL_FIRST_UI = TEST + "/testStockMovieDetailsUsesTheMatchingOriginalAndCanPlayFromServerOnce"


class LocalFirstRelay(run_path(ROOT / "Integration/run-live-jellyfin-tvos-cinema.py")["Relay"]):
    def stop_hold_item(self):
        return None

    def event(self, route, details):
        event = super().event(route, details)
        if event and event["kind"] == "stop" and not event["session"]:
            event["kind"] = "bookmark"
        return event

    def dispatch(self):
        original_route = urlsplit(self.path)
        route = original_route.path
        if route in ("/fixture/local-first/hold", "/fixture/local-first/release") and self.command == "POST":
            if self.headers.get("X-Moonfin-Fixture-Key") != self.server.control_key:
                return self.status(404)
            if route.endswith("/hold"):
                self.server.release_edl.clear()
                self.server.hold_edl.set()
            else:
                self.server.hold_edl.clear()
                self.server.release_edl.set()
            return self.status(204)
        if route == f"/Plugins/Edl/ByItem/{self.server.edl_item}" and self.server.hold_edl.is_set():
            query = parse_qs(original_route.query)
            if query.get("mediaSourceId") == [self.server.edl_source]:
                with self.server.lock:
                    self.server.receipt["transport"].append({"kind": "edl-held", "item": self.server.edl_item,
                                                            "source": self.server.edl_source, "status": None})
                if not self.server.release_edl.wait(10):
                    return self.status(503)
        if route in ("/fixture/local-first", "/fixture/local-first/edit") and self.command in ("GET", "POST"):
            if self.headers.get("X-Moonfin-Fixture-Key") != self.server.control_key:
                return self.status(404)
            original = local_download_folder(self.server.device) / self.server.saved_name
            if self.command == "POST":
                if not original.is_file() or hashlib.sha256(original.read_bytes()).hexdigest() != self.server.saved_digest:
                    return self.status(409)
                if route.endswith("/edit"):
                    self.server.authored_edl.write_text("0 7 0\n")
                else:
                    original.unlink()
            records = json.loads((original.parent / "index.json").read_text())
            saved = next((record for record in records if record["fileName"] == original.name
                          and record.get("accountID") == self.server.download_account
                          and record.get("itemID") == self.server.edl_item
                          and record.get("mediaSourceID") == self.server.edl_source), None)
            with self.server.lock:
                body = {"transport": [event for event in self.server.receipt["transport"] if event["kind"] != "bookmark"],
                        "localFileExists": original.is_file(),
                        "bookmark": (saved or {}).get("positionTicks")}
                return self.status(200, json.dumps(body).encode())
        return super().dispatch()


def run(*command, environment=None, capture=False):
    result = subprocess.run(command, check=True, env=environment, text=True, stdout=subprocess.PIPE if capture else None)
    return result.stdout.strip() if capture else None


def make_media(root, *, repair_text=False):
    directory = root / "media" / "movies" / STEM
    directory.mkdir(parents=True)
    (directory / f"{STEM}.nfo").write_text(f"<movie><title>{TITLE}</title><year>2025</year></movie>\n")
    movies = {}
    for label, dimensions, frequency, color in [
        ("A Primary", "640x360", 400, "royalblue"), ("Z Alternate", "320x180", 820, "seagreen")
    ]:
        stem = directory / f"{STEM} - {label}"
        movie = stem.with_suffix(".mp4")
        run("ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", f"color={color}:{dimensions}:12:d=18",
            "-f", "lavfi", "-i", f"sine=frequency={frequency}:duration=18", "-c:v", "libx264", "-preset", "ultrafast",
            "-c:a", "aac", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(movie))
        if repair_text and label == "Z Alternate":
            cue = root / "embedded-text.srt"
            cue.write_text("1\n00:00:02,000 --> 00:00:12,000\nExact alternate embedded text\n")
            remux = root / "embedded-text.mp4"
            run("ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(movie), "-i", str(cue),
                "-map", "0", "-map", "1:0", "-c", "copy", "-c:s", "mov_text", "-metadata:s:s:0", "language=eng",
                "-disposition:s:0", "0", "-movflags", "+faststart", str(remux))
            remux.replace(movie)
        movies[label] = movie
        language = "en" if label == "A Primary" else "fr"
        stem.with_suffix(f".{language}.srt").write_text(f"1\n00:00:01,000 --> 00:00:09,000\n{label} caption\n")
    return movies


def initialize(address):
    server = Jellyfin(address)
    for _ in range(50):
        try:
            server.request("/health")
            server.request("/Startup/Configuration")
            break
        except (OSError, RuntimeError):
            time.sleep(1)
    else:
        raise RuntimeError("The disposable Jellyfin did not start")

    user = "edition-viewer"
    password = secrets.token_urlsafe(18)
    server.request("/Startup/Configuration", "POST", {
        "UICulture": "en-US", "MetadataCountryCode": "US", "PreferredMetadataLanguage": "en",
    })
    server.request("/Startup/FirstUser")
    server.request("/Startup/User", "POST", {"Name": user, "Password": password})
    server.request("/Startup/RemoteAccess", "POST", {"EnableRemoteAccess": True, "EnableAutomaticPortMapping": False})
    server.request("/Startup/Complete", "POST")
    authenticated = server.request("/Users/AuthenticateByName", "POST", {"Username": user, "Pw": password})
    server.authorization += f', Token="{authenticated["AccessToken"]}"'
    viewer = authenticated["User"]["Id"]
    server.add_library("Edition Fixtures", "movies", "/media/movies")
    time.sleep(2)
    server.request("/Library/Refresh", "POST")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "Fields": "MediaSources"})
    observed = []
    for _ in range(35):
        catalog = server.request(f"/Users/{viewer}/Items?{query}")["Items"]
        observed = []
        for entry in catalog:
            item = server.request(f"/Users/{viewer}/Items/{entry['Id']}?Fields=MediaSources")
            sources = item.get("MediaSources", [])
            observed.append((item["Name"], [source.get("Name") for source in sources]))
            if len(sources) == 2 and TITLE in item["Name"]:
                return server, user, password, viewer, item, sources
        time.sleep(1)
    raise RuntimeError(f"Expected grouped Jellyfin fixture editions. Observed {observed!r}")


def selection(server, movie, sources, media):
    alternate = next(source for source in sources if "Z Alternate" in source.get("Path", ""))
    if alternate["Id"] == movie["Id"]:
        raise RuntimeError("The alternate is the canonical item. This would fail to exercise the version route.")
    query = urlencode({"MediaSourceId": alternate["Id"]})
    legacy = server.request(f"/Items/{movie['Id']}/Download?{query}")
    chosen = server.request(f"/Items/{alternate['Id']}/Download?{query}")
    if chosen != media["Z Alternate"].read_bytes():
        raise RuntimeError("Stock Jellyfin did not serve the fixture’s alternate item bytes")
    legacy_version = "primary" if legacy == media["A Primary"].read_bytes() else "alternate or unknown"
    print(f"Stock Jellyfin primary-ID request with alternate source returned {legacy_version} bytes.", flush=True)
    return alternate


def ordinary_downloader(admin, username):
    password = secrets.token_urlsafe(18)
    account = admin.request("/Users/New", "POST", {"Name": username, "Password": password})
    policy = admin.request(f"/Users/{account['Id']}")["Policy"]
    policy["EnableContentDownloading"] = True
    admin.request(f"/Users/{account['Id']}/Policy", "POST", policy)
    viewer = Jellyfin(admin.address)
    signed_in = viewer.request("/Users/AuthenticateByName", "POST", {"Username": username, "Pw": password})
    if signed_in["User"]["Policy"]["IsAdministrator"]:
        raise RuntimeError("The download fixture requires an ordinary non-admin viewer")
    viewer.authorization += f', Token="{signed_in["AccessToken"]}"'
    return viewer, account["Id"], password


def repair_viewer(admin, movie, alternate):
    username = "offline-caption-viewer"
    viewer, viewer_id, password = ordinary_downloader(admin, username)
    item = viewer.request(f"/Users/{viewer_id}/Items/{movie['Id']}?Fields=MediaSources")
    source = next(source for source in item["MediaSources"] if source["Id"] == alternate["Id"])
    text = [stream for stream in source["MediaStreams"] if stream["Type"] == "Subtitle"]
    kept = next(stream for stream in text if stream["IsExternal"])
    embedded = next(stream for stream in text if not stream["IsExternal"])
    if not embedded.get("IsTextSubtitleStream") or not embedded.get("SupportsExternalStream"):
        raise RuntimeError("Stock Jellyfin did not advertise extractable embedded text on the exact alternate")
    expected_cues = [(kept, "Z Alternate caption"), (embedded, "Exact alternate embedded text")]
    for stream, cue in expected_cues:
        route = f"/Videos/{item['Id']}/{source['Id']}/Subtitles/{stream['Index']}/Stream.js"
        response = viewer.request(route)
        events = response if isinstance(response, dict) else json.loads(response)
        if cue not in [event.get("Text") for event in events.get("TrackEvents", [])]:
            raise RuntimeError("The authorized stock cue did not match the exact alternate")
    version = viewer.request("/System/Info/Public")["Version"]
    print(f"Stock Jellyfin {version} verified an ordinary viewer's exact alternate external and embedded text cues.",
          flush=True)
    return {
        "MOONFIN_LIVE_JELLYFIN_URL": admin.address,
        "MOONFIN_LIVE_JELLYFIN_USER": username,
        "MOONFIN_LIVE_JELLYFIN_PASSWORD": password,
        "MOONFIN_REPAIR_CAPTION_TITLE": item["Name"],
        "MOONFIN_REPAIR_CAPTION_ITEM": item["Id"],
        "MOONFIN_REPAIR_CAPTION_SOURCE": source["Id"],
        "MOONFIN_REPAIR_CAPTION_EXTERNAL": str(kept["Index"]),
        "MOONFIN_REPAIR_CAPTION_EMBEDDED": str(embedded["Index"]),
    }


def notice_viewers(admin, movie, alternate, expected):
    owner_name, other_name = "notice-owner", "notice-other"
    owner, owner_id, owner_password = ordinary_downloader(admin, owner_name)
    _, other_id, other_password = ordinary_downloader(admin, other_name)
    query = urlencode({"MediaSourceId": alternate["Id"]})
    authorized = owner.request(f"/Items/{alternate['Id']}/Download?{query}")
    if authorized != expected.read_bytes() or owner_id == other_id:
        raise RuntimeError("The ordinary viewer must be authorized for the exact stock alternate original")
    version = owner.request("/System/Info/Public")["Version"]
    print(f"Stock Jellyfin {version} verified two ordinary viewers and the owner's exact alternate original.", flush=True)
    return {
        "MOONFIN_RECOVERED_DOWNLOAD_URL": admin.address,
        "MOONFIN_RECOVERED_DOWNLOAD_USER": owner_name,
        "MOONFIN_RECOVERED_DOWNLOAD_PASSWORD": owner_password,
        "MOONFIN_RECOVERED_DOWNLOAD_OWNER": owner_id,
        "MOONFIN_RECOVERED_DOWNLOAD_OTHER": other_name,
        "MOONFIN_RECOVERED_DOWNLOAD_OTHER_PASSWORD": other_password,
        "MOONFIN_RECOVERED_DOWNLOAD_OTHER_ID": other_id,
        "MOONFIN_RECOVERED_DOWNLOAD_TITLE": movie["Name"],
        "MOONFIN_RECOVERED_DOWNLOAD_ITEM": movie["Id"],
        "MOONFIN_RECOVERED_DOWNLOAD_SOURCE": alternate["Id"],
        "MOONFIN_RECOVERED_DOWNLOAD_SHA256": hashlib.sha256(authorized).hexdigest(),
    }


def run_hosted_test(device, xctestrun, result, environment, selector):
    config = plistlib.loads(xctestrun.read_bytes())
    if "TestConfigurations" in config:
        targets = [target for group in config["TestConfigurations"] for target in group["TestTargets"]]
    else:
        targets = [config["MoonfinNativeTests"]]
    target = next(target for target in targets if target["BlueprintName"] == "MoonfinNativeTests")
    target.setdefault("EnvironmentVariables", {}).update(environment)
    # Keep __TESTROOT__ relative to the signed build products and protect disposable credentials.
    with tempfile.NamedTemporaryFile(prefix="OfflineDownload-", suffix=".xctestrun", dir=xctestrun.parent) as plan:
        plan.write(plistlib.dumps(config))
        plan.flush()
        run("xcodebuild", "test-without-building", "-xctestrun", plan.name, "-destination", f"id={device}",
            "-parallel-testing-enabled", "NO", f"-only-testing:{selector}", "-resultBundlePath", str(result))


def local_download_folder(device):
    container = Path(run("xcrun", "simctl", "get_app_container", device, "org.moonfin.native", "data", capture=True))
    return container / "Library" / "Application Support" / "MoonfinDownloads"


def verify(device, address, viewer, movie, alternate, expected):
    folder = local_download_folder(device)
    records = json.loads((folder / "index.json").read_text())
    account = f"jellyfin|{address}|{viewer}"
    owned = [item for item in records if item.get("accountID") == account and item.get("itemID") == movie["Id"]
             and item.get("mediaSourceID") == alternate["Id"]]
    if len(owned) != 1:
        raise RuntimeError("Expected one saved record with the canonical item identity and selected source")
    local = folder / owned[0]["fileName"]
    if local.suffix != expected.suffix or hashlib.sha256(local.read_bytes()).digest() != hashlib.sha256(expected.read_bytes()).digest():
        raise RuntimeError("The saved original does not match the exact alternate encode and file extension")
    captions = [(folder / f"{local.name}.caption-{track['id']}.js").read_text() for track in owned[0].get("offlineCaptions", [])]
    if not any("Z Alternate caption" in cue for cue in captions) or any("A Primary caption" in cue for cue in captions):
        raise RuntimeError("The saved alternate captions did not match the chosen source")
    print("Verified canonical library identity, exact alternate MP4 bytes, and its own saved text caption.", flush=True)
    return local


def local_first(options, admin, movie, sources, alternate, media):
    username = "movie-details-local-first"
    viewer, viewer_id, password = ordinary_downloader(admin, username)
    grouped = viewer.request(f"/Users/{viewer_id}/Items/{movie['Id']}?Fields=MediaSources")
    primary = next(source for source in sources if source["Id"] == movie["Id"])
    sources_by_id = {source["Id"]: source for source in grouped["MediaSources"]}
    if set(sources_by_id) != {primary["Id"], alternate["Id"]}:
        raise RuntimeError("The ordinary viewer did not receive both exact grouped sources.")
    alternate_row = sources_by_id[alternate["Id"]]
    caption = next(track for track in alternate_row["MediaStreams"] if track["Type"] == "Subtitle" and track["IsExternal"])
    with ThreadingHTTPServer(("127.0.0.1", 0), LocalFirstRelay) as relay:
        relay.stock_port = urlsplit(admin.address).port
        relay.control_key = secrets.token_urlsafe(24)
        relay.lock = Lock()
        relay.release_stop = Event()
        relay.hold_edl = Event()
        relay.release_edl = Event()
        relay.edl_item = grouped["Id"]
        relay.edl_source = alternate["Id"]
        relay.device = options.device
        relay.receipt = {"transport": []}
        expected = media["Z Alternate"]
        relay.authored_edl = expected.parent / "edl" / (expected.stem + ".edl")
        relay.authored_edl.parent.mkdir()
        address = f"http://127.0.0.1:{relay.server_port}"
        relay.download_account = f"jellyfin|{address}|{viewer_id}"
        environment = {f"MOONFIN_EDITION_{key}": value for key, value in {
            "URL": address, "USER": username, "PASSWORD": password, "TITLE": grouped["Name"],
            "OWNER": viewer_id, "ITEM": grouped["Id"], "SELECTION": alternate["Name"], "SOURCE": alternate["Id"],
            "PRIMARY": primary["Name"], "PRIMARY_SOURCE": primary["Id"], "LOCAL_TEXT": str(caption["Index"]),
            "LOCAL_TEXT_TITLE": caption["DisplayTitle"], "LOCAL_KEY": relay.control_key,
        }.items()}
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        try:
            xctestrun = options.xctestrun.resolve()
            run_hosted_test(options.device, xctestrun, options.seed_result.resolve(), environment, LOCAL_FIRST_SEED)
            original = verify(options.device, address, viewer_id, movie, alternate, media["Z Alternate"])
            relay.saved_name = original.name
            relay.saved_digest = hashlib.sha256(original.read_bytes()).hexdigest()
            runner = {**os.environ, **{f"TEST_RUNNER_{key}": value for key, value in environment.items()}}
            try:
                run("xcodebuild", "test-without-building", "-xctestrun", str(xctestrun), "-destination", f"id={options.device}",
                    "-parallel-testing-enabled", "NO", f"-only-testing:{LOCAL_FIRST_UI}",
                    "-resultBundlePath", str(options.result.resolve()), environment=runner)
            finally:
                options.receipt.write_text(json.dumps({"item": movie["Id"], "primary": primary["Id"],
                                                       "alternate": alternate["Id"], "savedSHA256": relay.saved_digest,
                                                       "originalRemoved": not (local_download_folder(options.device) / original.name).exists(),
                                                       **relay.receipt}, indent=2) + "\n")
        finally:
            relay.release_edl.set()
            relay.shutdown()
            thread.join()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True, help="Simulator ID with a signed test product")
    parser.add_argument("--xctestrun", required=True, type=Path)
    parser.add_argument("--result", required=True, type=Path)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--repair-text", action="store_true",
                       help="Run the signed hosted alternate embedded text repair and local playback check")
    modes.add_argument("--recover-notice", action="store_true",
                       help="Run the signed hosted Original completion notice while alternating ordinary viewers")
    modes.add_argument("--local-first", action="store_true", help="Verify matching Original playback from Movie Details")
    parser.add_argument("--seed-result", type=Path)
    parser.add_argument("--receipt", type=Path)
    parser.add_argument("--edl-plugin", type=Path)
    options = parser.parse_args()
    if options.local_first and (options.seed_result is None or options.receipt is None or options.edl_plugin is None):
        parser.error("--local-first requires --seed-result, --receipt and --edl-plugin")
    with tempfile.TemporaryDirectory(prefix="moonfin-download-edition-stock-") as work:
        root = Path(work)
        media = make_media(root, repair_text=options.repair_text)
        for name in ("config", "cache"):
            (root / name).mkdir()
        if options.local_first:
            plugin = root / "config" / "plugins" / "edl"
            plugin.mkdir(parents=True)
            shutil.copyfile(options.edl_plugin, plugin / "Jellyfin.Plugin.Edl.dll")
        container = run("docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
                        "--mount", f"type=bind,source={root / 'config'},target=/config",
                        "--mount", f"type=bind,source={root / 'cache'},target=/cache",
                        "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                        "ghcr.io/jellyfin/jellyfin:12.4", capture=True)
        try:
            address = "http://" + run("docker", "port", container, "8096/tcp", capture=True)
            server, user, password, viewer, movie, sources = initialize(address)
            alternate = selection(server, movie, sources, media)
            if options.local_first:
                local_first(options, server, movie, sources, alternate, media)
                return
            if options.repair_text:
                environment = repair_viewer(server, movie, alternate)
                run_hosted_test(options.device, options.xctestrun.resolve(), options.result.resolve(), environment, REPAIR_TEST)
                return
            if options.recover_notice:
                environment = notice_viewers(server, movie, alternate, media["Z Alternate"])
                run_hosted_test(options.device, options.xctestrun.resolve(), options.result.resolve(), environment, NOTICE_TEST)
                return
            environment = os.environ.copy()
            for key, value in {"URL": address, "USER": user, "PASSWORD": password, "TITLE": movie["Name"],
                               "ITEM": movie["Id"], "SELECTION": alternate["Name"]}.items():
                environment[f"TEST_RUNNER_MOONFIN_EDITION_{key}"] = value
            run("xcodebuild", "test-without-building", "-xctestrun", str(options.xctestrun.resolve()),
                "-destination", f"id={options.device}", "-parallel-testing-enabled", "NO",
                f"-only-testing:{TEST}", "-resultBundlePath", str(options.result.resolve()), environment=environment)
            verify(options.device, address, viewer, movie, alternate, media["Z Alternate"])
        finally:
            run("docker", "stop", container, capture=True)


if __name__ == "__main__":
    main()
