#!/usr/bin/env python3
"""Verify exact standalone Apple Guide series and skipped airing actions against stock Jellyfin."""

import argparse
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock, Thread
from urllib.parse import urlencode, urlsplit
import xml.etree.ElementTree as ET


NATIVE = Path(__file__).resolve().parents[1]
GUIDE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-guide-cancel.py"))
ACTIVE = GUIDE["ACTIVE"]
DVR = GUIDE["DVR"]
UI_TEST = ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
           "testStockJellyfinStandaloneGuideCancelsTheExactSeriesRuleAndRefreshesItsAirings")
EDIT_UI_TEST = ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
                "testStockJellyfinStandaloneGuideSeriesSaveRefreshesTheExactAiringAndGuide")
RECORD_SKIPPED_UI_TEST = ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
                          "testStockJellyfinStandaloneGuideRecordsOnlyTheExactSkippedFutureAiring")
RECORD_ORDINARY_UI_TEST = ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
                            "testStockJellyfinStandaloneGuideRecordsOnlyTheExactOrdinaryFutureAiring")
TV_UI_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
              "testSiriRemoteStandaloneGuideCancelsTheExactStockSeriesRuleAndReturnsToTheAiring")
TV_EDIT_UI_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
                   "testSiriRemoteStandaloneGuideSeriesSaveRefreshesTheExactAiringAndGuide")
TV_RECORD_SKIPPED_UI_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
                             "testSiriRemoteStandaloneGuideRecordsOnlyTheExactSkippedFutureAiring")
TV_RECORD_ORDINARY_UI_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
                              "testSiriRemoteStandaloneGuideRecordsOnlyTheExactOrdinaryFutureAiring")
CREATE_SERIES_UI_TEST = ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
                         "testStockJellyfinStandaloneGuideCreatesOnlyTheChosenFutureSeriesRules")
TV_CREATE_SERIES_UI_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
                            "testSiriRemoteStandaloneGuideCreatesOnlyTheChosenFutureSeriesRules")
AIRINGS = (
    ("sibling", "Harbor Workshop", "Harbor Opening", 18, 1),
    ("selected", "Harbor Workshop", "Harbor Followup", 43, 2),
    ("other", "Studio Fieldwork", "Studio Opening", 66, 1),
    ("single", "Independent Forecast", None, 90, None),
)


CREATE_SERIES_AIRINGS = (
    ("newPremiere", "Harbor Sessions", "First Session", 32, 1),
    ("createNew", "Harbor Sessions", "Repeat Session", 38, 2),
    ("allPremiere", "Garden Reports", "First Report", 56, 1),
    ("createAll", "Garden Reports", "Repeat Report", 61, 2),
    ("notRecordedPremiere", "City Diaries", "First Diary", 79, 1),
    ("createNotRecorded", "City Diaries", "Repeat Diary", 84, 2),
)
CREATE_SERIES_CHOICES = {
    "createNew": (True, True, "newPremiere"),
    "createAll": (False, False, "allPremiere"),
    "createNotRecorded": (False, True, "notRecordedPremiere"),
}


def guide_airings(include_ordinary=False, include_series_creation=False):
    if include_ordinary:
        return AIRINGS + (("ordinary", "Morning Tide", None, 78, None),)
    return AIRINGS + CREATE_SERIES_AIRINGS if include_series_creation else AIRINGS


