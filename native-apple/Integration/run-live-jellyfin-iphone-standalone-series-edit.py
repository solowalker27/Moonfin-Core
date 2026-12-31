#!/usr/bin/env python3
"""Verify an ordinary Jellyfin iPhone or iPad series-rule edit with future airings only."""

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
from tempfile import TemporaryDirectory
from threading import Lock, Thread
from urllib.parse import urlencode, urlsplit
import xml.etree.ElementTree as ET

SCRIPTS = Path(__file__).resolve().parent
ACTIVE = run_path(SCRIPTS / "run-live-jellyfin-active-recording.py")
EPISODES = run_path(SCRIPTS / "run-live-jellyfin-iphone-guide-record-current-series.py")
STOCK_RELAY = run_path(SCRIPTS / "run-live-jellyfin-library-browse-search.py")["LibraryRelay"]
TEST = "MoonfinNativeUITests/LiveTVSeriesRecordingUITests/testStockJellyfinConfirmsStandaloneSeriesEditAndRefreshesScheduledRecordings"
IPAD_TEST = "MoonfinNativeUITests/LiveTVSeriesRecordingUITests/testStockJellyfinIPadConfirmsExactSeriesEditAcrossRotation"
TITLE, OTHER = "Lighthouse Reports", "Garden Station"
LABEL = "org.moonfin.fixture=iphone-standalone-series-edit"
CHANGES = dict(RecordNewOnly=True, SkipEpisodesInLibrary=True, PostPaddingSeconds=120)
TUNER = '''
from http.server import BaseHTTPRequestHandler, HTTPServer
class Sentinel(BaseHTTPRequestHandler):
    def do_GET(self):
        print("Unexpected tune", self.path, flush=True)
        self.send_error(404)
HTTPServer(("0.0.0.0", 8080), Sentinel).serve_forever()
'''


def author(media):
    guide = ET.Element("tv")
    schedule = []
    for name, label in (("north", "North Channel"), ("garden", "Garden Channel")):
        ET.SubElement(ET.SubElement(guide, "channel", id=name), "display-name").text = label
        schedule.append(f'#EXTINF:-1 tvg-id="{name}" tvg-name="{label}",{label}\nhttp://tuner:8080/{name}.ts\n')
    (media / "tuner.m3u").write_text("#EXTM3U\n" + "".join(schedule))
    now = datetime.now(timezone.utc)
    for channel, title, provider, number, hours, is_new in (
        ("north", TITLE, "EP70001111", 1, 1, False), ("north", TITLE, "EP70001111", 2, 2, True),
        ("garden", OTHER, "EP70002222", 1, 3, True),
    ):
        EPISODES["add_episode"](guide, channel, title, provider, number, now + timedelta(hours=hours), 20, is_new)
    ET.ElementTree(guide).write(media / "guide.xml", encoding="utf-8", xml_declaration=True)


def stock(cleanup):
    root = Path(cleanup.enter_context(TemporaryDirectory(prefix="moonfin-standalone-series-edit-")))
    for folder in ("media", "config", "cache"):
        (root / folder).mkdir()
    author(root / "media")
    docker = ACTIVE["docker"]
    network = "moonfin-standalone-series-edit-" + secrets.token_hex(6)
    docker("network", "create", "--label", LABEL, network)
    cleanup.callback(docker, "network", "rm", network)
    tuner = docker("run", "--detach", "--rm", "--label", LABEL, "--network", network,
                   "--network-alias", "tuner", "python:3.11-slim", "python", "-c", TUNER)
    cleanup.callback(docker, "stop", tuner)
    jellyfin = docker("run", "--detach", "--rm", "--label", LABEL, "--network", network, "--publish", "127.0.0.1::8096",
                      "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                      "--mount", f"type=bind,source={root / 'config'},target=/config",
                      "--mount", f"type=bind,source={root / 'cache'},target=/cache",
                      "ghcr.io/jellyfin/jellyfin:12.4")
    cleanup.callback(docker, "stop", jellyfin)
    address = "http://" + docker("port", jellyfin, "8096/tcp")
    admin = ACTIVE["DVR"]["Jellyfin"](address)
    ACTIVE["DVR"]["initialize_server"](admin, secrets.token_urlsafe(18))
    user = "series-editor"
    viewer, owner, password, token = ACTIVE["authorize_viewer"](admin, address, can_manage=True, name=user)
    ACTIVE["configure_guide"](admin)
    resources = dict(jellyfin=jellyfin, tuner=tuner, network=network, directory=str(root), stockPort=urlsplit(address).port)
    return address, tuner, viewer, owner, user, password, token, resources


