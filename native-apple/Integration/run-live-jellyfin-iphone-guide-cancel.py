#!/usr/bin/env python3
"""Verify standalone Apple Guide cancellation of exact real Jellyfin timers."""

import argparse
from contextlib import ExitStack
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import subprocess
from threading import Lock, Thread
from urllib.parse import urlencode, urlsplit
import xml.etree.ElementTree as ET


NATIVE = Path(__file__).resolve().parents[1]
ACTIVE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-active-recording.py"))
DVR = ACTIVE["DVR"]
BROWSE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
UI_TEST = ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
           "testStockJellyfinStandaloneGuideCancelsOnlyTheSelectedActiveAndFutureTimer")
TV_UI_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
              "testSiriRemoteStandaloneGuideCancelsOnlyTheSelectedStockActiveAndFutureTimer")
NEIGHBOR = "Later DVR Neighbor"


def prepare_guide(media):
    ACTIVE["prepare_media"](media)
    ACTIVE["add_decoy_airing"](media)
    guide = ET.parse(media / "guide.xml")
    start = datetime.now(timezone.utc) + timedelta(minutes=52)
    airing = ET.SubElement(guide.getroot(), "programme", channel="decoy",
                           start=start.strftime("%Y%m%d%H%M%S +0000"),
                           stop=(start + timedelta(minutes=15)).strftime("%Y%m%d%H%M%S +0000"))
    ET.SubElement(airing, "title").text = NEIGHBOR
    guide.write(media / "guide.xml", encoding="utf-8", xml_declaration=True)


def arrange(admin, admin_id, viewer, viewer_id, active):
    future = ACTIVE["schedule_decoy"](admin, admin_id)
    query = urlencode({"UserId": admin_id, "ChannelIds": future["ChannelId"]})
    (program,) = [item for item in admin.request("/LiveTv/Programs?" + query)["Items"] if item["Name"] == NEIGHBOR]
    defaults = admin.request("/LiveTv/Timers/Defaults?" + urlencode({"ProgramId": program["Id"]}))
    admin.request("/LiveTv/Timers", "POST", {**defaults, "PrePaddingSeconds": 0, "PostPaddingSeconds": 0})
    (neighbor,) = [timer for timer in admin.request("/LiveTv/Timers")["Items"] if timer["ProgramId"] == program["Id"]]
    timers = {"active": active["TimerId"], "future": future["Id"], "neighbor": neighbor["Id"]}
    viewer_query = "?" + urlencode({"UserId": viewer_id})
    channels = {item["Id"]: item["Name"] for item in viewer.request("/LiveTv/Channels" + viewer_query)["Items"]}
    stock = {}
    for key, timer_id in timers.items():
        timer = viewer.request("/LiveTv/Timers/" + timer_id)
        program_id = timer["ProgramId"]
        airing = viewer.request("/LiveTv/Programs/" + program_id + viewer_query)
        expected = "InProgress" if key == "active" else "New"
        assert timer["Status"] == expected and airing.get("TimerId") == timer_id, (key, timer["Status"], airing.get("TimerId"))
        assert (timer["ChannelId"], timer["StartDate"]) == (airing["ChannelId"], airing["StartDate"]), key
        stock[key] = {"title": airing["Name"], "channel": channels[airing["ChannelId"]],
                      "channelID": airing["ChannelId"], "timer": timer_id, "program": program_id}
    return stock


