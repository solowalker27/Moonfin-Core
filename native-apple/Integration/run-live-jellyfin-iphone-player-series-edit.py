#!/usr/bin/env python3
"""Verify exact series rule readback inside iPhone stock Jellyfin live playback."""

import argparse
from contextlib import ExitStack
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
from runpy import run_path
import secrets
import subprocess
from threading import Lock, Thread
from urllib.parse import urlencode, urlsplit
import xml.etree.ElementTree as ET

SCRIPTS = Path(__file__).resolve().parent
REWIND = run_path(SCRIPTS / "run-live-jellyfin-live-rewind.py")
ACTIVE = REWIND["FIXTURE"]
SERIES = run_path(SCRIPTS / "run-live-jellyfin-iphone-guide-record-current-series.py")
TEST = "MoonfinNativeUITests/LiveTVPlaybackRecordingUITests/testStockJellyfinEditsTheExactSeriesDuringLivePlayback"
TITLE = "Harbor Observatory"
OTHER = "Decoy Broadcast"
CHANNEL = "DVR Channel"


def prepare(media):
    ACTIVE["prepare_media"](media)
    ACTIVE["add_decoy_airing"](media)
    source = media / "guide.xml"
    guide = ET.parse(source)
    root = guide.getroot()
    for row in root.findall("programme"):
        root.remove(row)
    now = datetime.now(timezone.utc)
    for number, minutes, duration, is_new in ((1, -3, 24, False), (2, 28, 12, False), (3, 52, 15, True)):
        SERIES["add_episode"](root, "fixture", TITLE, "EP09000011", number,
                              now + timedelta(minutes=minutes), duration, is_new)
    SERIES["add_episode"](root, "decoy", OTHER, "EP09000022", 1, now + timedelta(minutes=67), 8, True)
    guide.write(source, encoding="utf-8", xml_declaration=True)


def listing(viewer, owner):
    rows = viewer.request("/LiveTv/Programs?" + urlencode({"UserId": owner}))["Items"]
    main = sorted((row for row in rows if row["Name"] == TITLE), key=lambda row: row["StartDate"])
    decoy = [row for row in rows if row["Name"] == OTHER]
    return (*main, *decoy) if len(main) == 3 and len(decoy) == 1 else None


def create_rule(viewer, airing):
    body = viewer.request("/LiveTv/Timers/Defaults?" + urlencode({"ProgramId": airing["Id"]}))
    body.update(RecordNewOnly=True, SkipEpisodesInLibrary=False, RecordAnyTime=True, RecordAnyChannel=False,
                PrePaddingSeconds=0, PostPaddingSeconds=0)
    viewer.request("/LiveTv/SeriesTimers", "POST", body)


def snapshot(viewer, owner, airings):
    query = urlencode({"UserId": owner})
    programs = {
        name: viewer.request("/LiveTv/Programs/" + row["Id"] + "?" + query) for name, row in airings.items()
    }
    timers = {row["ProgramId"]: row for row in viewer.request("/LiveTv/Timers")["Items"]}
    rules = {row["Id"]: row for row in viewer.request("/LiveTv/SeriesTimers")["Items"]}
    return {
        name: {
            "program": row["Id"], "status": row.get("Status"), "start": row["StartDate"], "channel": row["ChannelId"],
            "timer": row.get("TimerId"), "persistedTimer": timers.get(row["Id"]),
            "rule": rules.get(row.get("SeriesTimerId")),
        } for name, row in programs.items()
    }


