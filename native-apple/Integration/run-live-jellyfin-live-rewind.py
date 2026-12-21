#!/usr/bin/env python3
"""Verify that native rewind follows the history retained by a stock Jellyfin tuner."""

import argparse
from contextlib import ExitStack
import os
from pathlib import Path
import runpy
import secrets
import subprocess
import tempfile
from urllib.parse import urlencode


NATIVE = Path(__file__).resolve().parents[1]
FIXTURE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-active-recording.py"))
DVR = FIXTURE["DVR"]
docker = FIXTURE["docker"]
TEST = "MoonfinNativeTests/LiveHLSRewindTests/testStockJellyfinGrowsASeekWindowOnTheSameTunerAndReturnsToLiveFromPause"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="A booted iPhone Simulator identifier.")
    parser.add_argument("--result-bundle", required=True, type=Path)
    parser.add_argument("--derived-data", type=Path)
    options = parser.parse_args()
    result = options.result_bundle.resolve()
    if result.exists():
        parser.error("--result-bundle must point to a new .xcresult path.")

    network = "moonfin-live-rewind-" + secrets.token_hex(6)
    with ExitStack() as cleanup:
        root = Path(cleanup.enter_context(tempfile.TemporaryDirectory(prefix="moonfin-live-rewind-")))
        for folder in ("media", "config", "cache"):
            (root / folder).mkdir()
        FIXTURE["prepare_media"](root / "media")
        docker("network", "create", network)
        cleanup.callback(docker, "network", "rm", network)
        tuner = docker("run", "--detach", "--rm", "--network", network, "--network-alias", "tuner",
                       "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                       "python:3.11-slim", "python", "-c", FIXTURE["TUNER"])
        cleanup.callback(docker, "stop", tuner)
        jellyfin = docker("run", "--detach", "--rm", "--network", network, "--publish", "127.0.0.1::8096",
                          "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                          "--mount", f"type=bind,source={root / 'config'},target=/config",
                          "--mount", f"type=bind,source={root / 'cache'},target=/cache",
                          "ghcr.io/jellyfin/jellyfin:12.4")
        cleanup.callback(docker, "stop", jellyfin)
        address = "http://" + docker("port", jellyfin, "8096/tcp")
        administrator = DVR["Jellyfin"](address)
        DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
        print("Stock Jellyfin " + administrator.request("/System/Info/Public")["Version"], flush=True)
        administrator.request("/LiveTv/TunerHosts", "POST", {
            "Type": "m3u", "Url": "/media/tuner.m3u", "FriendlyName": "Synthetic tuner", "TunerCount": 1,
        })
        viewer, user, password = FIXTURE["authorize_viewer"](administrator, address)
        query = urlencode({"UserId": user})
        channel = FIXTURE["wait_for"](
            lambda: next(iter(viewer.request("/LiveTv/Channels?" + query)["Items"]), None),
            "Stock Jellyfin did not offer the synthetic Live TV channel.",
        )
        phone = DVR["Jellyfin"](address)
        phone.authorization = 'MediaBrowser Client="Moonfin", Device="iPhone Simulator", DeviceId="moonfin-stock-rewind-iphone", Version="1"'
        login = phone.request("/Users/AuthenticateByName", "POST", {"Username": "dvr-viewer", "Pw": password})
        if login["User"]["Id"] != user:
            raise RuntimeError("The native playback credentials did not belong to the exact viewer.")
        environment = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_REWIND_URL": address,
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_REWIND_ITEM": channel["Id"],
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_REWIND_USER": user,
            "TEST_RUNNER_MOONFIN_STOCK_LIVE_REWIND_TOKEN": login["AccessToken"],
        })
        subprocess.run([
            "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNative",
            "-destination", "id=" + options.device, "-derivedDataPath", str(options.derived_data or root / "DerivedData"),
            "-jobs", "3", "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
            "-only-testing:" + TEST, "-resultBundlePath", str(result),
        ], env=environment, check=True)
    print(f"Stock Jellyfin rewind test result: {result}")


if __name__ == "__main__":
    main()
