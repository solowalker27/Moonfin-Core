#!/usr/bin/env python3
"""Verify automatic iPhone album radio through an authorized stock Jellyfin session."""

import argparse
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
import tempfile
from threading import Event, Lock, Thread
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import Request, urlopen

NATIVE = Path(__file__).resolve().parents[1]
CONTROLS = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-album-controls.py"))
ALBUM = CONTROLS["ACCESSORY"]["ALBUM"]
LEAVE, QUEUE = ALBUM["LEAVE"], ALBUM["QUEUE"]
TEST = "MoonfinNativeUITests/JellyfinAlbumAccessoryUITests/testStockIPhoneAlbumRadioUsesOwnedTracksAfterExactStop"
VIEWER = "album-radio-viewer"
LIBRARY, RESTRICTED_LIBRARY = "Stock Radio Music", "Restricted Radio Music"
TITLE, NEIGHBOR, RESTRICTED = "Stock Radio Seed Album", "Stock Audio Match", "Restricted Audio Match"
ARTIST, GENRE = "Synthetic Signal Ensemble", "Synthetic Fixture Radio"
TRACKS = ("Seed Alpha", "Seed Beta", "Seed Gamma", "Seed Delta")


def write_track(library, album, title, number, tone, duration):
    folder = library / ARTIST / album
    folder.mkdir(parents=True, exist_ok=True)
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", f"sine=frequency={tone}:duration={duration}",
        "-metadata", f"title={title}", "-metadata", f"track={number}", "-metadata", f"album={album}",
        "-metadata", f"artist={ARTIST}", "-metadata", f"album_artist={ARTIST}", "-metadata", f"genre={GENRE}",
        "-c:a", "aac", "-b:a", "96k", "-movflags", "+faststart", str(folder / f"{number:02d} - {title}.m4a"),
    ], check=True)


def stock(cleanup):
    root = Path(cleanup.enter_context(tempfile.TemporaryDirectory(prefix="moonfin-stock-album-radio-")))
    for folder in ("config", "cache", "music", "restricted"):
        (root / folder).mkdir()
    for index, (title, tone, duration) in enumerate(zip(TRACKS, (433, 509, 613, 659), (55, 55, 15, 18)), 1):
        write_track(root / "music", TITLE, title, index, tone, duration)
    write_track(root / "music", "Related Stock Album", NEIGHBOR, 1, 733, 50)
    write_track(root / "restricted", "Restricted Stock Album", RESTRICTED, 1, 877, 20)
    docker = LEAVE["docker"]
    container = docker("run", "--detach", "--rm", "--label", "org.moonfin.fixture=iphone-album-radio",
                       "--publish", "127.0.0.1::8096",
                       "--mount", f"type=bind,source={root / 'config'},target=/config",
                       "--mount", f"type=bind,source={root / 'cache'},target=/cache",
                       "--mount", f"type=bind,source={root / 'music'},target=/music,readonly",
                       "--mount", f"type=bind,source={root / 'restricted'},target=/restricted,readonly",
                       "ghcr.io/jellyfin/jellyfin:12.4")
    cleanup.callback(docker, "stop", container)
    if owned := os.environ.get("MOONFIN_TEST_STOCK_RESOURCES"):
        with Path(owned).open("a") as output:
            output.write(json.dumps({"container": container, "root": str(root)}) + "\n")
    address = "http://" + docker("port", container, "8096/tcp")
    admin = LEAVE["LIVE"]["Jellyfin"](address)
    LEAVE["DVR"]["initialize_server"](admin, secrets.token_urlsafe(18))
    admin.add_library(LIBRARY, "music", "/music")
    admin.add_library(RESTRICTED_LIBRARY, "music", "/restricted")
    viewer, viewer_id, password = LEAVE["viewer"](admin, address, VIEWER, "JoinGroups")
    views = {row["Name"]: row["Id"] for row in viewer.request(f"/Users/{viewer_id}/Views")["Items"]}
    policy = admin.request(f"/Users/{viewer_id}")["Policy"]
    policy.update(EnableAllFolders=False, EnabledFolders=[views[LIBRARY]])
    admin.request(f"/Users/{viewer_id}/Policy", "POST", policy)
    admin.request("/Library/Refresh", "POST")
    options = urlencode(dict(Recursive="true", IncludeItemTypes="Audio"))

    def songs():
        items = {row["Name"]: row for row in admin.request(f"/Items?{options}")["Items"]}
        return items if set(TRACKS + (NEIGHBOR, RESTRICTED)) <= items.keys() else None

    items = QUEUE["wait_for"](songs, "Stock did not index all exact synthetic radio tracks.", timeout=50)
    tracks = [items[title] for title in TRACKS]
    album, = {row["AlbumId"] for row in tracks}
    visible = {row["Id"] for row in viewer.request(f"/Users/{viewer_id}/Items?{options}")["Items"]}
    radio, restricted = items[NEIGHBOR]["Id"], items[RESTRICTED]["Id"]
    assert radio in visible and restricted not in visible and not policy["IsAdministrator"]
    for track in tracks[1:]:
        mix = viewer.request(f"/Items/{track['Id']}/InstantMix?Limit=25&UserId={viewer_id}")["Items"]
        assert sum(row["Id"] == radio and row["Type"] == "Audio" for row in mix) == 1
        assert all(row["Id"] != restricted for row in mix)
    original = Request(address + f"/Audio/{radio}/stream.m4a?Static=true", headers={"Authorization": viewer.authorization})
    with urlopen(original, timeout=12) as reply:
        assert reply.status == 200
        media = reply.read()
    tone = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-hls-audio.py"))["frequency"](media)
    assert abs(tone - 733) <= 2
    return address, viewer_id, password, dict(version=admin.request("/System/Info/Public")["Version"], viewer=VIEWER,
        album=album, tracks=[dict(id=row["Id"], title=row["Name"]) for row in tracks],
        radio=dict(id=radio, title=NEIGHBOR, frequency=tone), restricted=restricted,
        signedIn=[], events=[], artwork=[], stopAttempts=[], unexpectedWrites=[], mixes=[], reads=[], streams=[], negotiations=[])