def prepare_media(media, skip_repeat=False, include_ordinary=False, include_series_creation=False):
    (media / "tuner.m3u").write_text(
        '#EXTM3U\n#EXTINF:-1 tvg-id="series" tvg-name="Series DVR Channel",Series DVR Channel\n'
        'http://127.0.0.1:8096/synthetic-tuner-not-played\n'
    )
    guide = ET.Element("tv")
    channel = ET.SubElement(guide, "channel", id="series")
    ET.SubElement(channel, "display-name").text = "Series DVR Channel"
    now = datetime.now(timezone.utc)
    short_airings = {row[0] for row in CREATE_SERIES_AIRINGS}
    for name, title, episode, offset, number in guide_airings(include_ordinary, include_series_creation):
        start = now + timedelta(minutes=offset)
        duration = 4 if name in short_airings else 12
        airing = ET.SubElement(guide, "programme", attrib={
            "start": start.strftime("%Y%m%d%H%M%S +0000"),
            "stop": (start + timedelta(minutes=duration)).strftime("%Y%m%d%H%M%S +0000"),
            "channel": "series",
        })
        ET.SubElement(airing, "title").text = title
        if episode:
            ET.SubElement(airing, "sub-title").text = episode
            ET.SubElement(airing, "category").text = "Series"
            ET.SubElement(airing, "episode-num", system="xmltv_ns").text = f"0.{number - 1}."
            if (skip_repeat and episode == "Harbor Opening") or (name in short_airings and number == 1):
                ET.SubElement(airing, "new")
                ET.SubElement(airing, "premiere").text = "First showing"
            if (skip_repeat and episode == "Harbor Followup") or (name in short_airings and number == 2):
                ET.SubElement(airing, "previously-shown", start="20241201180000 +0000")
    ET.ElementTree(guide).write(media / "guide.xml", encoding="utf-8", xml_declaration=True)


@contextmanager
def fixture(parent, skip_repeat=False, include_ordinary=False, include_series_creation=False):
    with TemporaryDirectory(prefix="moonfin-stock-guide-series-cancel-", dir=parent) as temporary:
        root = Path(temporary)
        for name in ("media", "config", "cache"):
            (root / name).mkdir()
        prepare_media(root / "media", skip_repeat, include_ordinary, include_series_creation)
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={root / 'cache'},target=/cache",
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            admin = DVR["Jellyfin"](address)
            admin_id = DVR["initialize_server"](admin, secrets.token_urlsafe(18))
            ACTIVE["configure_guide"](admin)
            yield address, admin, admin_id
        finally:
            subprocess.run(["docker", "stop", container], check=True, stdout=subprocess.DEVNULL)


