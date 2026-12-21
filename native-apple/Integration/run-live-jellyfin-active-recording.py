#!/usr/bin/env python3
"""Verify native Watch playback for a recording still being written by stock Jellyfin."""

import argparse
from contextlib import ExitStack
from datetime import datetime, timedelta, timezone
from pathlib import Path
from time import monotonic, sleep
from urllib.parse import urlencode, urljoin
from urllib.request import Request, urlopen
import os
import runpy
import secrets
import subprocess
import tempfile
import xml.etree.ElementTree as ET


NATIVE = Path(__file__).resolve().parents[1]
DVR = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-dvr.py"))
TEST = ("MoonfinNativeUITests/MoonbaseIncompleteRecordingsUITests/"
        "testStockJellyfinWatchesTheExactRecordingWhileTheTunerKeepsWriting")
TV_SEED = ("MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/"
           "testSeedAppleTVJellyfinActiveRecordingAccount")
TV_TEST = ("MoonfinNativeTVUITests/MoonbaseIncompleteRecordingsUITests/"
           "testAppleTVRemoteWatchesTheExactStockJellyfinActiveRecording")
TITLE = "Growing DVR Fixture"
TUNER = """from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from time import monotonic, sleep

class Tuner(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path != "/channel.ts":
            self.send_error(404)
            return
        print("Opened tuner channel", flush=True)
        self.send_response(200)
        self.send_header("Content-Type", "video/mp2t")
        self.end_headers()
        start = monotonic()
        sent = 0
        try:
            with Path("/media/channel.ts").open("rb") as source:
                while packet := source.read(188 * 70):
                    self.wfile.write(packet)
                    sent += len(packet)
                    sleep(max(0, start + sent * 8 / 430_000 - monotonic()))
        except (ConnectionResetError, BrokenPipeError):
            return

ThreadingHTTPServer(("0.0.0.0", 8080), Tuner).serve_forever()
"""


def docker(*args):
    return subprocess.check_output(["docker", *args], text=True).strip()


def wait_for(fetch, description, attempts=35):
    for _ in range(attempts):
        value = fetch()
        if value:
            return value
        sleep(1)
    raise RuntimeError(description)


def prepare_media(media):
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=s=320x240:r=25",
        "-f", "lavfi", "-i", "sine=frequency=400:sample_rate=48000", "-t", "430",
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-b:v", "260k",
        "-maxrate", "260k", "-bufsize", "520k", "-g", "50", "-c:a", "aac", "-b:a", "64k",
        "-muxrate", "430k", "-f", "mpegts", str(media / "channel.ts"),
    ], check=True)
    (media / "tuner.m3u").write_text(
        '#EXTM3U\n#EXTINF:-1 tvg-id="fixture" tvg-name="DVR Channel",DVR Channel\n'
        'http://tuner:8080/channel.ts\n'
    )
    now = datetime.now(timezone.utc)
    guide = ET.Element("tv")
    channel = ET.SubElement(guide, "channel", id="fixture")
    ET.SubElement(channel, "display-name").text = "DVR Channel"
    programme = ET.SubElement(guide, "programme", attrib={
        "start": (now - timedelta(minutes=2)).strftime("%Y%m%d%H%M%S +0000"),
        "stop": (now + timedelta(minutes=8)).strftime("%Y%m%d%H%M%S +0000"),
        "channel": "fixture",
    })
    ET.SubElement(programme, "title").text = TITLE
    ET.ElementTree(guide).write(media / "guide.xml", encoding="utf-8", xml_declaration=True)


