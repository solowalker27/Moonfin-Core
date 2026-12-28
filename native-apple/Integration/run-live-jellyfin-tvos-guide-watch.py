#!/usr/bin/env python3
"""Verify stock Jellyfin recordings opened from the Apple TV or iPhone live Guide."""

import argparse
from contextlib import ExitStack, closing
from datetime import datetime, timedelta, timezone
from http.client import HTTPConnection
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path, PurePosixPath
import runpy
import secrets
import subprocess
from threading import Event, Lock, Thread
from urllib.parse import parse_qs, urlencode, urlsplit
import xml.etree.ElementTree as ET


NATIVE = Path(__file__).resolve().parents[1]
ACTIVE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-active-recording.py"))
REWIND = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-live-rewind.py"))
DVR = ACTIVE["DVR"]
TITLE = "Guide Archive Fixture"
LIVE_TITLE = "Guide Live Fixture"


def prepare_media(media, archive_seconds=65):
    ACTIVE["prepare_media"](media)
    guide_file = media / "guide.xml"
    guide = ET.parse(guide_file)
    old = guide.find("programme")
    filing = datetime.now(timezone.utc) + timedelta(seconds=archive_seconds)
    date = "%Y%m%d%H%M%S +0000"
    old.set("stop", filing.strftime(date))
    old.find("title").text = TITLE
    live = ET.SubElement(guide.getroot(), "programme", {
        "start": filing.strftime(date), "stop": (filing + timedelta(minutes=25)).strftime(date),
        "channel": old.get("channel"),
    })
    ET.SubElement(live, "title").text = LIVE_TITLE
    guide.write(guide_file, encoding="utf-8", xml_declaration=True)


def completed_recording(administrator, admin_id, viewer, viewer_id, *, programme_title=TITLE, episode_title=None):
    ACTIVE["configure_guide"](administrator)
    query = urlencode({"UserId": admin_id})
    program = ACTIVE["wait_for"](
        lambda: next((row for row in administrator.request("/LiveTv/Programs?" + query)["Items"]
                      if row.get("Name") == programme_title), None),
        "Jellyfin did not import the authored archive airing.",
    )
    timer = administrator.request("/LiveTv/Timers/Defaults?" + urlencode({"ProgramId": program["Id"]}))
    timer.update(PrePaddingSeconds=0, PostPaddingSeconds=0, IsPrePaddingRequired=False, IsPostPaddingRequired=False)
    administrator.request("/LiveTv/Timers", "POST", timer)
    viewer_query = urlencode({"UserId": viewer_id})
    active_recording_id = None
    names = {programme_title, episode_title or programme_title}

    def completed():
        nonlocal active_recording_id
        rows = viewer.request("/LiveTv/Recordings?" + viewer_query)["Items"]
        candidate = next((item for item in rows if item.get("Name") in names
                          and (active_recording_id is None or item.get("Id") == active_recording_id)), None)
        if not candidate:
            return None
        detail = viewer.request(f"/LiveTv/Recordings/{candidate['Id']}?" + viewer_query)
        if detail.get("Status") == "InProgress" and detail.get("TimerId"):
            active_recording_id = detail["Id"]
        # A completed episode can use its own title after the recording loses its timer.
        if active_recording_id == detail["Id"] and detail.get("Status") in (None, "Completed") and not detail.get("TimerId"):
            if (detail.get("RunTimeTicks") or 0) >= 120_000_000:
                return detail
        return None

    recording = ACTIVE["wait_for"](completed, "The tuner did not produce the exact completed recording.", attempts=95)
    if recording.get("ChannelId") and recording["ChannelId"] != program["ChannelId"]:
        raise RuntimeError("The completed recording did not belong to the authored channel.")
    return recording, program["ChannelId"]


class GrowingRecording:
    def __init__(self, root, viewer, user, item):
        self.viewer = viewer
        self.query = urlencode({"UserId": user})
        self.timer_id = item["TimerId"]
        self.detail = viewer.request(f"/LiveTv/Recordings/{item['Id']}?{self.query}")
        self.source = ACTIVE["growing_source"](viewer, user, item)
        recorded_path = PurePosixPath(self.detail["Path"])
        relative_path = recorded_path.relative_to("/config")
        self.file = root / "config" / relative_path
        if not self.file.is_file():
            raise RuntimeError("The authorized recording does not have a growing stock media file.")

    def snapshot(self):
        timer = self.viewer.request(f"/LiveTv/Timers/{self.timer_id}?{self.query}")
        return {"id": timer["Id"], "status": timer["Status"], "channel": timer["ChannelId"],
                "bytes": self.file.stat().st_size}


