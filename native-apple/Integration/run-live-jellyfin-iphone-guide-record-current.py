#!/usr/bin/env python3
"""Verify standalone Apple Guide Record Now using a stock Jellyfin DVR."""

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
CANCEL = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-guide-cancel.py"))
ACTIVE = CANCEL["ACTIVE"]
DVR = CANCEL["DVR"]
UI_TEST = ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
           "testStockJellyfinStandaloneGuideRecordsAndRefreshesOnlyTheCurrentAiring")
TV_UI_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
              "testSiriRemoteStandaloneGuideRecordsAndRefreshesOnlyTheStockCurrentAiring")


def prepare_guide(media):
    CANCEL["prepare_guide"](media)
    guide = ET.parse(media / "guide.xml")
    current = next(item for item in guide.findall("programme") if item.findtext("title") == ACTIVE["TITLE"])
    now = datetime.now(timezone.utc)
    current.set("start", (now - timedelta(minutes=3)).strftime("%Y%m%d%H%M%S +0000"))
    current.set("stop", (now + timedelta(minutes=24)).strftime("%Y%m%d%H%M%S +0000"))
    guide.write(media / "guide.xml", encoding="utf-8", xml_declaration=True)


def arrange(admin, admin_id, viewer, viewer_id):
    ACTIVE["configure_guide"](admin)
    query = "?" + urlencode({"UserId": viewer_id})

    def program(title):
        return ACTIVE["wait_for"](
            lambda: next((row for row in viewer.request("/LiveTv/Programs" + query)["Items"]
                          if row["Name"] == title), None),
            "Stock Jellyfin did not find " + title,
        )

    current = program(ACTIVE["TITLE"])
    future = ACTIVE["schedule_decoy"](admin, admin_id)
    assert current.get("TimerId") is None and current.get("SeriesTimerId") is None, current["Name"]
    neighbor = program(CANCEL["NEIGHBOR"])
    defaults = admin.request("/LiveTv/Timers/Defaults?" + urlencode({"ProgramId": neighbor["Id"]}))
    admin.request("/LiveTv/Timers", "POST", {**defaults, "PrePaddingSeconds": 0, "PostPaddingSeconds": 0})
    (neighbor_timer,) = [timer for timer in admin.request("/LiveTv/Timers")["Items"] if timer["ProgramId"] == neighbor["Id"]]
    channels = {item["Id"]: item["Name"] for item in viewer.request("/LiveTv/Channels" + query)["Items"]}
    target = {"title": current["Name"], "channel": channels[current["ChannelId"]],
              "program": current["Id"], "channelID": current["ChannelId"], "start": current["StartDate"],
              "end": current["EndDate"]}
    return target, {"future": future["Id"], "neighbor": neighbor_timer["Id"]}