def seed(viewer, owner):
    current, repeat, future, decoy = ACTIVE["wait_for"](lambda: listing(viewer, owner),
                                                       "Stock Jellyfin did not index the exact four authored airings.")
    airings = dict(current=current, repeat=repeat, future=future, decoy=decoy)
    for airing in (future, decoy):
        create_rule(viewer, airing)

    def initial_snapshot():
        data = snapshot(viewer, owner, airings)
        if data["current"]["rule"] and data["repeat"]["rule"] and data["future"]["timer"] and data["decoy"]["timer"]:
            return data

    initial = ACTIVE["wait_for"](initial_snapshot, "Stock Jellyfin did not attach the exact series timers.")
    assert initial["current"]["timer"] is None and initial["repeat"]["timer"] is None
    assert initial["current"]["persistedTimer"]["Status"] == initial["repeat"]["persistedTimer"]["Status"] == "Cancelled"
    assert initial["current"]["rule"]["Id"] == initial["repeat"]["rule"]["Id"] == initial["future"]["rule"]["Id"]
    assert initial["decoy"]["rule"]["Id"] != initial["current"]["rule"]["Id"]
    return airings, initial


class PlayerSeriesEditRelay(REWIND["RewindRelay"]):
    def authorized(self):
        match = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return match is not None and match[1] in self.server.tokens

    def request_rejection(self, path, query, body):
        if self.command not in ("POST", "PUT", "DELETE") or not path.lower().startswith(("/livetv/timers", "/livetv/seriestimers")):
            return None
        if self.command != "POST" or path.lower() != self.server.rule_path.lower() or not self.authorized():
            self.observe_response(path, query, body, 403)
            return 403
        with self.server.lock:
            stale = self.server.stale_acknowledgment
            self.server.stale_acknowledgment = False
        if stale:
            self.append_rule_write(path, body, 204, "acknowledged-only")
            return 204
        return None

    def append_rule_write(self, path, body, status, outcome):
        fields = json.loads(body or "{}")
        with self.server.lock:
            self.server.receipt["transactions"].append({
                "kind": "write", "rule": path.rsplit("/", 1)[-1], "status": status,
                "authorized": self.authorized(), "outcome": outcome, "newOnly": fields.get("RecordNewOnly"),
                "skipRecorded": fields.get("SkipEpisodesInLibrary"), "postPadding": fields.get("PostPaddingSeconds"),
                "channel": fields.get("ChannelId"), "program": fields.get("ProgramId"),
            })

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        route = path.lower()
        if self.command in ("POST", "PUT", "DELETE") and route.startswith(("/livetv/timers", "/livetv/seriestimers")):
            self.append_rule_write(path, body, status, "stock")
        if self.command == "GET":
            kind = None
            if route == self.server.rule_path.lower():
                kind = "rule"
            elif route == self.server.airing_path.lower():
                kind = "airing"
            elif route == "/livetv/programs" and "minenddate" in query and query.get("enableimages") == "false":
                kind = "guide-grid"
            elif route == "/livetv/programs" and query.get("channelids") == self.server.channel:
                kind = "channel-schedule"
            elif route == "/livetv/timers":
                kind = "timers"
            if kind:
                with self.server.lock:
                    self.server.receipt["transactions"].append({
                        "kind": kind, "status": status, "authorized": self.authorized(), "viewer": query.get("userid"),
                    })
        if route.endswith("/playbackinfo") or (route.startswith(("/videos/", "/livetv/livestreamfiles/"))
                                              and route.endswith((".ts", ".m4s", ".mp4")) and status in (200, 206)):
            with self.server.lock:
                if route.endswith("/playbackinfo"):
                    self.server.receipt["prepares"].append({"item": path.split("/")[2], "status": status})
                else:
                    self.server.receipt["segments"] += 1