def arrange(admin, admin_id, viewer, viewer_id, skip_repeat=False, include_ordinary=False, include_series_creation=False):
    airings = guide_airings(include_ordinary, include_series_creation)

    def guide():
        query = urlencode({"UserId": admin_id})
        rows = admin.request("/LiveTv/Programs?" + query)["Items"]
        matches = {(row["Name"], row.get("EpisodeTitle") or None): row for row in rows}
        if all((title, episode) in matches for _, title, episode, _, _ in airings):
            return {name: matches[(title, episode)] for name, title, episode, _, _ in airings}
        return None

    programs = ACTIVE["wait_for"](guide, "Stock Jellyfin did not index the exact series and separate one-time airing.")

    def create(name, as_series):
        program = programs[name]
        defaults = admin.request("/LiveTv/Timers/Defaults?" + urlencode({"ProgramId": program["Id"]}))
        defaults.update(PrePaddingSeconds=0, PostPaddingSeconds=0)
        if as_series:
            defaults.update(RecordNewOnly=skip_repeat and name == "sibling", SkipEpisodesInLibrary=False,
                            RecordAnyTime=True, RecordAnyChannel=False)
        admin.request("/LiveTv/SeriesTimers" if as_series else "/LiveTv/Timers", "POST", defaults)

    create("sibling", as_series=True)
    create("other", as_series=True)
    create("single", as_series=False)
    if include_series_creation:
        create("createNotRecorded", as_series=False)
    records = {}

    def viewer_guide():
        listing = {program["Id"]: program for program in viewer.request(
            "/LiveTv/Programs?" + urlencode({"UserId": viewer_id})
        )["Items"]} if skip_repeat else {}
        for name, _, episode, _, _ in airings:
            program_id = programs[name]["Id"]
            query = urlencode({"UserId": viewer_id})
            airing = viewer.request("/LiveTv/Programs/" + program_id + "?" + query)
            records[name] = dict(title=airing["Name"], episode=episode, program=program_id,
                                 channelID=airing["ChannelId"], timer=airing.get("TimerId"), rule=airing.get("SeriesTimerId"))
            if skip_repeat and name == "selected":
                listing_row = listing.get(program_id, {})
                if not (airing.get("IsRepeat") and airing.get("SeriesTimerId") and "TimerId" not in airing
                        and listing_row.get("SeriesTimerId") == airing["SeriesTimerId"] and "TimerId" not in listing_row):
                    return None
        preexisting = {"sibling", "other", "single"}
        if not skip_repeat:
            preexisting.add("selected")
        if include_series_creation:
            preexisting.add("createNotRecorded")
        return records if all(records[name]["timer"] for name in preexisting) else None

    stock = ACTIVE["wait_for"](viewer_guide, "Stock Jellyfin did not attach all four exact timers to the guide.")
    expected, other = stock["selected"]["rule"], stock["other"]["rule"]
    assert expected and other and expected == stock["sibling"]["rule"] and expected != other
    assert not stock["single"]["rule"]
    if include_ordinary:
        assert stock["ordinary"]["timer"] is None and stock["ordinary"]["rule"] is None
    if include_series_creation:
        for name, _, _, _, _ in CREATE_SERIES_AIRINGS:
            assert stock[name]["rule"] is None
            assert bool(stock[name]["timer"]) == (name == "createNotRecorded")
    scope = viewer.request("/LiveTv/SeriesTimers/" + expected)
    other_scope = viewer.request("/LiveTv/SeriesTimers/" + other)
    assert scope["Id"] == expected and other_scope["Id"] == other
    if skip_repeat:
        assert scope["RecordNewOnly"] is True
        matching = [timer for timer in viewer.request("/LiveTv/Timers")["Items"]
                    if timer.get("ProgramId") == stock["selected"]["program"]]
        assert len(matching) == 1 and matching[0]["Status"] == "Cancelled" and matching[0]["SeriesTimerId"] == expected
        stock["selected"]["excludedTimer"] = matching[0]["Id"]
    return dict(**stock, rule=expected, otherRule=other, skipped=skip_repeat), scope, other_scope


def snapshot(viewer, viewer_id, stock):
    rows = viewer.request("/LiveTv/Timers")["Items"]
    timers = {row["Id"]: dict(status=row["Status"], rule=row.get("SeriesTimerId")) for row in rows}
    states = {name: timers.get(stock[name].get("excludedTimer", stock[name]["timer"])) for name, _, _, _, _ in AIRINGS}
    if "ordinary" in stock:
        matching = [row["Id"] for row in rows if row.get("ProgramId") == stock["ordinary"]["program"]]
        assert len(matching) <= 1
        states["ordinary"] = timers[matching[0]] if matching else None
    if "createNew" in stock:
        for name, _, _, _, _ in CREATE_SERIES_AIRINGS:
            matching = [row["Id"] for row in rows if row.get("ProgramId") == stock[name]["program"]]
            assert len(matching) <= 1
            states[name] = timers[matching[0]] if matching else None
    rules = {row["Id"]: row for row in viewer.request("/LiveTv/SeriesTimers")["Items"]}
    return {
        "timers": states,
        "rules": [rule for rule in sorted(rules) if rule in {stock["rule"], stock["otherRule"]}],
    }


