#!/usr/bin/env python3
"""Run the native series editor against Jellyfin's DVR and a synthetic guide."""

import argparse
from datetime import datetime, timedelta, timezone
import os
from pathlib import Path
import runpy
import secrets
import subprocess
import tempfile
from time import sleep
from urllib.parse import urlencode
import xml.etree.ElementTree as ET


NATIVE = Path(__file__).resolve().parents[1]
Jellyfin = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin.py"))["Jellyfin"]
TEST = "MoonfinNativeTests/LiveTVSeriesRecordingTests/testLiveJellyfinPersistsNativeSeriesSettings"
CHANGES = dict(RecordNewOnly=True, SkipEpisodesInLibrary=True, KeepUpTo=10, PrePaddingSeconds=60, RecordAnyChannel=True)


def create_guide(media):
    (media / "tuner.m3u").write_text(
        '#EXTM3U\n#EXTINF:-1 tvg-id="channel.dvr.fixture" tvg-name="Fixture Channel",Fixture Channel\n'
        'http://127.0.0.1:8096/synthetic-tuner-not-played\n'
    )
    now = datetime.now(timezone.utc)
    guide = ET.Element("tv")
    channel = ET.SubElement(guide, "channel", id="channel.dvr.fixture")
    ET.SubElement(channel, "display-name").text = "Fixture Channel"
    for episode in range(1, 4):
        programme = ET.SubElement(guide, "programme", attrib={
            "start": (now + timedelta(hours=episode)).strftime("%Y%m%d%H%M%S %z"),
            "stop": (now + timedelta(hours=episode, minutes=30)).strftime("%Y%m%d%H%M%S %z"),
            "channel": "channel.dvr.fixture",
        })
        ET.SubElement(programme, "title").text = "Existing Series"
        ET.SubElement(programme, "sub-title").text = f"Fixture Episode {episode}"
        ET.SubElement(programme, "category").text = "Series"
        ET.SubElement(programme, "episode-num", system="xmltv_ns").text = f"0.{episode - 1}."
        ET.SubElement(programme, "new")
    ET.ElementTree(guide).write(media / "guide.xml", encoding="utf-8", xml_declaration=True)


def initialize_server(server, password):
    for _ in range(40):
        try:
            server.request("/health")
            server.request("/Startup/Configuration")
            break
        except (OSError, RuntimeError):
            sleep(1)
    else:
        raise RuntimeError("The disposable Jellyfin server did not start.")
    server.request("/Startup/Configuration", "POST", {
        "UICulture": "en-US", "MetadataCountryCode": "US", "PreferredMetadataLanguage": "en",
    })
    server.request("/Startup/FirstUser")
    server.request("/Startup/User", "POST", {"Name": "viewer", "Password": password})
    server.request("/Startup/RemoteAccess", "POST", {"EnableRemoteAccess": True, "EnableAutomaticPortMapping": False})
    server.request("/Startup/Complete", "POST")
    authenticated = server.request("/Users/AuthenticateByName", "POST", {"Username": "viewer", "Pw": password})
    server.authorization += ', Token="' + authenticated["AccessToken"] + '"'
    return authenticated["User"]["Id"]


def seed_rule(server, user_id):
    server.request("/LiveTv/TunerHosts", "POST", {
        "Type": "m3u", "Url": "/media/tuner.m3u", "FriendlyName": "Synthetic DVR tuner", "TunerCount": 1,
    })
    server.request("/LiveTv/ListingProviders?ValidateListings=true&ValidateLogin=false", "POST", {
        "Type": "xmltv", "Path": "/media/guide.xml", "Name": "Synthetic DVR guide", "EnableAllTuners": True,
    })
    tasks = server.request("/ScheduledTasks")
    refresh = next(task["Id"] for task in tasks if task["Name"] == "Refresh Guide")
    try:
        server.request("/ScheduledTasks/Running/" + refresh, "POST")
    except RuntimeError as error:
        if "HTTP 409" not in str(error):
            raise
    user_query = urlencode({"UserId": user_id})
    for _ in range(30):
        programmes = server.request("/LiveTv/Programs?" + user_query)["Items"]
        if programmes:
            break
        sleep(1)
    else:
        raise RuntimeError("Jellyfin did not load the synthetic XMLTV guide.")
    defaults = server.request("/LiveTv/Timers/Defaults?" + urlencode({"ProgramId": programmes[0]["Id"]}))
    defaults.update(RecordNewOnly=False, SkipEpisodesInLibrary=True, KeepUpTo=5, PrePaddingSeconds=75, PostPaddingSeconds=120)
    server.request("/LiveTv/SeriesTimers", "POST", defaults)
    rule = server.request("/LiveTv/SeriesTimers?" + user_query)["Items"][0]
    route = "/LiveTv/SeriesTimers/" + rule["Id"]
    return route, server.request(route)


def test_rule(address, password, device, derived_data, result):
    environment = dict(os.environ, TEST_RUNNER_MOONFIN_LIVE_JELLYFIN_DVR_URL=address,
                       TEST_RUNNER_MOONFIN_LIVE_JELLYFIN_DVR_PASSWORD=password)
    subprocess.run([
        "xcodebuild", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNative",
        "-destination", "id=" + device, "-derivedDataPath", str(derived_data), "-jobs", "3",
        "-parallel-testing-enabled", "NO", "-resultBundlePath", str(result), "-only-testing:" + TEST, "test",
    ], check=True, env=environment)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="A booted iPhone Simulator identifier.")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path)
    options = parser.parse_args()
    result = options.result_bundle.resolve()
    if result.exists():
        parser.error("--result-bundle must point to a new .xcresult path.")
    with tempfile.TemporaryDirectory(prefix="moonfin-live-jellyfin-dvr-") as temp:
        root = Path(temp)
        for name in ["config", "cache", "media"]:
            (root / name).mkdir()
        create_guide(root / "media")
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            port = subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            address = "http://" + port
            server = Jellyfin(address)
            password = secrets.token_urlsafe(18)
            user_id = initialize_server(server, password)
            route, initial = seed_rule(server, user_id)
            test_rule(address, password, options.device, options.derived_data or root / "DerivedData", result)
            expected = dict(initial, **CHANGES)
            actual = server.request(route)
            if actual != expected:
                differences = [key for key in sorted(actual.keys() | expected.keys()) if actual.get(key) != expected.get(key)]
                raise AssertionError(f"Unexpected live Jellyfin DVR values for {', '.join(differences)}.")
            print(f"Live Jellyfin accepted the native settings and preserved the remaining fields. Test result: {result}")
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