def verify(before, after, receipt, tunes):
    assert before["decoy"] == after["decoy"]
    assert after["current"]["timer"] == before["current"]["persistedTimer"]["Id"]
    assert after["repeat"]["timer"] == before["repeat"]["persistedTimer"]["Id"]
    assert after["future"]["timer"] == before["future"]["timer"]
    assert after["current"]["status"] == "InProgress" and after["repeat"]["status"] == "New"
    old = before["current"]["rule"]
    selected = after["current"]["rule"]
    assert selected["Id"] == old["Id"] and selected["ChannelId"] == old["ChannelId"]
    assert selected["RecordNewOnly"] is False and selected["SkipEpisodesInLibrary"] is False
    assert selected["PostPaddingSeconds"] == 120 and selected["PrePaddingSeconds"] == old["PrePaddingSeconds"]
    phases = [event for event in receipt["events"] if event["phase"] != "progress"]
    assert [event["phase"] for event in phases] == ["start", "stop", "close"], phases
    start, stop, close = phases
    assert start["authorized"] and stop["authorized"] and close["authorized"]
    assert start["session"] == stop["session"] and start["source"] == stop["source"]
    assert start["tuner"] == close["tuner"] and start["tuner"]
    assert start["item"].replace("-", "").lower() == before["current"]["channel"]
    assert [event["status"] for event in phases] == [204, 204, 204]
    assert receipt["segments"] > 0 and tunes == 1
    writes = [event for event in receipt["transactions"] if event["kind"] == "write"]
    assert len(writes) == 3 and [row["status"] for row in writes] == [204, 204, 204]
    assert all(row["rule"] == old["Id"] and row["authorized"] and row["channel"] == old["ChannelId"] for row in writes)
    assert [row["outcome"] for row in writes] == ["acknowledged-only", "stock", "stock"]
    assert [row["postPadding"] for row in writes] == [0, 0, 120]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    parser.add_argument("--xctestrun", type=Path, required=True)
    parser.add_argument("--result", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    options = parser.parse_args()
    with ExitStack() as cleanup:
        _, tuner, address = ACTIVE["stock_dvr_server"](cleanup, prepare)
        admin = ACTIVE["DVR"]["Jellyfin"](address)
        ACTIVE["DVR"]["initialize_server"](admin, secrets.token_urlsafe(18))
        viewer, owner, password, token = ACTIVE["authorize_viewer"](admin, address, can_manage=True)
        ACTIVE["configure_guide"](admin, tuner_count=2)
        airings, before = seed(viewer, owner)
        rule = before["current"]["rule"]
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), PlayerSeriesEditRelay))
        relay.upstream = urlsplit(address)
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.lock = Lock()
        relay.tokens = {token}
        relay.viewer_id = owner
        relay.channel = before["current"]["channel"]
        relay.rule_path = "/LiveTv/SeriesTimers/" + rule["Id"]
        relay.airing_path = "/LiveTv/Programs/" + before["current"]["program"]
        relay.stale_acknowledgment = True
        relay.playback_info = False
        relay.receipt = dict(events=[], prepares=[], transactions=[], segments=0, sawShortWindow=False, windowSeconds=0)
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)

        values = {
            "URL": f"http://127.0.0.1:{relay.server_port}", "KEY": relay.fixture_key, "PASSWORD": password,
            "RULE": rule["Id"], "VIEWER": owner, "CHANNEL": CHANNEL, "CHANNEL_ID": relay.channel, "TITLE": TITLE,
            "DATE_BEFORE": before["future"]["start"], "DATE_AFTER": before["repeat"]["start"],
        }
        environment = os.environ | {f"TEST_RUNNER_MOONFIN_PLAYER_SERIES_{key}": value for key, value in values.items()}
        try:
            status = subprocess.run(["xcodebuild", "test-without-building", "-xctestrun", str(options.xctestrun.resolve()),
                                     "-destination", f"id={options.device}", "-only-testing:" + TEST,
                                     "-parallel-testing-enabled", "NO", "-resultBundlePath", str(options.result.resolve())],
                                    env=environment).returncode
        finally:
            after = snapshot(viewer, owner, airings)
            tunes = ACTIVE["docker"]("logs", tuner).count("Opened tuner channel")
            with relay.lock:
                options.receipt.write_text(json.dumps({
                    "before": before, "after": after, "tunerOpens": tunes, **relay.receipt,
                }, indent=2) + "\n")
        if status == 0:
            verify(before, after, relay.receipt, tunes)
        return status


if __name__ == "__main__":
    raise SystemExit(main())