class SeriesCancellationRelay(GUIDE["GuideCancellationRelay"]):
    def do_GET(self):
        if self.server.mismatch_current and self.path == self.server.current_timer:
            self.observe_response(self.path, {}, None, 200, mismatched=True)
            return self.reply(200, self.server.mismatched_rule)
        return super().do_GET()

    def do_POST(self):
        server = self.server
        if self.path == "/fixture/mismatch-current":
            if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
                return self.reply(404)
            with server.lock:
                server.mismatch_current = True
                snapshot = json.dumps(server.receipt)
            return self.reply(200, snapshot.encode())
        if self.path == "/fixture/allow-current" and self.headers.get("X-Moonfin-Fixture-Key") == server.fixture_key:
            with server.lock:
                server.mismatch_current = False
        return super().do_POST()

    def observe_response(self, path, query, body, status, mismatched=False):
        super().observe_response(path, query, body, status)
        if self.command != "GET" or not path.startswith("/LiveTv/SeriesTimers/"):
            return
        token = self.headers.get("Authorization", "").split('Token="')[-1].split('"')[0]
        with self.server.lock:
            event = dict(method=self.command, path=path, status=status, authorized=token in self.server.tokens)
            if mismatched:
                event["mismatched"] = True
            self.server.receipt["reads"].append(event)


class SeriesEditingRelay(SeriesCancellationRelay):
    def do_POST(self):
        if self.path not in {"/fixture/deny-program", "/fixture/allow-program"}:
            return super().do_POST()
        if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
            return self.reply(404)
        with self.server.lock:
            self.server.deny_program = self.path.endswith("deny-program")
            snapshot = json.dumps(self.server.receipt)
        return self.reply(200, snapshot.encode())

    def request_rejection(self, path, query, body):
        if self.command == "GET" and path == self.server.selected_program and self.server.deny_program:
            self.observe_response(path, query, body, 403)
            return 403
        if path == self.server.current_timer and self.command == "POST":
            draft = json.loads(body)
            valid = (self.authorized() and draft.get("Id") == self.server.rule
                     and isinstance(draft.get("RecordNewOnly"), bool)
                     and draft.get("SkipEpisodesInLibrary") == draft["RecordNewOnly"])
            if not valid:
                self.observe_response(path, query, body, 403)
                return 403
            return None
        return super().request_rejection(path, query, body)

    def authorized(self):
        token = self.headers.get("Authorization", "").split('Token="')[-1].split('"')[0]
        return token in self.server.tokens

    def observe_response(self, path, query, body, status, mismatched=False):
        super().observe_response(path, query, body, status, mismatched=mismatched)
        server = self.server
        with server.lock:
            if path == server.current_timer and self.command == "POST":
                draft = json.loads(body)
                server.receipt["edits"].append(dict(path=path, status=status, authorized=self.authorized(),
                                                    newOnly=draft.get("RecordNewOnly")))
            if self.command == "GET" and path in {server.selected_program, server.current_timer, "/LiveTv/Programs"}:
                authorized = self.authorized()
                if path == "/LiveTv/Programs":
                    authorized = authorized and query.get("userid") == server.viewer_id and server.channel in query.get("channelids", "").split(",")
                server.receipt["guideReads"].append(dict(path=path, status=status, authorized=authorized,
                                                         afterEdits=len(server.receipt["edits"])))


