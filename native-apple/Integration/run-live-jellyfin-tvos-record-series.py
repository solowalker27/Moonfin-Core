#!/usr/bin/env python3
"""Verify the Apple TV live series picker against a disposable stock DVR."""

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
from threading import Event, Lock, Thread
from urllib.parse import parse_qs, urlencode, urlsplit
import xml.etree.ElementTree as ET


NATIVE = Path(__file__).resolve().parents[1]
ACTIVE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-active-recording.py"))
LIBRARY = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
DVR = ACTIVE["DVR"]
TARGET = "Telescope Workshop"
UNRELATED = "Paper Observatory"
SEED = ACTIVE["TV_SEED"]
TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
        "testSiriRemoteRecordsTheExactStockJellyfinSeriesFromFullscreen")
CANCEL_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
               "testSiriRemoteCancelsTheExactStockJellyfinSeriesScopeFromFullscreen")


def series_episode(element, name, episode, is_new):
    title = element.find("title")
    if title is None:
        title = ET.SubElement(element, "title")
    title.text = name
    ET.SubElement(element, "sub-title").text = f"Episode {episode}"
    ET.SubElement(element, "category").text = "Series"
    ET.SubElement(element, "episode-num", system="xmltv_ns").text = f"0.{episode - 1}."
    provider = "EP90000001" if name == TARGET else "EP90000002"
    ET.SubElement(element, "episode-num", system="dd_progid").text = f"{provider}.{episode:04d}"
    if is_new:
        ET.SubElement(element, "new")
    else:
        ET.SubElement(element, "previously-shown", start="20201010150000 +0000")


def prepare_series(media, repeat):
    ACTIVE["prepare_media"](media)
    ACTIVE["add_decoy_airing"](media)
    guide = ET.parse(media / "guide.xml")
    series_episode(guide.find("programme"), TARGET, 1, not repeat)
    now = datetime.now(timezone.utc)
    for channel, delay, name, episode, is_new in (
        ("fixture", 12, TARGET, 2, True),
        ("fixture", 24, TARGET, 3, False),
        ("decoy", 45, UNRELATED, 1, True),
        ("decoy", 55, UNRELATED, 2, True),
    ):
        starts = now + timedelta(minutes=delay)
        programme = ET.SubElement(guide.getroot(), "programme", channel=channel,
                                  start=starts.strftime("%Y%m%d%H%M%S %z"),
                                  stop=(starts + timedelta(minutes=5)).strftime("%Y%m%d%H%M%S %z"))
        series_episode(programme, name, episode, is_new)
    guide.write(media / "guide.xml", encoding="utf-8", xml_declaration=True)


def listing(server, route, user, **extra):
    return server.request(route + "?" + urlencode(dict(UserId=user, **extra)))["Items"]


def target_programs(server, user, repeat):
    end = (datetime.now(timezone.utc) + timedelta(hours=1)).isoformat()
    programmes = listing(server, "/LiveTv/Programs", user, MaxStartDate=end)
    target = [row for row in programmes if row.get("Name") == TARGET and row.get("IsSeries")]
    unrelated = [row for row in programmes if row.get("Name") == UNRELATED and row.get("IsSeries")]
    if len(target) != 3 or len(unrelated) != 2:
        return None
    current, next_new, next_repeat = sorted(target, key=lambda row: row["StartDate"])
    assert bool(current.get("IsRepeat")) == repeat
    assert not next_new.get("IsRepeat") and next_repeat.get("IsRepeat")
    return current, next_new, next_repeat, unrelated[0]