class WatchRelay(REWIND["RewindRelay"]):
    def authorized(self, query):
        authorization = self.headers.get("Authorization", "")
        return any(f'Token="{token}"' in authorization or query.get("api_key") == token
                   for token in self.server.tokens)

    def append(self, event):
        with self.server.lock:
            self.server.receipt["events"].append(event)

    def exchange(self):
        route = urlsplit(self.path)
        if route.path == "/fixture/state" and self.headers.get("X-Moonfin-Fixture-Key") == self.server.fixture_key:
            opens = ACTIVE["docker"]("logs", self.server.tuner_container).count("Opened tuner channel")
            timer = self.server.growing.snapshot() if self.server.growing else None
            with self.server.lock:
                self.server.receipt["tunerOpens"] = opens
                if timer:
                    self.server.receipt["recordingTimer"] = timer
        if self.command == "POST" and route.path == "/Sessions/Playing/Stopped":
            return self.stop_playback(route)
        return super().exchange()

    def stop_playback(self, route):
        server = self.server
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        report = json.loads(body)
        query = {name.lower(): values[0] for name, values in parse_qs(route.query).items()}
        old = report.get("ItemId") == server.receipt["channel"]
        headers = {name: value for name, value in self.headers.items()
                   if name.lower() not in {"connection", "host", "accept-encoding"}}
        if old:
            self.append({"phase": "stopPending", "item": report.get("ItemId"), "session": report.get("PlaySessionId"),
                         "source": report.get("MediaSourceId"), "authorized": self.authorized(query)})
            if not server.released.wait(35):
                return self.reply(503)
            if server.refuse:
                headers = {name: value for name, value in headers.items() if name.lower() != "authorization"}
        with closing(HTTPConnection(server.upstream.hostname, server.upstream.port, timeout=20)) as upstream:
            upstream.request(self.command, self.path, body, headers)
            response = upstream.getresponse()
            payload = response.read()
        self.observe_response(route.path, query, body, response.status)
        try:
            return self.reply(response.status, payload, response.getheader("Content-Type", "application/json"))
        except (BrokenPipeError, ConnectionResetError):
            return None

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path)
        parts = route.path.strip("/").split("/")
        query = {name.lower(): values[0] for name, values in parse_qs(route.query).items()}
        if self.server.iphone and route.path.lower() == "/users/authenticatebyname" and status == 200:
            authentication = json.loads(body)
            if authentication["User"]["Id"] == self.server.viewer_id:
                with self.server.lock:
                    self.server.tokens.add(authentication["AccessToken"])
        if self.server.iphone and self.command == "GET" and route.path.lower() == "/livetv/recordings" and status == 200:
            self.append({"phase": "recordingsList", "viewer": query.get("userid"), "status": status,
                         "authorized": self.authorized(query),
                         "recordings": [item.get("Id") for item in json.loads(body).get("Items", [])]})
        if len(parts) == 3 and parts[0] == "Items" and parts[2] == "PlaybackInfo" and status == 200:
            data = json.loads(body)
            event = {"phase": "negotiate", "item": parts[1], "session": data.get("PlaySessionId"),
                     "source": query.get("mediasourceid"), "errorCode": data.get("ErrorCode"),
                     "status": status, "authorized": self.authorized(query)}
            if self.server.iphone and parts[1] == self.server.receipt["recording"]:
                event["sources"] = [source["Id"] for source in data.get("MediaSources", []) if source.get("Id")]
            self.append(event)
        elif len(parts) == 3 and parts[0].lower() == "livetv" and parts[1].lower() == "recordings":
            self.append({"phase": "recording", "item": parts[2], "viewer": query.get("userid"),
                         "status": status, "authorized": self.authorized(query)})
        elif len(parts) >= 3 and parts[0].lower() == "videos" and status in (200, 206):
            item = parts[1]
            recording = self.server.receipt["recording"]
            if item.replace("-", "").lower() == recording.lower() or query.get("mediasourceid") == recording:
                self.append({"phase": "recordingMedia", "item": recording, "status": status,
                             "source": query.get("mediasourceid"), "session": query.get("playsessionid"),
                             "authorized": self.authorized(query)})
        return super().reply(status, body, content_type, headers)

    do_GET = do_POST = do_HEAD = do_DELETE = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device")
    parser.add_argument("--iphone", action="store_true", help="Open Saved Recordings from an iPhone live Guide.")
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--xctestrun-dir", type=Path, help="Wait for a signed build-for-testing in this directory.")
    parser.add_argument("--result-bundle", type=Path)
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--case", choices=("accept", "refuse", "close", "retune"), default="accept")
    parser.add_argument("--active", action="store_true", help="Keep the exact tuner recording in progress.")
    options = parser.parse_args()
    if options.iphone and (options.active or options.case not in ("accept", "refuse", "close")):
        parser.error("The iPhone workflow uses a completed recording.")
    if options.active and options.case == "close":
        parser.error("--case close uses the completed recording")
    if not options.active and options.case == "retune":
        parser.error("--case retune requires --active")
    if options.device and ((options.derived_data is None and options.xctestrun_dir is None) or options.result_bundle is None):
        parser.error("--device requires --result-bundle and --derived-data or --xctestrun-dir")

    with ExitStack() as cleanup:
        prepare = ACTIVE["prepare_media"] if options.active else prepare_media
        if options.iphone:
            prepare = lambda media: prepare_media(media, archive_seconds=50)
        root, tuner, address = ACTIVE["stock_dvr_server"](cleanup, prepare)
        administrator = DVR["Jellyfin"](address)
        admin_id = DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
        viewer, user, password, token = ACTIVE["authorize_viewer"](administrator, address)
        growing = None
        if options.active:
            item = ACTIVE["start_recording"](administrator, admin_id)
            growing = GrowingRecording(root, viewer, user, item)
            recording = growing.detail
            timer = growing.snapshot()
            channel = timer["channel"]
        else:
            recording, channel = completed_recording(administrator, admin_id, viewer, user)
        stock = {"version": administrator.request("/System/Info/Public")["Version"], "channel": channel,
                 "recording": recording["Id"], "recordingTitle": recording["Name"], "viewer": user,
                 "runtime": recording.get("RunTimeTicks"), "recordedTunerOpens": ACTIVE["docker"]("logs", tuner).count("Opened tuner channel")}
        if options.iphone:
            source_path = PurePosixPath(recording["Path"]).relative_to("/config")
            media_file = root / "config" / source_path
            if recording.get("PlayAccess") != "Full" or not media_file.is_file() or not media_file.stat().st_size:
                raise RuntimeError("The ordinary viewer cannot play the exact completed tuner file.")
            stock["recordingBytes"] = media_file.stat().st_size
        if growing:
            stock.update(growingSource=growing.source, initialTimer=timer, recordingTimer=timer)
        print(json.dumps(stock), flush=True)
        if not options.device:
            options.receipt.write_text(json.dumps(stock, indent=2) + "\n")
            return 0
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), WatchRelay))
        relay.upstream = urlsplit(address)
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.lock = Lock()
        relay.released = Event()
        relay.tokens = {token}
        relay.viewer_id = user
        relay.playback_info = True
        relay.refuse = options.case == "refuse"
        relay.tuner_container = tuner
        relay.growing = growing
        relay.iphone = options.iphone
        relay.receipt = {**stock, "events": [], "sources": [], "requests": [], "windowSeconds": 0,
                         "sawShortWindow": False, "recordingWrites": 0, "tunerOpens": stock["recordedTunerOpens"]}
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(REWIND["stop_relay"], relay, thread)
        scenario = ("active-" if growing else "") + options.case
        env = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_ACTIVE_DVR_URL": f"http://127.0.0.1:{relay.server_port}",
            "TEST_RUNNER_MOONFIN_ACTIVE_DVR_USER_ID": user,
            "TEST_RUNNER_MOONFIN_ACTIVE_DVR_TOKEN": token,
            "TEST_RUNNER_MOONFIN_STOCK_GUIDE_WATCH_KEY": relay.fixture_key,
            "TEST_RUNNER_MOONFIN_STOCK_GUIDE_WATCH_CASE": scenario,
        })
        tests = {
            "accept": "testAppleTVGuideWatchesTheExactCompletedStockRecordingAfterStop",
            "refuse": "testAppleTVGuideWatchKeepsTheOriginalStockTunerOnRefusedStop",
            "close": "testAppleTVGuideWatchReleasesTheStockTunerOnceWhenClosedDuringStop",
            "active-accept": "testAppleTVGuideWatchesTheExactGrowingStockRecordingAfterStop",
            "active-refuse": "testAppleTVGuideKeepsTheGrowingStockRecordingOnRefusedStop",
            "active-retune": "testAppleTVGuideDeliberatelyRetunesTheSameStockChannelAfterWatch",
        }
        scheme = "MoonfinNative" if options.iphone else "MoonfinNativeTV"
        tests_to_run = [
            "-only-testing:" + ACTIVE["TV_SEED"],
            "-only-testing:MoonfinNativeTVUITests/LiveTVChannelPickerUITests/" + tests[scenario],
        ]
        if options.iphone:
            env["TEST_RUNNER_MOONFIN_IPHONE_GUIDE_RECORDINGS_PASSWORD"] = password
            tests_to_run = ["-only-testing:MoonfinNativeUITests/LiveTVChannelPickerUITests/testStockIPhoneGuideOpensSavedRecordings"]
        command = ["xcodebuild"]
        if options.xctestrun_dir:
            run_file = ACTIVE["wait_for"](lambda: next(iter(options.xctestrun_dir.glob(scheme + "_*.xctestrun")), None),
                                         "The signed simulator test build did not become available.", attempts=240)
            command += ["test-without-building", "-xctestrun", str(run_file.resolve())]
        else:
            command += ["test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                        "-derivedDataPath", str(options.derived_data), "-jobs", "3", "CODE_SIGN_IDENTITY=-",
                        "COMPILER_INDEX_STORE_ENABLE=NO"]
        try:
            return subprocess.run(command + [
                "-destination", "id=" + options.device, "-resultBundlePath", str(options.result_bundle),
                "-parallel-testing-enabled", "NO",
                *tests_to_run,
            ], env=env).returncode
        finally:
            if growing:
                relay.receipt["finalTimer"] = growing.snapshot()
            options.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")


if __name__ == "__main__":
    raise SystemExit(main())