class FutureAiringRecordingRelay(SeriesCancellationRelay):
    def do_POST(self):
        if self.path not in {"/fixture/deny-program", "/fixture/allow-program"}:
            return super().do_POST()
        if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
            return self.reply(404)
        with self.server.lock:
            self.server.deny_program = self.path.endswith("deny-program")
            snapshot = json.dumps(self.server.receipt)
        return self.reply(200, snapshot.encode())

    def request_rejection(self, path, query, body):
        if self.command == "GET" and path == self.server.selected_program and self.server.deny_program:
            self.observe_response(path, query, body, 403)
            return 403
        if self.command == "POST" and path == "/LiveTv/Timers":
            draft = json.loads(body)
            if self.authorized() and draft.get("ProgramId") == self.server.program and draft.get("ChannelId") == self.server.channel:
                return None
            self.observe_response(path, query, body, 403)
            return 403
        return super().request_rejection(path, query, body)

    def authorized(self):
        token = self.headers.get("Authorization", "").split('Token="')[-1].split('"')[0]
        return token in self.server.tokens

    def observe_response(self, path, query, body, status, mismatched=False):
        super().observe_response(path, query, body, status, mismatched=mismatched)
        server = self.server
        with server.lock:
            if path == "/LiveTv/Timers" and self.command == "POST":
                draft = json.loads(body)
                server.receipt["reactivations"].append(dict(program=draft.get("ProgramId"), status=status,
                                                           authorized=self.authorized()))
            watches_selected_timer = path == server.selected_timer or (
                server.selected_timer is None and path.startswith("/LiveTv/Timers/"))
            if self.command == "GET" and (watches_selected_timer or path in {"/Users/Me", server.selected_program,
                                                                            server.current_timer, "/LiveTv/Programs", "/LiveTv/Timers/Defaults"}):
                authorized = self.authorized()
                if path == "/LiveTv/Programs":
                    channels = getattr(server, "creation_channels", {server.channel})
                    authorized = (authorized and query.get("userid") == server.viewer_id
                                  and bool(channels.intersection(query.get("channelids", "").split(","))))
                if path.startswith("/LiveTv/Programs/") and getattr(server, "creation_channels", None):
                    authorized = authorized and query.get("userid") == server.viewer_id
                if path == "/LiveTv/Timers/Defaults":
                    authorized = authorized and query.get("programid") == server.program
                server.receipt["recordingReads"].append(dict(path=path, status=status, authorized=authorized,
                                                              afterWrites=len(server.receipt["reactivations"])))


class SeriesCreationRelay(SeriesCancellationRelay):
    def do_POST(self):
        if self.path not in {"/fixture/deny-program", "/fixture/allow-program"}:
            return super().do_POST()
        if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
            return self.reply(404)
        with self.server.lock:
            self.server.deny_program = self.path.endswith("deny-program")
            snapshot = json.dumps(self.server.receipt)
        return self.reply(200, snapshot.encode())

    def request_rejection(self, path, query, body):
        server = self.server
        if self.command == "GET" and path == server.denied_program and server.deny_program:
            self.observe_response(path, query, body, 403)
            return 403
        if self.command == "POST" and path == "/LiveTv/SeriesTimers":
            draft = json.loads(body)
            expected = server.target_modes.get(draft.get("ProgramId"))
            if self.authorized() and expected == (draft.get("RecordNewOnly"), draft.get("SkipEpisodesInLibrary"),
                                                 draft.get("ChannelId")):
                return None
            self.observe_response(path, query, body, 403)
            return 403
        return super().request_rejection(path, query, body)

    def authorized(self):
        token = self.headers.get("Authorization", "").split('Token="')[-1].split('"')[0]
        return token in self.server.tokens

    def observe_response(self, path, query, body, status, mismatched=False):
        super().observe_response(path, query, body, status, mismatched=mismatched)
        server = self.server
        with server.lock:
            if path == "/LiveTv/SeriesTimers" and self.command == "POST":
                draft = json.loads(body)
                server.receipt["creations"].append(dict(program=draft.get("ProgramId"), status=status,
                    authorized=self.authorized(), newOnly=draft.get("RecordNewOnly"),
                    skipRecorded=draft.get("SkipEpisodesInLibrary")))
            if self.command == "GET" and path.startswith(("/Users/Me", "/LiveTv/Programs", "/LiveTv/SeriesTimers/", "/LiveTv/Timers/")):
                authorized = self.authorized()
                if path == "/LiveTv/Programs":
                    authorized = authorized and query.get("userid") == server.viewer_id and server.channel in query.get("channelids", "").split(",")
                if path == "/LiveTv/Timers/Defaults":
                    authorized = authorized and query.get("programid") in server.target_modes
                server.receipt["recordingReads"].append(dict(path=path, status=status, authorized=authorized,
                                                              afterWrites=len(server.receipt["creations"])))


