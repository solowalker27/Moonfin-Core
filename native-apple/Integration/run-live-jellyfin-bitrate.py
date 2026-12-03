#!/usr/bin/env python3
"""Verify the native live bitrate switch with a disposable Jellyfin M3U tuner."""

import argparse
from functools import partial
from http.server import ThreadingHTTPServer
import os
from pathlib import Path
from runpy import run_path
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock, Thread
from time import sleep
from urllib.parse import urlencode


NATIVE = Path(__file__).resolve().parents[1]
DVR = run_path(str(NATIVE / "Integration/run-live-jellyfin-dvr.py"))
HLS = run_path(str(NATIVE / "Integration/run-live-hls-fixture.py"))
TEST = "MoonfinNativeTests/LiveStreamingQualityTests/testLiveJellyfinPlaysNewCappedAndAutomaticHLSSessions"


def run_check(source, docker_image, device, derived, result):
    docker = ["docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096"]
    for folder in ("config", "cache", "media"):
        container_path = f"type=bind,source={source / folder},target=/{folder}"
        if folder == "media":
            container_path += ",readonly"
        docker.extend(["--mount", container_path])

    container = subprocess.check_output([*docker, docker_image], text=True).strip()
    try:
        address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
        jellyfin = DVR["Jellyfin"](address)
        jellyfin.authorization = 'MediaBrowser Client="Moonfin", Device="iPhone or iPad", DeviceId="moonfin-live-bitrate", Version="1"'
        user_id = DVR["initialize_server"](jellyfin, secrets.token_urlsafe(18))
        token = jellyfin.authorization.split(', Token="', 1)[1][:-1]
        jellyfin.request("/LiveTv/TunerHosts", "POST", {
            "Type": "m3u", "Url": "/media/tuner.m3u", "FriendlyName": "Synthetic quality tuner", "TunerCount": 1,
        })
        for _ in range(35):
            channels = jellyfin.request("/LiveTv/Channels?" + urlencode({"UserId": user_id}))["Items"]
            if any(channel["Name"] == "Quality Channel" for channel in channels):
                break
            sleep(1)
        else:
            raise RuntimeError("The disposable Jellyfin server did not discover the synthetic tuner.")

        environment = dict(os.environ, TEST_RUNNER_MOONFIN_LIVE_BITRATE_JELLYFIN_URL=address,
                           TEST_RUNNER_MOONFIN_LIVE_BITRATE_JELLYFIN_USER=user_id,
                           TEST_RUNNER_MOONFIN_LIVE_BITRATE_JELLYFIN_TOKEN=token)
        subprocess.run([
            "xcodebuild", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNative",
            "-destination", "id=" + device, "-derivedDataPath", str(derived), "-jobs", "3",
            "-parallel-testing-enabled", "NO", "-resultBundlePath", str(result), "-only-testing:" + TEST, "test",
        ], check=True, env=environment)
    finally:
        subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="iPhone Simulator identifier.")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--image", default="ghcr.io/jellyfin/jellyfin:12.4")
    options = parser.parse_args()
    result = options.result_bundle.resolve()
    if result.exists():
        parser.error("--result-bundle must point to a new .xcresult path.")
    with TemporaryDirectory(prefix="moonfin-live-jellyfin-bitrate-") as temp:
        root = Path(temp)
        for name in ("config", "cache", "media"):
            (root / name).mkdir()
        media = root / "media"
        segments = HLS["generate_segments"](media)
        handler = partial(HLS["Fixture"], directory=media)
        with ThreadingHTTPServer(("127.0.0.1", 0), handler) as source:
            source.segments = segments
            source.clock = None
            source.clock_lock = Lock()
            thread = Thread(target=source.serve_forever, daemon=True)
            thread.start()
            url = f"http://host.docker.internal:{source.server_port}/dvr/index.m3u8"
            (media / "tuner.m3u").write_text(
                '#EXTM3U\n#EXTINF:-1 tvg-id="channel.quality.fixture",Quality Channel\n' + url + '\n'
            )
            try:
                run_check(root, options.image, options.device, options.derived_data or (root / "build"), result)
            finally:
                source.shutdown()
                thread.join()


if __name__ == "__main__":
    main()