def start_recording(administrator, user):
    administrator.request("/LiveTv/TunerHosts", "POST", {
        "Type": "m3u", "Url": "/media/tuner.m3u", "FriendlyName": "Synthetic tuner", "TunerCount": 1,
    })
    administrator.request("/LiveTv/ListingProviders?ValidateListings=true&ValidateLogin=false", "POST", {
        "Type": "xmltv", "Path": "/media/guide.xml", "Name": "Synthetic guide", "EnableAllTuners": True,
    })
    tasks = administrator.request("/ScheduledTasks")
    refresh = next(task["Id"] for task in tasks if task["Name"] == "Refresh Guide")
    try:
        administrator.request("/ScheduledTasks/Running/" + refresh, "POST")
    except RuntimeError as error:
        if "HTTP 409" not in str(error):
            raise
    query = urlencode({"UserId": user})
    program = wait_for(
        lambda: next((row for row in administrator.request("/LiveTv/Programs?" + query)["Items"]
                      if row.get("Name") == TITLE), None),
        "Stock Jellyfin did not find the current synthetic program.",
    )
    timer = administrator.request("/LiveTv/Timers/Defaults?" + urlencode({"ProgramId": program["Id"]}))
    timer.update(PrePaddingSeconds=0, PostPaddingSeconds=0)
    administrator.request("/LiveTv/Timers", "POST", timer)
    return wait_for(
        lambda: next((row for row in administrator.request("/LiveTv/Recordings?" + query + "&IsInProgress=true")["Items"]
                      if row.get("Name") == TITLE and row.get("TimerId")), None),
        "The synthetic tuner did not produce an active Jellyfin recording.",
    )


def authorize_viewer(administrator, address):
    password = secrets.token_urlsafe(18)
    account = administrator.request("/Users/New", "POST", {"Name": "dvr-viewer", "Password": password})
    policy = administrator.request("/Users/" + account["Id"])["Policy"]
    policy.update(IsAdministrator=False, EnableLiveTvAccess=True, EnableLiveTvManagement=False)
    administrator.request("/Users/" + account["Id"] + "/Policy", "POST", policy)
    viewer = DVR["Jellyfin"](address)
    signed_in = viewer.request("/Users/AuthenticateByName", "POST", {"Username": "dvr-viewer", "Pw": password})
    if signed_in["User"]["Policy"]["IsAdministrator"]:
        raise RuntimeError("The fixture must play under an ordinary viewer.")
    token = signed_in["AccessToken"]
    viewer.authorization += ', Token="' + token + '"'
    return viewer, signed_in["User"]["Id"], password, token