def seed(viewer, owner):
    def find():
        rows = viewer.request("/LiveTv/Programs?" + urlencode(dict(UserId=owner)))["Items"]
        normal = sorted((row for row in rows if row["Name"] == TITLE and row.get("IsSeries")), key=lambda row: row["StartDate"])
        other = [row for row in rows if row["Name"] == OTHER and row.get("IsSeries")]
        if len(normal) == 2 and len(other) == 1:
            return normal[0], normal[1], other[0]

    repeat, new, other = ACTIVE["wait_for"](find, "Stock did not expose the three exact future Series airings.")
    assert bool(repeat.get("IsRepeat")) and not new.get("IsRepeat")
    for airing in (new, other):
        defaults = viewer.request("/LiveTv/Timers/Defaults?" + urlencode(dict(ProgramId=airing["Id"])))
        defaults.update(RecordNewOnly=False, SkipEpisodesInLibrary=False, PrePaddingSeconds=60, PostPaddingSeconds=0,
                        RecordAnyTime=True, RecordAnyChannel=False)
        viewer.request("/LiveTv/SeriesTimers", "POST", defaults)
    def selected():
        result = snapshot(viewer)
        if all(airing["Id"] in result["timers"] for airing in (repeat, new, other)):
            return result

    before = ACTIVE["wait_for"](selected, "Stock did not create all three exact future timers.")
    selected_timer = before["timers"][new["Id"]]
    rule = before["rules"][selected_timer["SeriesTimerId"]]
    neighbor_timer = before["timers"][other["Id"]]
    assert rule["Id"] != neighbor_timer["SeriesTimerId"]
    assert before["timers"][repeat["Id"]]["SeriesTimerId"] == rule["Id"]
    assert all(before["timers"][airing["Id"]]["Status"] == "New" for airing in (repeat, new, other))
    return dict(repeat=repeat["Id"], new=new["Id"], other=other["Id"], rule=rule["Id"],
                neighbor=neighbor_timer["SeriesTimerId"], repeatTimer=before["timers"][repeat["Id"]]["Id"],
                newTimer=selected_timer["Id"], otherTimer=neighbor_timer["Id"]), before


def snapshot(viewer):
    return dict(rules={row["Id"]: row for row in viewer.request("/LiveTv/SeriesTimers")["Items"]},
                timers={row["ProgramId"]: row for row in viewer.request("/LiveTv/Timers")["Items"]})


def verify(before, after, ids):
    assert after["rules"][ids["neighbor"]] == before["rules"][ids["neighbor"]]
    assert after["timers"][ids["other"]] == before["timers"][ids["other"]]
    assert after["rules"][ids["rule"]] == (before["rules"][ids["rule"]] | CHANGES)
    assert after["timers"][ids["repeat"]]["Status"] == "Cancelled"
    assert after["timers"][ids["new"]]["Id"] == ids["newTimer"]
    assert after["timers"][ids["new"]]["PostPaddingSeconds"] == 120