class RecordCurrentRelay(CANCEL["GuideCancellationRelay"]):
    def authorized(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return bool(token and token[1] in self.server.tokens)

    def do_GET(self):
        route = urlsplit(self.path)
        if route.path not in {"/Moonfin/Ping", "/Moonfin/LiveTv/CompleteShowing/Options"}:
            return self.exchange()
        if not self.authorized():
            return self.reply(403)
        if route.path == "/Moonfin/Ping":
            body = {"incompleteRecordingsSupported": True, "extendedCompleteShowingsSupported": True}
        else:
            assert route.query == urlencode({"programId": self.server.target["program"]})
            body = {"canSearch": True}
        return self.reply(200, json.dumps(body).encode())

    def do_POST(self):
        path = urlsplit(self.path).path
        if path != "/Moonfin/LiveTv/CompleteShowing":
            return super().do_POST()
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        program = json.loads(body).get("programId")
        authorized = self.authorized()
        status = 204 if authorized and program == self.server.target["program"] else 403
        with self.server.lock:
            self.server.receipt["laterRequests"].append(
                dict(method=self.command, path=path, program=program, status=status, authorized=authorized)
            )
        return self.reply(status)

    def request_rejection(self, path, query, body):
        if self.command == "GET" and path == self.server.current_program and self.server.deny_current:
            self.observe_response(path, query, body, 403)
            return 403
        if self.command not in {"DELETE", "POST", "PUT"} or not path.startswith(("/LiveTv/Timers", "/LiveTv/SeriesTimers")):
            return None
        values = json.loads(body) if body else {}
        target = self.server.target
        if (self.command == "POST" and path == "/LiveTv/Timers" and self.authorized()
                and (values.get("ProgramId"), values.get("ChannelId"), values.get("StartDate"), values.get("EndDate"))
                == (target["program"], target["channelID"], target["start"], target["end"])):
            return None
        self.observe_response(path, query, body, 403)
        return 403

    def observe_response(self, path, query, body, status):
        action = None
        event = dict(method=self.command, path=path, status=status, authorized=self.authorized())
        if self.command in {"DELETE", "POST", "PUT"} and path.startswith(("/LiveTv/Timers", "/LiveTv/SeriesTimers")):
            action = "writes"
            event["program"] = json.loads(body).get("ProgramId") if body else None
        elif (path.startswith(("/Sessions/Playing", "/LiveStreams/", "/Videos/"))
              or path.endswith(("/PlaybackInfo", ".m3u8"))):
            action = "playback"
        elif self.command == "GET" and (path == "/Users/Me" or path.startswith(("/LiveTv/Timers/", "/LiveTv/Programs/"))):
            action = "reads"
        elif path == "/LiveTv/Programs" and query.get("enableimages") == "false" and "minenddate" in query:
            action = "guide"
        if action is not None:
            with self.server.lock:
                self.server.receipt[action].append(event)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        if status == 200 and urlsplit(self.path).path == self.server.current_program:
            timer = json.loads(body).get("TimerId")
            with self.server.lock:
                event = next(event for event in reversed(self.server.receipt["reads"])
                             if event["path"] == self.server.current_program and event["status"] == 200
                             and "timer" not in event)
                event["timer"] = timer
        return super().reply(status, body, content_type, headers)


def snapshot(viewer, viewer_id, target, neighbors):
    timers = {row["Id"]: row for row in viewer.request("/LiveTv/Timers")["Items"]}
    query = "?" + urlencode({"UserId": viewer_id})
    program = viewer.request("/LiveTv/Programs/" + target["program"] + query)
    matches = [row["Id"] for row in timers.values() if row.get("ProgramId") == target["program"]]
    timer = timers.get(program.get("TimerId"), {})
    recordings = viewer.request("/LiveTv/Recordings" + query + "&IsInProgress=true")["Items"]
    return {
        "matches": matches,
        "timer": program.get("TimerId"),
        "status": timer.get("Status"),
        "exactTimer": bool(timer and (timer["ProgramId"], timer["ChannelId"], timer["StartDate"], timer["EndDate"])
                           == (target["program"], target["channelID"], target["start"], target["end"])),
        "recording": any(row.get("TimerId") == timer.get("Id") and row["Name"] == target["title"]
                         and row.get("Status") == "InProgress" for row in recordings),
        "neighbors": {key: timers[identity]["Status"] for key, identity in neighbors.items()},
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Dedicated simulator identifier.")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with ExitStack() as cleanup:
        _, tuner, address = ACTIVE["stock_dvr_server"](cleanup, prepare_guide)
        admin = DVR["Jellyfin"](address)
        admin_id = DVR["initialize_server"](admin, secrets.token_urlsafe(18))
        version = admin.request("/System/Info/Public")["Version"]
        viewer, viewer_id, password, token = ACTIVE["authorize_viewer"](admin, address, can_manage=True)
        target, neighbors = arrange(admin, admin_id, viewer, viewer_id)
        before = snapshot(viewer, viewer_id, target, neighbors)
        assert before["matches"] == [] and before["timer"] is None and not before["recording"]
        assert before["neighbors"] == {"future": "New", "neighbor": "New"}
        print("Stock Jellyfin " + version, flush=True)

        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), RecordCurrentRelay))
        relay.upstream = urlsplit(address)
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.lock = Lock()
        relay.tokens = {token}
        relay.viewer_id = viewer_id
        relay.target = target
        relay.deny_current = False
        relay.current_program = "/LiveTv/Programs/" + target["program"]
        relay.receipt = {key: [] for key in ("reads", "writes", "laterRequests", "guide", "playback")}
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)

        initial_tuner_opens = ACTIVE["docker"]("logs", tuner).count("Opened tuner channel")
        env = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_CURRENT_GUIDE_URL": f"http://127.0.0.1:{relay.server_port}",
            "TEST_RUNNER_MOONFIN_CURRENT_GUIDE_KEY": relay.fixture_key,
            "TEST_RUNNER_MOONFIN_CURRENT_GUIDE_PASSWORD": password,
            "TEST_RUNNER_MOONFIN_CURRENT_GUIDE_AIRING": json.dumps(target),
        })
        scheme, tests = "MoonfinNative", (UI_TEST,)
        if args.platform == "tvos":
            scheme, tests = "MoonfinNativeTV", (ACTIVE["TV_SEED"], TV_UI_TEST)
            env.update({
                "TEST_RUNNER_MOONFIN_ACTIVE_DVR_URL": env["TEST_RUNNER_MOONFIN_CURRENT_GUIDE_URL"],
                "TEST_RUNNER_MOONFIN_ACTIVE_DVR_USER_ID": viewer_id,
                "TEST_RUNNER_MOONFIN_ACTIVE_DVR_TOKEN": token,
            })
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", scheme,
                "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data.resolve()),
                "-resultBundlePath", str(args.result_bundle.resolve()), "-parallel-testing-enabled", "NO", "-jobs", "3",
                "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *("-only-testing:" + test for test in tests),
            ], env=env).returncode
        finally:
            after = snapshot(viewer, viewer_id, target, neighbors)
            final_tuner_opens = ACTIVE["docker"]("logs", tuner).count("Opened tuner channel")
            with relay.lock:
                args.receipt.write_text(json.dumps({
                    "version": version, "target": target, "before": before, "after": after, **relay.receipt,
                    "initialTunerOpens": initial_tuner_opens, "finalTunerOpens": final_tuner_opens,
                }, indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
            ]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
            assert len(after["matches"]) == 1 and after["matches"] == [after["timer"]]
            assert after["exactTimer"] and after["status"] == "InProgress" and after["recording"]
            assert after["neighbors"] == before["neighbors"]
            assert initial_tuner_opens == 0 and final_tuner_opens >= 1
            if args.platform == "tvos":
                assert final_tuner_opens == 1
            assert len(relay.receipt["writes"]) == len(relay.receipt["laterRequests"]) == 1
            assert not relay.receipt["playback"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