def growing_source(viewer, user, item):
    query = urlencode({"UserId": user})
    item_id = item["Id"]
    timer_id = item["TimerId"]
    detail = viewer.request(f"/LiveTv/Recordings/{item_id}?{query}")
    timer = viewer.request(f"/LiveTv/Timers/{timer_id}?{query}")
    if (detail["Id"] != item_id or detail["Status"] != "InProgress" or detail["PlayAccess"] != "Full"
            or detail["TimerId"] != timer_id or timer["Id"] != timer_id or timer["Status"] != "InProgress"
            or [source["Id"] for source in detail["MediaSources"]] != [item_id]):
        raise RuntimeError("The viewer did not receive the exact active recording, file and timer.")
    payload = {
        "UserId": user, "EnableDirectPlay": False, "EnableDirectStream": False, "EnableTranscoding": True,
        "AutoOpenLiveStream": False, "DeviceProfile": {"TranscodingProfiles": [
            {"Type": "Video", "Container": "ts", "Protocol": "hls", "Context": "Streaming",
             "VideoCodec": "h264", "AudioCodec": "aac", "SegmentLength": 3, "MinSegments": 1},
        ]},
    }
    path = f"/Items/{item_id}/PlaybackInfo?{query}"
    pinned = viewer.request(path + "&mediaSourceId=" + item_id, "POST", dict(payload, MediaSourceId=item_id))
    if pinned.get("ErrorCode") != "NoCompatibleStream" or pinned["MediaSources"]:
        raise RuntimeError("Stock Jellyfin accepted the cached file identity for an active recording.")
    selected = viewer.request(path, "POST", payload)
    sources = selected["MediaSources"]
    if (len(sources) != 1 or sources[0]["Id"] == item_id or not sources[0].get("IsInfiniteStream")
            or not sources[0].get("TranscodingUrl") or sources[0].get("RequiresOpening")):
        raise RuntimeError("Stock Jellyfin did not offer the distinct growing HLS recording source.")
    source = sources[0]

    def manifest(url):
        request = Request(url, headers={"Authorization": viewer.authorization})
        with urlopen(request, timeout=25) as result:
            return result.read().decode()

    master = viewer.address + source["TranscodingUrl"]
    media = urljoin(master, next(line for line in manifest(master).splitlines() if line and not line.startswith("#")))

    def segment_count():
        playlist = manifest(media)
        if "#EXT-X-ENDLIST" in playlist:
            raise RuntimeError("The recording playlist ended before the live verification.")
        return sum(line.startswith("#EXTINF:") for line in playlist.splitlines())

    first = segment_count()
    later = wait_for(lambda: count if (count := segment_count()) > first else None,
                     "Stock Jellyfin did not append new segments to the recording playlist.", attempts=18)
    print(f"Verified the exact ordinary-viewer recording and timer. The stock HLS playlist grew from {first} to {later} segments.", flush=True)
    return source["Id"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="The booted simulator identifier.")
    parser.add_argument("--appletv", action="store_true", help="Exercise the Apple TV Siri Remote flow.")
    parser.add_argument("--xctestrun", type=Path, help="Use the existing signed test build.")
    parser.add_argument("--result-bundle", required=True, type=Path)
    parser.add_argument("--derived-data", type=Path)
    options = parser.parse_args()
    result = options.result_bundle.resolve()
    if result.exists():
        parser.error("--result-bundle must point to a new .xcresult path.")
    network = "moonfin-active-dvr-" + secrets.token_hex(6)
    with ExitStack() as cleanup:
        root = Path(cleanup.enter_context(tempfile.TemporaryDirectory(prefix="moonfin-active-dvr-")))
        for folder in ("media", "config", "cache"):
            (root / folder).mkdir()
        prepare_media(root / "media")
        docker("network", "create", network)
        cleanup.callback(docker, "network", "rm", network)
        tuner = docker("run", "--detach", "--rm", "--network", network, "--network-alias", "tuner",
                       "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                       "python:3.11-slim", "python", "-c", TUNER)
        cleanup.callback(docker, "stop", tuner)
        jellyfin = docker("run", "--detach", "--rm", "--network", network, "--publish", "127.0.0.1::8096",
                          "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                          "--mount", f"type=bind,source={root / 'config'},target=/config",
                          "--mount", f"type=bind,source={root / 'cache'},target=/cache",
                          "ghcr.io/jellyfin/jellyfin:12.4")
        cleanup.callback(docker, "stop", jellyfin)
        address = "http://" + docker("port", jellyfin, "8096/tcp")
        administrator = DVR["Jellyfin"](address)
        admin = DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
        print("Stock Jellyfin " + administrator.request("/System/Info/Public")["Version"], flush=True)
        item = start_recording(administrator, admin)
        viewer, user, password, token = authorize_viewer(administrator, address)
        source = growing_source(viewer, user, item)
        tuner_opens = docker("logs", tuner).count("Opened tuner channel")
        if not tuner_opens:
            raise RuntimeError("The exact recording did not open its tuner.")
        environment = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_ACTIVE_DVR_" + key: value for key, value in {
                "URL": address, "PASSWORD": password, "USER_ID": user, "ITEM": item["Id"], "TIMER": item["TimerId"],
                "SOURCE": source, "AUTHORIZATION": viewer.authorization,
                "TOKEN": token,
            }.items()
        })
        if options.xctestrun:
            command = ["xcodebuild", "test-without-building", "-xctestrun", str(options.xctestrun.resolve())]
        else:
            scheme = "MoonfinNativeTV" if options.appletv else "MoonfinNative"
            command = [
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                "-derivedDataPath", str(options.derived_data or root / "DerivedData"),
                "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
            ]
        tests = [TV_SEED, TV_TEST] if options.appletv else [TEST]
        subprocess.run(command + [
            "-destination", "id=" + options.device, "-parallel-testing-enabled", "NO",
            *("-only-testing:" + test for test in tests), "-resultBundlePath", str(result),
        ], env=environment, check=True)
        if docker("logs", tuner).count("Opened tuner channel") != tuner_opens:
            raise RuntimeError("Playing the growing DVR recording opened another tuner stream.")
        timer_id = item["TimerId"]
        timer = viewer.request(f"/LiveTv/Timers/{timer_id}?" + urlencode({"UserId": user}))
        if timer["Id"] != timer_id or timer["Status"] != "InProgress":
            raise RuntimeError("The exact recording timer was no longer active after playback.")
        print(f"The recording timer is still active. Tuner requests remained at {tuner_opens}.", flush=True)
    print(f"Live growing Jellyfin recording result: {result}")


if __name__ == "__main__":
    main()