class RadioRelay(CONTROLS["ControlsRelay"]):
    def exchange(self):
        fixture = self.server
        route = urlsplit(self.path).path
        if route in {"/fixture/hold-mix", "/fixture/release-mix"}:
            if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != fixture.fixture_key:
                return self.reply(404)
            with fixture.lock:
                if route.endswith("/hold-mix"):
                    fixture.hold_mix = True
                    fixture.release_mix.clear()
                else:
                    fixture.release_mix.set()
            return self.reply(200, json.dumps(fixture.snapshot()).encode())
        return super().exchange()

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        fixture = self.server
        route = urlsplit(self.path)
        components = route.path.rstrip("/").split("/")
        if self.command == "GET" and components[-1] == "InstantMix" and status == 200:
            query = parse_qs(route.query)
            with fixture.lock:
                held = fixture.hold_mix
                fixture.hold_mix = False
                row = dict(item=components[-2], authorized=self.authorized(), user=query.get("UserId", [None])[0],
                           items=[item["Id"] for item in json.loads(body)["Items"]], held=held, returned=not held)
                fixture.receipt["mixes"].append(row)
            if held:
                if not fixture.release_mix.wait(timeout=30):
                    return super().reply(504)
                with fixture.lock:
                    row["returned"] = True
        if self.command == "GET" and components[1:2] == ["Users"] and components[3:4] == ["Items"] and len(components) == 5:
            with fixture.lock:
                fixture.receipt["reads"].append(dict(item=components[4], authorized=self.authorized(), status=status))
        if self.command == "GET" and len(components) >= 4 and components[1] == "Audio" and status in (200, 206):
            query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
            with fixture.lock:
                fixture.receipt["streams"].append(dict(item=components[2], path=route.path,
                    authorized=self.authorized() or query.get("api_key") in fixture.tokens,
                    status=status, bytes=len(body), static=query.get("static")))
        return super().reply(status, body, content_type, headers)

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        if self.command == "POST" and path.startswith("/Items/") and path.endswith("/PlaybackInfo"):
            source = json.loads(body).get("MediaSourceId")
            with self.server.lock:
                self.server.receipt["negotiations"].append(dict(item=path.split("/")[2], source=source,
                                                                status=status, authorized=self.authorized()))

    do_GET = do_POST = do_HEAD = do_PUT = do_DELETE = do_PATCH = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--xctestrun", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    options = parser.parse_args()
    with ExitStack() as cleanup:
        address, viewer_id, password, receipt = stock(cleanup)
        server = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), RadioRelay))
        server.receipt, server.viewer_id = receipt, viewer_id
        server.receipt["viewerID"] = viewer_id
        server.upstream, server.fixture_key, server.tokens = urlsplit(address), secrets.token_urlsafe(24), set()
        server.lock, server.release_stop, server.release_mix = Lock(), Event(), Event()
        server.phase, server.refuse_held_stop, server.hold_mix = "allow", False, False

        def snapshot():
            with server.lock:
                return json.loads(json.dumps(server.receipt))

        server.snapshot = snapshot
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(server.shutdown)
        cleanup.callback(server.release_stop.set)
        cleanup.callback(server.release_mix.set)
        env = dict(os.environ, TEST_RUNNER_MOONFIN_STOCK_ALBUM_RADIO_URL=f"http://127.0.0.1:{server.server_port}",
                   TEST_RUNNER_MOONFIN_STOCK_ALBUM_RADIO_PASSWORD=password,
                   TEST_RUNNER_MOONFIN_STOCK_ALBUM_RADIO_KEY=server.fixture_key)
        try:
            subprocess.run(["xcodebuild", "test-without-building", "-xctestrun", str(options.xctestrun.resolve()),
                            "-destination", "id=" + options.device, "-resultBundlePath", str(options.result_bundle.resolve()),
                            "-parallel-testing-enabled", "NO", "-only-testing:" + TEST], env=env, check=True)
        finally:
            options.receipt.write_text(json.dumps(snapshot(), indent=2) + "\n")
    summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                 "--path", str(options.result_bundle.resolve())]))
    assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (1, 0, 0)


if __name__ == "__main__":
    main()
