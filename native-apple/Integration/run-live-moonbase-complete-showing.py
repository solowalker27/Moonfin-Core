#!/usr/bin/env python3
"""Verify future-showing ownership and timer reuse on disposable Jellyfin and Moonbase."""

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
DVR = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-dvr.py"))
TEST = "MoonfinNativeTests/MoonbaseCompleteShowingTests/testActualMoonbaseConfirmsAnExistingFutureTimerWithoutCreatingAnother"


def create_guide(media):
    (media / "tuner.m3u").write_text(
        '#EXTM3U\n#EXTINF:-1 tvg-id="channel.dvr.fixture" tvg-name="Moonbase Fixture Channel",Moonbase Fixture Channel\n'
        'http://127.0.0.1:8096/no-real-tuner-required\n'
    )
    now = datetime.now(timezone.utc)
    guide = ET.Element("tv")
    ET.SubElement(ET.SubElement(guide, "channel", id="channel.dvr.fixture"), "display-name").text = "Moonbase Fixture Channel"
    for delay in [-5, 60]:
        programme = ET.SubElement(guide, "programme", attrib={
            "channel": "channel.dvr.fixture",
            "start": (now + timedelta(minutes=delay)).strftime("%Y%m%d%H%M%S %z"),
            "stop": (now + timedelta(minutes=delay + 30)).strftime("%Y%m%d%H%M%S %z"),
        })
        ET.SubElement(programme, "title").text = "Moonbase Complete Showing Fixture"
        ET.SubElement(programme, "sub-title").text = "Synthetic Pilot"
        ET.SubElement(programme, "desc").text = "The same complete fictional episode in both guide slots."
        ET.SubElement(programme, "category").text = "Series"
        ET.SubElement(programme, "episode-num", system="xmltv_ns").text = "0.0."
    ET.ElementTree(guide).write(media / "guide.xml", encoding="utf-8", xml_declaration=True)


def seed_guide(server, user):
    flags = server.request("/Moonfin/Ping")
    if not flags.get("incompleteRecordingsSupported") or not flags.get("extendedCompleteShowingsSupported"):
        raise RuntimeError("This Moonbase plugin does not support the complete-showing options API.")
    server.request("/LiveTv/TunerHosts", "POST", {
        "Type": "m3u", "Url": "/media/tuner.m3u", "FriendlyName": "Moonbase Fixture Tuner", "TunerCount": 1,
    })
    server.request("/LiveTv/ListingProviders?ValidateListings=true&ValidateLogin=false", "POST", {
        "Type": "xmltv", "Path": "/media/guide.xml", "Name": "Moonbase Fixture Guide", "EnableAllTuners": True,
    })
    task = next(task["Id"] for task in server.request("/ScheduledTasks") if task["Name"] == "Refresh Guide")
    try:
        server.request("/ScheduledTasks/Running/" + task, "POST")
    except RuntimeError as error:
        if "HTTP 409" not in str(error):
            raise
    for _ in range(40):
        programmes = server.request("/LiveTv/Programs?" + urlencode({"UserId": user}))["Items"]
        if len(programmes) == 2:
            return
        sleep(1)
    raise RuntimeError("Both synthetic guide airings were not imported.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="A booted iPhone Simulator identifier.")
    parser.add_argument("--moonbase-source", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path)
    args = parser.parse_args()
    source = args.moonbase_source.resolve()
    result = args.result_bundle.resolve()
    if not (source / "Jellyfin/backend/Moonfin.Server.csproj").is_file():
        parser.error("--moonbase-source must point to a Moonbase checkout.")
    if result.exists():
        parser.error("--result-bundle must point to a new .xcresult path.")

    with tempfile.TemporaryDirectory(prefix="moonfin-actual-complete-showing-") as temp:
        root = Path(temp)
        plugin = root / "config/plugins/Moonbase"
        plugin.mkdir(parents=True)
        for name in ["cache", "media"]:
            (root / name).mkdir()
        subprocess.run([
            "docker", "run", "--rm", "--mount", f"type=bind,source={source},target=/source,readonly",
            "--mount", f"type=bind,source={plugin},target=/out", "mcr.microsoft.com/dotnet/sdk:8.0", "sh", "-c",
            "mkdir -p /build/Jellyfin && cp -R /source/Jellyfin/backend /build/Jellyfin/backend && "
            "cp -R /source/shared /build/shared && dotnet publish /build/Jellyfin/backend/Moonfin.Server.csproj -c Release -o /out",
        ], check=True)
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "jellyfin/jellyfin:10.10.7",
        ], text=True).strip()
        try:
            port = subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            address = "http://" + port
            server = DVR["Jellyfin"](address)
            password = secrets.token_urlsafe(18)
            user = DVR["initialize_server"](server, password)
            create_guide(root / "media")
            seed_guide(server, user)
            environment = dict(os.environ, TEST_RUNNER_MOONFIN_LIVE_COMPLETE_SHOWING_URL=address,
                               TEST_RUNNER_MOONFIN_LIVE_COMPLETE_SHOWING_PASSWORD=password)
            subprocess.run([
                "xcodebuild", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNative",
                "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data or root / "DerivedData"),
                "-jobs", "3", "-parallel-testing-enabled", "NO", "-resultBundlePath", str(result),
                "-only-testing:" + TEST, "test",
            ], check=True, env=environment)
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
