#!/usr/bin/env python3
"""Verify native Watch playback for a recording still being written by stock Jellyfin."""

import argparse
from contextlib import ExitStack
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from threading import Event, Lock, Thread
from time import monotonic, sleep
from urllib.parse import parse_qs, urlencode, urljoin, urlsplit
from urllib.request import Request, urlopen
import os
import re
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
CANCEL_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
               "testSiriRemoteCancelsOnlyTheExactStockJellyfinCurrentRecording")
CANCEL_TRANSPORT_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
                         "testSiriRemoteCancelsTheStockRecordingFromTheFullscreenLiveTransport")
DECOY_TITLE = "Future DVR Decoy"
TITLE = "Growing DVR Fixture"
TUNER = """from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Event, Lock, Thread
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


def configure_guide(administrator, *, tuner_count=1):
    administrator.request("/LiveTv/TunerHosts", "POST", {
        "Type": "m3u", "Url": "/media/tuner.m3u", "FriendlyName": "Synthetic tuner", "TunerCount": tuner_count,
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


def start_recording(administrator, user, *, title=TITLE):
    configure_guide(administrator)
    query = urlencode({"UserId": user})
    program = wait_for(
        lambda: next((row for row in administrator.request("/LiveTv/Programs?" + query)["Items"]
                      if row.get("Name") == title), None),
        "Stock Jellyfin did not find the current synthetic program.",
    )
    timer = administrator.request("/LiveTv/Timers/Defaults?" + urlencode({"ProgramId": program["Id"]}))
    timer.update(PrePaddingSeconds=0, PostPaddingSeconds=0)
    administrator.request("/LiveTv/Timers", "POST", timer)
    return wait_for(
        lambda: next((row for row in administrator.request("/LiveTv/Recordings?" + query + "&IsInProgress=true")["Items"]
                      if row.get("Name") == title and row.get("TimerId")), None),
        "The synthetic tuner did not produce an active Jellyfin recording.",
    )


def authorize_viewer(administrator, address, can_manage=False, name="dvr-viewer"):
    password = secrets.token_urlsafe(18)
    account = administrator.request("/Users/New", "POST", {"Name": name, "Password": password})
    policy = administrator.request("/Users/" + account["Id"])["Policy"]
    policy.update(IsAdministrator=False, EnableLiveTvAccess=True, EnableLiveTvManagement=can_manage)
    administrator.request("/Users/" + account["Id"] + "/Policy", "POST", policy)
    viewer = DVR["Jellyfin"](address)
    signed_in = viewer.request("/Users/AuthenticateByName", "POST", {"Username": name, "Pw": password})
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


def add_decoy_airing(media):
    playlist = media / "tuner.m3u"
    with playlist.open("a") as output:
        output.write('#EXTINF:-1 tvg-id="decoy" tvg-name="Decoy DVR Channel",Decoy DVR Channel\n'
                     'http://tuner:8080/decoy.ts\n')
    guide = ET.parse(media / "guide.xml")
    channel = ET.SubElement(guide.getroot(), "channel", id="decoy")
    ET.SubElement(channel, "display-name").text = "Decoy DVR Channel"
    start = datetime.now(timezone.utc) + timedelta(minutes=30)
    airing = ET.SubElement(guide.getroot(), "programme", channel="decoy",
                           start=start.strftime("%Y%m%d%H%M%S +0000"),
                           stop=(start + timedelta(minutes=4)).strftime("%Y%m%d%H%M%S +0000"))
    ET.SubElement(airing, "title").text = DECOY_TITLE
    guide.write(media / "guide.xml", encoding="utf-8", xml_declaration=True)


def schedule_decoy(administrator, user):
    channels = administrator.request("/LiveTv/Channels?" + urlencode({"UserId": user}))["Items"]
    channel, = [item["Id"] for item in channels if item["Name"] == "Decoy DVR Channel"]
    query = urlencode({"UserId": user, "ChannelIds": channel,
                       "MaxStartDate": (datetime.now(timezone.utc) + timedelta(hours=1)).isoformat()})
    program = wait_for(
        lambda: next((item for item in administrator.request("/LiveTv/Programs?" + query)["Items"]
                      if item.get("Name") == DECOY_TITLE), None),
        "Stock Jellyfin did not import the future airing for the separate channel.",
    )
    timer = administrator.request("/LiveTv/Timers/Defaults?" + urlencode({"ProgramId": program["Id"]}))
    timer.update(PrePaddingSeconds=0, PostPaddingSeconds=0)
    administrator.request("/LiveTv/Timers", "POST", timer)
    return wait_for(
        lambda: next((entry for entry in administrator.request("/LiveTv/Timers")["Items"]
                      if entry.get("ProgramId") == program["Id"] and entry["Status"] == "New"), None),
        "Stock Jellyfin did not confirm the separate channel’s future timer.",
    )


def run_current_cancellation(options, cleanup, root, address, tuner, viewer, user, token, item, decoy, result):
    library = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
    timer = item["TimerId"]
    expected = viewer.request("/LiveTv/Timers/" + timer)
    if (expected["Status"] != "InProgress" or expected["ChannelId"] == decoy["ChannelId"]
            or viewer.request("/LiveTv/Timers/" + decoy["Id"])["Status"] != "New"):
        raise RuntimeError("The ordinary DVR viewer must see the active timer and the separate future timer.")

    class CancellationRelay(library["LibraryRelay"]):
        def catalog_rejection(self, path, query):
            return None

        def reply(self, status, body=b"", content_type="application/json", headers=None):
            endpoint = urlsplit(self.path)
            route = endpoint.path.lower()
            query = {key.lower(): values[0] for key, values in parse_qs(endpoint.query).items()}
            event = None
            if self.command == "GET" and route == "/livetv/programs" and status == 200:
                data = json.loads(body)
                if any(row.get("Id") == expected["ProgramId"] for row in data["Items"]):
                    event = {"kind": "airing", "target": query.get("channelids"), "viewer": query.get("userid")}
            if self.command == "GET" and route == "/livetv/timers" and status == 200:
                statuses = {row["Id"]: row["Status"] for row in json.loads(body)["Items"]}
                event = {"kind": "timers", "viewer": query.get("userid"),
                         "currentTimer": statuses.get(timer), "decoyTimer": statuses.get(decoy["Id"])}
            if self.command in {"DELETE", "POST"} and (route.startswith("/livetv/timers") or route.startswith("/livetv/seriestimers")):
                event = {"kind": "write", "target": endpoint.path.rsplit("/", 1)[-1], "method": self.command}
            if route == "/livestreams/close":
                event = {"kind": "close", "stream": query.get("livestreamid")}
            if event is not None:
                self.record(event, status)
            return super().reply(status, body, content_type, headers)

        def observe_response(self, path, query, body, status):
            phases = {"/Sessions/Playing": "start", "/Sessions/Playing/Progress": "progress",
                      "/Sessions/Playing/Stopped": "stop"}
            if path not in phases:
                return
            report = json.loads(body)
            self.record({"kind": phases[path], "target": report.get("ItemId"), "session": report.get("PlaySessionId"),
                         "stream": report.get("LiveStreamId"), "ticks": report.get("PositionTicks"),
                         "canSeek": report.get("CanSeek")}, status)

        def record(self, event, status):
            authorization = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
            with self.server.lock:
                self.server.receipt["events"].append(dict(event, status=status, authorized=bool(
                    authorization and authorization[1] in self.server.tokens)))

        do_DELETE = library["LibraryRelay"].exchange

    relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), CancellationRelay))
    relay.upstream = urlsplit(address)
    relay.fixture_key = secrets.token_urlsafe(24)
    relay.lock = Lock()
    relay.released = Event()
    relay.tokens = {token}
    relay.viewer_id = user
    relay.receipt = {"events": []}
    thread = Thread(target=relay.serve_forever, daemon=True)
    thread.start()
    cleanup.callback(thread.join)
    cleanup.callback(relay.shutdown)
    environment = dict(os.environ, **{
        "TEST_RUNNER_MOONFIN_ACTIVE_DVR_" + key: value for key, value in {
            "URL": f"http://127.0.0.1:{relay.server_port}", "USER_ID": user, "TOKEN": token,
            "CANCEL_KEY": relay.fixture_key, "CANCEL_TIMER": timer, "CANCEL_CHANNEL": expected["ChannelId"],
        }.items()
    })
    tests = [TV_SEED, CANCEL_TRANSPORT_TEST if options.fullscreen else CANCEL_TEST]
    if options.xctestrun:
        command = ["xcodebuild", "test-without-building", "-xctestrun", str(options.xctestrun.resolve())]
    else:
        command = ["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                   "-scheme", "MoonfinNativeTV", "-derivedDataPath", str(options.derived_data or root / "DerivedData"),
                   "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO"]
    initial_opens = docker("logs", tuner).count("Opened tuner channel")
    try:
        subprocess.run(command + ["-destination", "id=" + options.device, "-parallel-testing-enabled", "NO",
                                  *("-only-testing:" + test for test in tests), "-resultBundlePath", str(result)],
                       env=environment, check=True)
        summary = json.loads(subprocess.check_output([
            "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result),
        ]))
        assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
        timers = {entry["Id"]: entry["Status"] for entry in viewer.request("/LiveTv/Timers")["Items"]}
        assert timers.get(timer) in {None, "Cancelled"}
        assert timers[decoy["Id"]] == "New"
        assert initial_opens <= docker("logs", tuner).count("Opened tuner channel") <= initial_opens + 1
        print("The ordinary viewer confirmed the exact canceled timer and the unchanged future timer.", flush=True)
    finally:
        with relay.lock:
            print(json.dumps(relay.receipt, sort_keys=True), flush=True)
        print(json.dumps({"initialTunerOpens": initial_opens,
                          "finalTunerOpens": docker("logs", tuner).count("Opened tuner channel")}), flush=True)


def stock_dvr_server(cleanup, prepare, *, tuner_script=TUNER):
    network = "moonfin-active-dvr-" + secrets.token_hex(6)
    root = Path(cleanup.enter_context(tempfile.TemporaryDirectory(prefix="moonfin-active-dvr-")))
    for folder in ("media", "config", "cache"):
        (root / folder).mkdir()
    prepare(root / "media")
    docker("network", "create", network)
    cleanup.callback(docker, "network", "rm", network)
    tuner = docker("run", "--detach", "--rm", "--network", network, "--network-alias", "tuner",
                   "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                   "python:3.11-slim", "python", "-c", tuner_script)
    cleanup.callback(docker, "stop", tuner)
    jellyfin = docker("run", "--detach", "--rm", "--network", network, "--publish", "127.0.0.1::8096",
                      "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                      "--mount", f"type=bind,source={root / 'config'},target=/config",
                      "--mount", f"type=bind,source={root / 'cache'},target=/cache",
                      "ghcr.io/jellyfin/jellyfin:12.4")
    cleanup.callback(docker, "stop", jellyfin)
    address = "http://" + docker("port", jellyfin, "8096/tcp")
    return root, tuner, address


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="The booted simulator identifier.")
    parser.add_argument("--appletv", action="store_true", help="Exercise the Apple TV Siri Remote flow.")
    parser.add_argument("--cancel-current", action="store_true", help="Exercise cancellation from the Apple TV live player.")
    parser.add_argument("--fullscreen", action="store_true", help="Exercise the direct live transport recording action.")
    parser.add_argument("--xctestrun", type=Path, help="Use the existing signed test build.")
    parser.add_argument("--result-bundle", required=True, type=Path)
    parser.add_argument("--derived-data", type=Path)
    options = parser.parse_args()
    if options.cancel_current and not options.appletv:
        parser.error("--cancel-current requires --appletv.")
    if options.fullscreen and not options.cancel_current:
        parser.error("--fullscreen requires --cancel-current.")
    result = options.result_bundle.resolve()
    if result.exists():
        parser.error("--result-bundle must point to a new .xcresult path.")
    def prepare(media):
        prepare_media(media)
        if options.cancel_current:
            add_decoy_airing(media)

    with ExitStack() as cleanup:
        root, tuner, address = stock_dvr_server(cleanup, prepare)
        administrator = DVR["Jellyfin"](address)
        admin = DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
        print("Stock Jellyfin " + administrator.request("/System/Info/Public")["Version"], flush=True)
        item = start_recording(administrator, admin)
        viewer, user, password, token = authorize_viewer(administrator, address, options.cancel_current)
        if options.cancel_current:
            decoy = schedule_decoy(administrator, admin)
            run_current_cancellation(options, cleanup, root, address, tuner, viewer, user, token, item, decoy, result)
            return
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
