#!/usr/bin/env python3
"""Verify the signed iPhone surface double-tap against a bookmarked stock Jellyfin title."""

import argparse
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
import tempfile
import time
from urllib.parse import urlencode


NATIVE = Path(__file__).resolve().parents[1]
DVR = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-dvr.py"))
TEST = ("MoonfinNativeUITests/PlaybackResumeRewindUITests/"
        "testStockJellyfinVideoDoubleTapsUseSavedSourceSkipsAndLeaveControlsAlone")
TITLE = "Moonfin Plain Fixture"
USERNAME = "seek-viewer"


def prepare_media(folder):
    directory = folder / "movies" / f"{TITLE} (2025)"
    directory.mkdir(parents=True)
    stem = directory / directory.name
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
        "testsrc2=duration=100:size=640x360:rate=24", "-f", "lavfi", "-i", "sine=frequency=550:duration=100",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "ultrafast", "-c:a", "aac",
        "-movflags", "+faststart", str(stem) + ".mp4",
    ], check=True)
    Path(str(stem) + ".nfo").write_text(f"<movie><title>{TITLE}</title><year>2025</year></movie>\n")


def bookmarked_title(server, viewer, viewer_id):
    configuration = server.request("/System/Configuration")
    configuration["MinResumeDurationSeconds"] = 0
    server.request("/System/Configuration", "POST", configuration)
    server.add_library("Moonfin Fixtures", "movies", "/media/movies")
    time.sleep(2)
    server.request("/Library/Refresh", "POST")
    query = urlencode({"Recursive": "true", "SearchTerm": TITLE, "IncludeItemTypes": "Movie", "Fields": "MediaSources"})
    for _ in range(45):
        items = viewer.request(f"/Users/{viewer_id}/Items?{query}")["Items"]
        movie = next((item for item in items if item["Name"] == TITLE), None)
        if movie is not None:
            viewer.seed_resume_bookmark(movie, viewer_id)
            return movie
        time.sleep(1)
    raise RuntimeError("Stock Jellyfin did not index the exact seek fixture.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="A booted iPhone Simulator identifier.")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path)
    options = parser.parse_args()
    result = options.result_bundle.resolve()
    if result.exists():
        parser.error("--result-bundle must point to a new .xcresult path.")

    with tempfile.TemporaryDirectory(prefix="moonfin-live-double-tap-") as temporary:
        root = Path(temporary)
        for folder in ("media", "config", "cache"):
            (root / folder).mkdir()
        prepare_media(root / "media")
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            port = subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            address = "http://" + port
            server = DVR["Jellyfin"](address)
            DVR["initialize_server"](server, secrets.token_urlsafe(18))
            password = secrets.token_urlsafe(18)
            server.request("/Users/New", "POST", {"Name": USERNAME, "Password": password})
            viewer = DVR["Jellyfin"](address)
            sign_in = viewer.request("/Users/AuthenticateByName", "POST", {"Username": USERNAME, "Pw": password})
            if sign_in["User"]["Policy"]["IsAdministrator"]:
                raise RuntimeError("The signed player must use an ordinary Jellyfin viewer.")
            viewer.authorization += ', Token="' + sign_in["AccessToken"] + '"'
            viewer_id = sign_in["User"]["Id"]
            movie = bookmarked_title(server, viewer, viewer_id)
            print("Stock Jellyfin " + server.request("/System/Info/Public")["Version"], flush=True)
            environment = dict(os.environ, **{
                "TEST_RUNNER_MOONFIN_DOUBLE_TAP_URL": address,
                "TEST_RUNNER_MOONFIN_DOUBLE_TAP_USER": USERNAME,
                "TEST_RUNNER_MOONFIN_DOUBLE_TAP_USER_ID": viewer_id,
                "TEST_RUNNER_MOONFIN_DOUBLE_TAP_PASSWORD": password,
                "TEST_RUNNER_MOONFIN_DOUBLE_TAP_AUTHORIZATION": server.authorization,
                "TEST_RUNNER_MOONFIN_DOUBLE_TAP_ITEM": movie["Id"],
                "TEST_RUNNER_MOONFIN_DOUBLE_TAP_SOURCE": movie["MediaSources"][0]["Id"],
            })
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNative",
                "-destination", "id=" + options.device, "-derivedDataPath", str(options.derived_data or root / "DerivedData"),
                "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + TEST, "-resultBundlePath", str(result),
            ], env=environment, check=True)
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result),
            ]))
            if summary["passedTests"] != 1 or summary["failedTests"] or summary["skippedTests"]:
                raise RuntimeError("The signed stock Jellyfin test did not execute and pass.")
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