def created_series_snapshot(viewer, viewer_id, stock):
    query = "?" + urlencode({"UserId": viewer_id})
    result = {}
    for name, (_, _, premiere) in CREATE_SERIES_CHOICES.items():
        selected = viewer.request("/LiveTv/Programs/" + stock[name]["program"] + query)
        sibling = viewer.request("/LiveTv/Programs/" + stock[premiere]["program"] + query)
        identifier = selected.get("SeriesTimerId")
        result[name] = dict(selected=selected, sibling=sibling,
                            rule=viewer.request("/LiveTv/SeriesTimers/" + identifier) if identifier else None)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Dedicated simulator identifier.")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--skip-repeat", action="store_true", help="Verify the standalone Guide when the exact rule skips a repeat.")
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--edit-series", action="store_true", help="Verify the standalone Guide refreshes after each precise edit.")
    action.add_argument("--record-skipped", action="store_true", help="Verify recording one exact future skipped Guide airing.")
    action.add_argument("--record-ordinary", action="store_true", help="Verify recording one exact ordinary future Guide airing.")
    action.add_argument("--create-series", action="store_true", help="Verify exact series rule creation from the standalone Guide.")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    options = parser.parse_args()
    skip_repeat = options.skip_repeat or options.edit_series or options.record_skipped
    records_airing = options.record_skipped or options.record_ordinary
    with fixture(options.receipt.resolve().parent, skip_repeat, options.record_ordinary, options.create_series) as (
            address, admin, admin_id):
        version = admin.request("/System/Info/Public")["Version"]
        viewer, viewer_id, password, token = ACTIVE["authorize_viewer"](admin, address, can_manage=True)
        stock, target_rule, other_rule = arrange(admin, admin_id, viewer, viewer_id,
                                                 skip_repeat, options.record_ordinary, options.create_series)
        stock.update(edits=options.edit_series, recordsSkipped=options.record_skipped,
                     recordsOrdinary=options.record_ordinary, createsSeries=options.create_series)
        before = snapshot(viewer, viewer_id, stock)
        print("Stock Jellyfin " + version, flush=True)
        handler = SeriesEditingRelay if options.edit_series else SeriesCancellationRelay
        if records_airing:
            handler = FutureAiringRecordingRelay
        if options.create_series:
            handler = SeriesCreationRelay
        with ThreadingHTTPServer(("127.0.0.1", 0), handler) as relay:
            relay.upstream = urlsplit(address)
            relay.fixture_key = secrets.token_urlsafe(24)
            relay.lock = Lock()
            relay.tokens = {token}
            relay.viewer_id = viewer_id
            relay.deny_current = False
            relay.mismatch_current = False
            relay.mismatched_rule = json.dumps(other_rule).encode()
            relay.current_timer = "/LiveTv/SeriesTimers/" + stock["rule"]
            relay.allowed_deletes = {relay.current_timer}
            relay.receipt = {key: [] for key in ("reads", "writes", "playback")}
            if options.edit_series:
                relay.allowed_deletes = set()
                relay.selected_program = "/LiveTv/Programs/" + stock["selected"]["program"]
                relay.channel = stock["selected"]["channelID"]
                relay.rule = stock["rule"]
                relay.deny_program = False
                relay.receipt.update(edits=[], guideReads=[])
            if records_airing:
                relay.allowed_deletes = set()
                airing = stock["ordinary"] if options.record_ordinary else stock["selected"]
                relay.program = airing["program"]
                relay.channel = airing["channelID"]
                relay.selected_program = "/LiveTv/Programs/" + relay.program
                relay.selected_timer = "/LiveTv/Timers/" + airing["excludedTimer"] if options.record_skipped else None
                relay.deny_program = False
                relay.receipt.update(reactivations=[], recordingReads=[])
            if options.create_series:
                relay.allowed_deletes = set()
                relay.target_modes = {stock[name]["program"]: (new_only, skip_recorded, stock[name]["channelID"])
                                      for name, (new_only, skip_recorded, _) in CREATE_SERIES_CHOICES.items()}
                relay.channel = stock["createNew"]["channelID"]
                relay.denied_program = "/LiveTv/Programs/" + stock["createNew"]["program"]
                relay.deny_program = False
                relay.receipt.update(creations=[], recordingReads=[])
            thread = Thread(target=relay.serve_forever, daemon=True)
            thread.start()
            env = dict(os.environ, **{
                "TEST_RUNNER_MOONFIN_GUIDE_SERIES_CANCEL_URL": f"http://127.0.0.1:{relay.server_port}",
                "TEST_RUNNER_MOONFIN_GUIDE_SERIES_CANCEL_KEY": relay.fixture_key,
                "TEST_RUNNER_MOONFIN_GUIDE_SERIES_CANCEL_PASSWORD": password,
                "TEST_RUNNER_MOONFIN_GUIDE_SERIES_CANCEL_STOCK": json.dumps(stock),
            })
            iphone_test = EDIT_UI_TEST if options.edit_series else UI_TEST
            if options.record_skipped:
                iphone_test = RECORD_SKIPPED_UI_TEST
            if options.record_ordinary:
                iphone_test = RECORD_ORDINARY_UI_TEST
            if options.create_series:
                iphone_test = CREATE_SERIES_UI_TEST
            scheme, tests = "MoonfinNative", (iphone_test,)
            if options.platform == "tvos":
                tv_test = TV_EDIT_UI_TEST if options.edit_series else TV_UI_TEST
                if options.record_skipped:
                    tv_test = TV_RECORD_SKIPPED_UI_TEST
                if options.record_ordinary:
                    tv_test = TV_RECORD_ORDINARY_UI_TEST
                if options.create_series:
                    tv_test = TV_CREATE_SERIES_UI_TEST
                scheme, tests = "MoonfinNativeTV", (ACTIVE["TV_SEED"], tv_test)
                env.update({
                    "TEST_RUNNER_MOONFIN_ACTIVE_DVR_URL": env["TEST_RUNNER_MOONFIN_GUIDE_SERIES_CANCEL_URL"],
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
                relay.shutdown()
                thread.join()
                after = snapshot(viewer, viewer_id, stock)
                if options.record_ordinary:
                    query = urlencode({"UserId": viewer_id})
                    written = viewer.request(relay.selected_program + "?" + query)
                    if written.get("TimerId"):
                        relay.selected_timer = "/LiveTv/Timers/" + written["TimerId"]
                created = created_series_snapshot(viewer, viewer_id, stock) if options.create_series else {}
                options.receipt.write_text(json.dumps({
                    "version": version, "stock": stock, "before": before, "after": after,
                    "targetRuleChannel": target_rule["ChannelId"],
                    **({"savedRule": viewer.request(relay.current_timer)} if options.edit_series else {}),
                    **({"activeTimer": viewer.request(relay.selected_timer)} if records_airing and relay.selected_timer else {}),
                    **({"createdRules": created} if options.create_series else {}),
                    **relay.receipt,
                }, indent=2) + "\n")
            if status == 0:
                summary = json.loads(subprocess.check_output([
                    "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(options.result_bundle.resolve()),
                ]))
                assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
                assert viewer.request("/LiveTv/SeriesTimers/" + stock["otherRule"]) == other_rule
                if options.edit_series:
                    assert after == before
                    assert viewer.request(relay.current_timer) == dict(target_rule, RecordNewOnly=True, SkipEpisodesInLibrary=True)
                    assert relay.receipt["edits"] == [
                        dict(path=relay.current_timer, status=204, authorized=True, newOnly=new_only)
                        for new_only in (False, True)
                    ]
                    assert relay.receipt["writes"] == [
                        dict(method="POST", path=relay.current_timer, status=204, authorized=True) for _ in range(2)
                    ]
                elif options.record_skipped:
                    assert after["rules"] == before["rules"]
                    assert viewer.request(relay.current_timer) == target_rule
                    assert before["timers"]["selected"]["status"] == "Cancelled"
                    assert after["timers"]["selected"] == dict(status="New", rule=stock["rule"])
                    for name in ("sibling", "single", "other"):
                        assert before["timers"][name] == after["timers"][name]
                    assert relay.receipt["writes"] == [dict(method="POST", path="/LiveTv/Timers", status=204, authorized=True)]
                    assert relay.receipt["reactivations"] == [dict(program=relay.program, status=204, authorized=True)]
                elif options.record_ordinary:
                    assert before["rules"] == after["rules"]
                    assert viewer.request(relay.current_timer) == target_rule
                    assert before["timers"]["ordinary"] is None
                    assert after["timers"]["ordinary"] == dict(status="New", rule=None)
                    for name in ("selected", "sibling", "single", "other"):
                        assert before["timers"][name] == after["timers"][name]
                    assert relay.receipt["writes"] == [dict(method="POST", path="/LiveTv/Timers", status=204, authorized=True)]
                    assert relay.receipt["reactivations"] == [dict(program=relay.program, status=204, authorized=True)]
                    assert relay.selected_timer
                    assert [event["path"] for event in relay.receipt["recordingReads"]
                            if event["afterWrites"] == 1 and event["path"].startswith("/LiveTv/Timers/")] == [relay.selected_timer]
                    assert not written.get("SeriesTimerId")
                elif options.create_series:
                    assert before["rules"] == after["rules"]
                    assert viewer.request(relay.current_timer) == target_rule
                    for name in ("selected", "sibling", "single", "other"):
                        assert before["timers"][name] == after["timers"][name]
                    assert relay.receipt["writes"] == [
                        dict(method="POST", path="/LiveTv/SeriesTimers", status=204, authorized=True) for _ in range(3)
                    ]
                    assert relay.receipt["creations"] == [
                        dict(program=stock[name]["program"], status=204, authorized=True,
                             newOnly=new_only, skipRecorded=skip_recorded)
                        for name, (new_only, skip_recorded, _) in CREATE_SERIES_CHOICES.items()
                    ]
                    ids = set()
                    for name, (new_only, skip_recorded, premiere) in CREATE_SERIES_CHOICES.items():
                        state = created[name]
                        identifier = state["rule"]["Id"]
                        assert identifier not in ids and identifier not in before["rules"]
                        ids.add(identifier)
                        assert state["rule"]["ProgramId"] == stock[name]["program"]
                        assert state["rule"]["RecordNewOnly"] is new_only and state["rule"]["SkipEpisodesInLibrary"] is skip_recorded
                        assert state["selected"]["SeriesTimerId"] == state["sibling"]["SeriesTimerId"] == identifier
                        assert bool(state["selected"].get("TimerId")) == (not new_only)
                        assert state["sibling"]["TimerId"]
                        if name == "createNotRecorded":
                            assert state["selected"]["TimerId"] == stock[name]["timer"]
                        assert after["timers"][name]["status"] == ("Cancelled" if new_only else "New")
                        assert after["timers"][premiere] == dict(status="New", rule=identifier)
                else:
                    assert after["rules"] == [stock["otherRule"]]
                    for name in ("selected", "sibling"):
                        assert after["timers"][name] is None or after["timers"][name]["status"] == "Cancelled"
                    for name in ("single", "other"):
                        assert before["timers"][name] == after["timers"][name]
                    assert relay.receipt["writes"] == [dict(method="DELETE", path=relay.current_timer, status=204, authorized=True)]
                assert not relay.receipt["playback"]
            return status


if __name__ == "__main__":
    raise SystemExit(main())