class SeriesRelay(LIBRARY["LibraryRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        endpoint = urlsplit(self.path)
        route = endpoint.path.lower()
        query = {key.lower(): values[0] for key, values in parse_qs(endpoint.query).items()}
        event = None
        if self.command == "GET" and status == 200:
            if route == "/livetv/programs":
                if any(row.get("Id") == self.server.program for row in json.loads(body)["Items"]):
                    event = {"kind": "airing", "channel": query.get("channelids"), "viewer": query.get("userid")}
            elif route == "/livetv/timers":
                rows = json.loads(body)["Items"]
                active = next((row for row in rows if row.get("ProgramId") == self.server.program), {})
                event = {"kind": "timers", "currentTimer": active.get("Id"), "seriesTimer": active.get("SeriesTimerId"),
                         "currentStatus": active.get("Status"), "viewer": query.get("userid")}
            elif route == "/livetv/timers/defaults":
                event = {"kind": "defaults", "program": query.get("programid")}
            elif route.startswith("/livetv/seriestimers/"):
                rule = json.loads(body)
                event = {"kind": "seriesRead", "rule": rule.get("Id"), "newOnly": rule.get("RecordNewOnly"),
                         "skipRecorded": rule.get("SkipEpisodesInLibrary")}
        if route == "/livestreams/close":
            event = {"kind": "close", "stream": query.get("livestreamid")}
        if event:
            self.record(event, status)
        return super().reply(status, body, content_type, headers)

    def observe_response(self, path, query, body, status):
        route = path.lower()
        phases = {"/sessions/playing": "start", "/sessions/playing/progress": "progress",
                  "/sessions/playing/stopped": "stop"}
        if self.command in {"POST", "PUT", "DELETE"} and route.startswith(("/livetv/timers", "/livetv/seriestimers")):
            mutation = json.loads(body) if body else {}
            self.record({"kind": "write", "route": route, "method": self.command, "program": mutation.get("ProgramId"),
                         "channel": mutation.get("ChannelId"), "newOnly": mutation.get("RecordNewOnly"),
                         "skipRecorded": mutation.get("SkipEpisodesInLibrary")}, status)
        elif route in phases:
            report = json.loads(body)
            self.record({"kind": phases[route], "channel": report.get("ItemId"), "session": report.get("PlaySessionId"),
                         "stream": report.get("LiveStreamId"), "canSeek": report.get("CanSeek")}, status)

    def record(self, event, status):
        authorization = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with self.server.lock:
            self.server.receipt["events"].append(dict(event, status=status, authorized=bool(
                authorization and authorization[1] in self.server.tokens)))

    do_DELETE = LIBRARY["LibraryRelay"].exchange


def verify_series(viewer, user, selected, next_new, next_repeat, repeat, expected, unrelated, one_time):
    rules = listing(viewer, "/LiveTv/SeriesTimers", user)
    assigned, = [rule for rule in rules if rule["Id"] != unrelated["Id"]]
    assert len(rules) == 2 and assigned["Name"] == TARGET
    assert not expected.get("SeriesId") or assigned.get("SeriesId") == expected["SeriesId"]
    assert assigned["RecordNewOnly"] and assigned["SkipEpisodesInLibrary"]
    assert viewer.request("/LiveTv/SeriesTimers/" + unrelated["Id"]) == unrelated
    assert viewer.request("/LiveTv/Timers/" + one_time["Id"])["Status"] == "New"

    timers = listing(viewer, "/LiveTv/Timers", user)
    statuses = {row["ProgramId"]: row["Status"] for row in timers if row.get("SeriesTimerId") == assigned["Id"]}
    print(json.dumps({"currentBooking": statuses.get(selected["Id"]), "newFutureBooking": statuses.get(next_new["Id"]),
                      "repeatFutureBooking": statuses.get(next_repeat["Id"])}), flush=True)
    assert statuses.get(next_new["Id"]) == "New"
    assert statuses.get(next_repeat["Id"]) in {None, "Cancelled"}
    assert (statuses.get(selected["Id"]) in {"New", "InProgress"}) != repeat
    print(json.dumps({"selectedRule": True, "newOnly": True, "skipRecorded": True,
                      "bookedNewEpisode": True, "skippedFutureRepeat": True, "currentRepeat": repeat,
                      "currentBooked": not repeat, "unrelatedRuleUnchanged": True, "oneTimeTimerUnchanged": True}), flush=True)


def seed_cancellation(viewer, user, defaults, current, next_new, unrelated):
    viewer.request("/LiveTv/SeriesTimers", "POST", dict(defaults, RecordNewOnly=True, SkipEpisodesInLibrary=True))
    other = unrelated["Id"]
    rule, = [candidate for candidate in listing(viewer, "/LiveTv/SeriesTimers", user) if candidate["Id"] != other]
    assert rule["Name"] == TARGET and rule["ChannelId"] == current["ChannelId"]
    assert not defaults.get("SeriesId") or rule.get("SeriesId") == defaults["SeriesId"]
    rule = viewer.request("/LiveTv/SeriesTimers/" + rule["Id"])

    def scheduled_pair():
        rows = {row["ProgramId"]: row for row in listing(viewer, "/LiveTv/Timers", user)
                if row.get("SeriesTimerId") == rule["Id"]}
        airing, future = rows.get(current["Id"]), rows.get(next_new["Id"])
        if airing and future and airing["Status"] == "InProgress" and future["Status"] == "New":
            return {"rule": rule, "current": airing, "future": future}
        return None

    return ACTIVE["wait_for"](scheduled_pair, "The selected series did not start its current timer and reserve its next new episode.")


def verify_cancellation(viewer, user, selected, mode, unrelated, one_time):
    timers = {entry["Id"]: entry["Status"] for entry in listing(viewer, "/LiveTv/Timers", user)}
    rules = {entry["Id"] for entry in listing(viewer, "/LiveTv/SeriesTimers", user)}
    current = timers.get(selected["current"]["Id"])
    future = timers.get(selected["future"]["Id"])
    rule_id = selected["rule"]["Id"]
    assert current in {None, "Cancelled"}
    if mode == "episode":
        assert rules == {rule_id, unrelated["Id"]}
        assert future == "New"
        assert viewer.request("/LiveTv/SeriesTimers/" + rule_id) == selected["rule"]
    else:
        assert rules == {unrelated["Id"]}
        assert future in {None, "Cancelled"}
    assert viewer.request("/LiveTv/SeriesTimers/" + unrelated["Id"]) == unrelated
    assert viewer.request("/LiveTv/Timers/" + one_time["Id"])["Status"] == "New"
    print(json.dumps({"canceledScope": mode, "currentBooking": current, "futureBooking": future,
                      "selectedRuleRetained": rule_id in rules, "unrelatedRuleUnchanged": True,
                      "oneTimeTimerUnchanged": True}), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--repeat-current", action="store_true",
                       help="Choose New Episodes Only while the current episode is a rerun.")
    modes.add_argument("--cancel", choices=("episode", "series"),
                       help="Cancel the current episode or its series rule using the Siri Remote.")
    options = parser.parse_args()
    result = options.result_bundle.resolve()
    if result.exists():
        parser.error("--result-bundle must point to a new path.")
    with ExitStack() as cleanup:
        root, tuner, address = ACTIVE["stock_dvr_server"](
            cleanup, lambda media: prepare_series(media, options.repeat_current))
        administrator = DVR["Jellyfin"](address)
        admin = DVR["initialize_server"](administrator, secrets.token_urlsafe(18))
        print("Stock Jellyfin " + administrator.request("/System/Info/Public")["Version"], flush=True)
        ACTIVE["configure_guide"](administrator)
        selected, next_new, next_repeat, unrelated_program = ACTIVE["wait_for"](
            lambda: target_programs(administrator, admin, options.repeat_current),
            "Stock Jellyfin did not publish the exact fictional series and their episode flags.")
        other_defaults = administrator.request("/LiveTv/Timers/Defaults?" + urlencode({"ProgramId": unrelated_program["Id"]}))
        other_defaults.update(RecordNewOnly=False, SkipEpisodesInLibrary=False, RecordAnyChannel=False)
        administrator.request("/LiveTv/SeriesTimers", "POST", other_defaults)
        one_time = ACTIVE["schedule_decoy"](administrator, admin)
        viewer, user, _, token = ACTIVE["authorize_viewer"](administrator, address, can_manage=True)
        unrelated_rule, = listing(viewer, "/LiveTv/SeriesTimers", user)
        unrelated = viewer.request("/LiveTv/SeriesTimers/" + unrelated_rule["Id"])
        assert unrelated["Name"] == UNRELATED and unrelated["ChannelId"] != selected["ChannelId"]
        expected = viewer.request("/LiveTv/Timers/Defaults?" + urlencode({"ProgramId": selected["Id"]}))
        assert expected["ProgramId"] == selected["Id"] and expected["ChannelId"] == selected["ChannelId"]
        print("The ordinary DVR viewer can read the exact current episode, separate series rule, and unrelated one-time timer.", flush=True)
        cancellation = seed_cancellation(viewer, user, expected, selected, next_new, unrelated) if options.cancel else None

        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), SeriesRelay))
        relay.upstream = urlsplit(address)
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.lock = Lock()
        relay.released = Event()
        relay.tokens = {token}
        relay.viewer_id = user
        relay.program = selected["Id"]
        relay.receipt = {"events": []}
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        environment = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_ACTIVE_DVR_" + key: value for key, value in {
                "URL": f"http://127.0.0.1:{relay.server_port}", "USER_ID": user, "TOKEN": token,
                "SERIES_KEY": relay.fixture_key, "SERIES_CHANNEL": selected["ChannelId"],
                "SERIES_PROGRAM": selected["Id"], "SERIES_REPEAT": "1" if options.repeat_current else "0",
                "SERIES_CANCEL_MODE": options.cancel or "",
                "SERIES_CANCEL_TIMER": cancellation["current"]["Id"] if cancellation else "",
                "SERIES_CANCEL_RULE": cancellation["rule"]["Id"] if cancellation else "",
            }.items()
        })
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNativeTV",
                "-derivedDataPath", str(options.derived_data or root / "DerivedData"), "-destination", "id=" + options.device,
                "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO", "-parallel-testing-enabled", "NO",
                "-only-testing:" + SEED, "-only-testing:" + (CANCEL_TEST if cancellation else TEST),
                "-resultBundlePath", str(result),
            ], env=environment, check=True)
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result),
            ]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (2, 0, 0)
            if cancellation:
                verify_cancellation(viewer, user, cancellation, options.cancel, unrelated, one_time)
            else:
                verify_series(viewer, user, selected, next_new, next_repeat, options.repeat_current, expected, unrelated, one_time)
            assert ACTIVE["docker"]("logs", tuner).count("Opened tuner channel") == 1
        finally:
            with relay.lock:
                print(json.dumps(relay.receipt, sort_keys=True), flush=True)
            print(json.dumps({"tunerOpens": ACTIVE["docker"]("logs", tuner).count("Opened tuner channel")}), flush=True)
            if any(event["kind"] == "write" for event in relay.receipt["events"]):
                guide = listing(viewer, "/LiveTv/Programs", user, ChannelIds=selected["ChannelId"])
                airing = next((row for row in guide if row.get("Id") == selected["Id"]), {})
                print(json.dumps({"currentProgram": {
                    field: airing.get(field) for field in ("Id", "TimerId", "SeriesId", "SeriesTimerId", "IsRepeat")
                }}), flush=True)


if __name__ == "__main__":
    main()