class GuideCancellationRelay(BROWSE["LibraryRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def do_POST(self):
        if self.path not in {"/fixture/deny-current", "/fixture/allow-current"}:
            return self.exchange()
        if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
            return self.reply(404)
        with self.server.lock:
            self.server.deny_current = self.path.endswith("deny-current")
            snapshot = json.dumps(self.server.receipt)
        return self.reply(200, snapshot.encode())

    do_DELETE = BROWSE["LibraryRelay"].exchange

    def request_rejection(self, path, query, body):
        if path == self.server.current_timer and self.command == "GET" and self.server.deny_current:
            self.observe_response(path, query, body, 403)
            return 403
        if self.command in {"DELETE", "POST", "PUT"} and path.startswith(("/LiveTv/Timers", "/LiveTv/SeriesTimers")):
            if self.command != "DELETE" or path not in self.server.allowed_deletes:
                self.observe_response(path, query, body, 403)
                return 403
        return None

    def observe_response(self, path, query, body, status):
        action = None
        if self.command in {"DELETE", "POST", "PUT"} and path.startswith(("/LiveTv/Timers", "/LiveTv/SeriesTimers")):
            action = "writes"
        elif (path.startswith(("/Sessions/Playing", "/LiveStreams/", "/Videos/"))
              or path.endswith(("/PlaybackInfo", ".m3u8"))):
            action = "playback"
        elif self.command == "GET" and (path == "/Users/Me" or path.startswith(("/LiveTv/Timers/", "/LiveTv/Programs/"))):
            action = "reads"
        if action is None:
            return
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            self.server.receipt[action].append(dict(method=self.command, path=path, status=status,
                                                     authorized=bool(token and token[1] in self.server.tokens)))


def timer_states(viewer, stock):
    values = {item["Id"]: item["Status"] for item in viewer.request("/LiveTv/Timers")["Items"]}
    return {kind: values.get(airing["timer"]) for kind, airing in stock.items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Dedicated simulator identifier.")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    options = parser.parse_args()
    with ExitStack() as cleanup:
        _, tuner, address = ACTIVE["stock_dvr_server"](cleanup, prepare_guide)
        admin = DVR["Jellyfin"](address)
        admin_id = DVR["initialize_server"](admin, secrets.token_urlsafe(18))
        version = admin.request("/System/Info/Public")["Version"]
        active = ACTIVE["start_recording"](admin, admin_id)
        viewer, viewer_id, password, token = ACTIVE["authorize_viewer"](admin, address, can_manage=True)
        stock = arrange(admin, admin_id, viewer, viewer_id, active)
        before = timer_states(viewer, stock)
        assert before == {"active": "InProgress", "future": "New", "neighbor": "New"}
        print("Stock Jellyfin " + version, flush=True)

        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), GuideCancellationRelay))
        relay.upstream = urlsplit(address)
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.lock = Lock()
        relay.tokens = {token}
        relay.viewer_id = viewer_id
        relay.deny_current = False
        relay.allowed_deletes = {"/LiveTv/Timers/" + stock[key]["timer"] for key in ("active", "future")}
        relay.current_timer = "/LiveTv/Timers/" + stock["active"]["timer"]
        relay.receipt = {key: [] for key in ("reads", "writes", "playback")}
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)

        initial_tuner_opens = ACTIVE["docker"]("logs", tuner).count("Opened tuner channel")
        env = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_STANDALONE_DVR_URL": f"http://127.0.0.1:{relay.server_port}",
            "TEST_RUNNER_MOONFIN_STANDALONE_DVR_KEY": relay.fixture_key,
            "TEST_RUNNER_MOONFIN_STANDALONE_DVR_PASSWORD": password,
            "TEST_RUNNER_MOONFIN_STANDALONE_DVR_STOCK": json.dumps(stock),
        })
        scheme, tests = "MoonfinNative", (UI_TEST,)
        if options.platform == "tvos":
            scheme, tests = "MoonfinNativeTV", (ACTIVE["TV_SEED"], TV_UI_TEST)
            env.update({
                "TEST_RUNNER_MOONFIN_ACTIVE_DVR_URL": env["TEST_RUNNER_MOONFIN_STANDALONE_DVR_URL"],
                "TEST_RUNNER_MOONFIN_ACTIVE_DVR_USER_ID": viewer_id,
                "TEST_RUNNER_MOONFIN_ACTIVE_DVR_TOKEN": token,
            })
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                "-destination", "id=" + options.device, "-derivedDataPath", str(options.derived_data.resolve()),
                "-resultBundlePath", str(options.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *("-only-testing:" + test for test in tests),
            ], env=env).returncode
        finally:
            after = timer_states(viewer, stock)
            final_tuner_opens = ACTIVE["docker"]("logs", tuner).count("Opened tuner channel")
            with relay.lock:
                options.receipt.write_text(json.dumps({
                    "version": version, "stock": stock, "before": before, "after": after, **relay.receipt,
                    "initialTunerOpens": initial_tuner_opens, "finalTunerOpens": final_tuner_opens,
                }, indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(options.result_bundle.resolve()),
            ]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
            assert after["active"] in {None, "Cancelled"} and after["future"] in {None, "Cancelled"}
            assert after["neighbor"] == "New"
            assert initial_tuner_opens == final_tuner_opens == 1
            assert not relay.receipt["playback"]
            assert [write["path"] for write in relay.receipt["writes"]] == [
                "/LiveTv/Timers/" + stock[key]["timer"] for key in ("active", "future")
            ]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