class SeriesListRelay(STOCK_RELAY):
    def catalog_rejection(self, path, query):
        return None

    def authorized(self):
        match = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return match is not None and match[1] in self.server.tokens

    def exchange(self):
        path = urlsplit(self.path).path
        if path == "/fixture/series-list":
            if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key or self.command != "GET":
                return self.reply(404)
            with self.server.lock:
                body = json.dumps(self.server.receipt).encode()
            return self.reply(200, body)
        return super().exchange()

    do_GET = exchange
    do_POST = exchange

    def request_rejection(self, path, query, body):
        if self.command not in ("POST", "PUT", "DELETE") or not path.lower().startswith(("/livetv/timers", "/livetv/seriestimers")):
            return None
        if self.command != "POST" or path.lower() != self.server.rule_path.lower() or not self.authorized():
            self.record("write", path, 403, "wrong-target")
            return 403
        with self.server.lock:
            stale = self.server.stale
            self.server.stale = False
        if stale:
            self.record("write", path, 204, "acknowledged-only")
            return 204
        return None

    def record(self, kind, path, status, outcome=None):
        with self.server.lock:
            self.server.receipt["transactions"].append(dict(kind=kind, path=path, status=status,
                                                            authorized=self.authorized(), outcome=outcome))

    def observe_response(self, path, query, body, status):
        route = path.lower()
        if self.command == "POST" and route == self.server.rule_path.lower():
            self.record("write", path, status, "stock")
        if self.command == "GET":
            kind = {self.server.rule_path.lower(): "rule", "/livetv/seriestimers": "series-list",
                    "/livetv/timers": "timer-list", "/users/me": "identity"}.get(route)
            if kind:
                self.record(kind, path, status)
        if route.endswith("/playbackinfo") or route.startswith(("/videos/", "/livetv/livestreamfiles/", "/sessions/playing")):
            with self.server.lock:
                self.server.receipt["playback"].append(path)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--probe", action="store_true")
    parser.add_argument("--ipad", action="store_true", help="Run the focused iPad Series Recordings rotation case.")
    parser.add_argument("--device")
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    parser.add_argument("--receipt", type=Path)
    args = parser.parse_args()
    if not args.probe and not all((args.device, args.derived_data, args.result_bundle, args.receipt)):
        parser.error("Signed verification needs the owned simulator, build, result and receipt.")
    with ExitStack() as cleanup:
        address, tuner, viewer, owner, user, password, token, resources = stock(cleanup)
        ids, before = seed(viewer, owner)
        path = "/LiveTv/SeriesTimers/" + ids["rule"]
        version = viewer.request("/System/Info/Public")["Version"]
        assert version.startswith("12.4.")
        if args.probe:
            viewer.request(path, "POST", before["rules"][ids["rule"]] | CHANGES)
            after = snapshot(viewer)
            verify(before, after, ids)
            assert "Unexpected tune" not in ACTIVE["docker"]("logs", tuner)
            print(json.dumps(dict(version=version, ids=ids, changed={key: after["rules"][ids["rule"]][key] for key in CHANGES},
                                  repeatStatus=after["timers"][ids["repeat"]]["Status"],
                                  nextStatus=after["timers"][ids["new"]]["Status"], tunerRequests=0), indent=2))
            return
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), SeriesListRelay))
        relay.upstream, relay.fixture_key, relay.rule_path = urlsplit(address), secrets.token_urlsafe(24), path
        relay.lock, relay.viewer_id, relay.tokens, relay.stale = Lock(), owner, {token}, True
        relay.receipt = dict(transactions=[], playback=[])
        resources["relayPort"] = relay.server_port
        print("Owned stock fixture " + json.dumps(resources), flush=True)
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        environment = os.environ | {f"TEST_RUNNER_MOONFIN_STANDALONE_SERIES_{name}": value for name, value in dict(
            URL=f"http://127.0.0.1:{relay.server_port}", KEY=relay.fixture_key, USER=user, PASSWORD=password,
            RULE=ids['rule'], REPEAT=ids['repeatTimer'], NEXT=ids['newTimer'], OTHER=ids['otherTimer'], TITLE=TITLE,
            NEIGHBOR=OTHER).items()}
        try:
            subprocess.run(["xcodebuild", "test", "-project", str(SCRIPTS.parent / "MoonfinNative.xcodeproj"),
                            "-scheme", "MoonfinNative", "-destination", f"id={args.device}", "-jobs", "3",
                            "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                            "-derivedDataPath", str(args.derived_data), "-resultBundlePath", str(args.result_bundle),
                            "-only-testing:" + (IPAD_TEST if args.ipad else TEST)], check=True, env=environment)
        finally:
            after = snapshot(viewer)
            tuner_opens = ACTIVE["docker"]("logs", tuner).count("Unexpected tune")
            with relay.lock:
                args.receipt.write_text(json.dumps(dict(version=version, ids=ids, before=before, after=after,
                                                       tunerRequests=tuner_opens, resources=resources, **relay.receipt), indent=2) + "\n")
        verify(before, after, ids)
        assert not relay.receipt["playback"] and tuner_opens == 0


if __name__ == "__main__":
    main()
