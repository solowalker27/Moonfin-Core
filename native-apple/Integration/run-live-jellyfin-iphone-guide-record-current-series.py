#!/usr/bin/env python3
"""Check current-airing Series Recording in the standalone Apple Guide against stock Jellyfin."""

import argparse
import json
import os
import runpy
import secrets
import subprocess
from contextlib import ExitStack
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Lock, Thread
from urllib.parse import urlencode, urlsplit
from xml.etree import ElementTree as ET

NATIVE = Path(__file__).resolve().parents[1]
SERIES = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-guide-series-cancel.py"))
FULLSCREEN = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-record-series.py"))
ACTIVE = SERIES["ACTIVE"]
DVR = ACTIVE["DVR"]
TEST = ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
        "testStockJellyfinStandaloneGuideCreatesOnlyTheChosenCurrentSeriesRules")
TV_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
           "testSiriRemoteStandaloneGuideCreatesOnlyTheChosenCurrentSeriesRules")
CHOICES = {
    "createNew": ("fixture", "DVR Channel", "Telescope Workshop", True, True, True),
    "createAll": ("all", "Garden DVR Channel", "Garden Reports", False, False, False),
    "createNotRecorded": ("not-recorded", "City DVR Channel", "City Diaries", False, False, True),
}
OTHER = "Paper Observatory"
TUNER = ACTIVE["TUNER"].replace('self.path != "/channel.ts"', 'self.path not in ("/channel.ts", "/all.ts", "/not-recorded.ts")').replace(
    'print("Opened tuner channel", flush=True)', 'print("Opened tuner channel", self.path, flush=True)'
)


def add_episode(guide, channel, series, provider, number, start, duration, is_new):
    program = ET.SubElement(guide, "programme", channel=channel,
                            start=start.strftime("%Y%m%d%H%M%S %z"),
                            stop=(start + timedelta(minutes=duration)).strftime("%Y%m%d%H%M%S %z"))
    FULLSCREEN["series_episode"](program, series, number, is_new)
    program.find("./episode-num[@system='dd_progid']").text = f"{provider}.{number:04d}"


def prepare(media):
    ACTIVE["prepare_media"](media)
    ACTIVE["add_decoy_airing"](media)
    guide = ET.parse(media / "guide.xml")
    xml = guide.getroot()
    xml.remove(guide.find("programme"))
    now = datetime.now(timezone.utc)
    for index, (channel, label, title, repeat, _, _) in enumerate(CHOICES.values(), 1):
        if channel != "fixture":
            with (media / "tuner.m3u").open("a") as playlist:
                playlist.write(f'#EXTINF:-1 tvg-id="{channel}" tvg-name="{label}",{label}\n'
                               f'http://tuner:8080/{channel}.ts\n')
            ET.SubElement(ET.SubElement(xml, "channel", id=channel), "display-name").text = label
        provider = f"EP9000000{index}"
        add_episode(xml, channel, title, provider, 1, now - timedelta(minutes=2), 18, not repeat)
        add_episode(xml, channel, title, provider, 2, now + timedelta(minutes=21), 6, True)
    add_episode(xml, "decoy", OTHER, "EP90000004", 1, now + timedelta(minutes=43), 8, True)
    guide.write(media / "guide.xml", encoding="utf-8", xml_declaration=True)


def programs(viewer, user):
    listing = FULLSCREEN["listing"](viewer, "/LiveTv/Programs", user)
    current = {name: sorted((row for row in listing if row["Name"] == title and row.get("IsSeries")),
                            key=lambda row: row["StartDate"])
               for name, (_, _, title, _, _, _) in CHOICES.items()}
    other = [row for row in listing if row["Name"] == OTHER and row.get("IsSeries")]
    single = [row for row in listing if row["Name"] == ACTIVE["DECOY_TITLE"]]
    if all(len(rows) == 2 for rows in current.values()) and len(other) == len(single) == 1:
        return current, other[0], single[0]
    return None


def selected_state(viewer, user, program):
    selected = viewer.request("/LiveTv/Programs/" + program["Id"] + "?" + urlencode(dict(UserId=user)))
    timer_id, rule_id = selected.get("TimerId"), selected.get("SeriesTimerId")
    return dict(program=selected,
                timer=viewer.request("/LiveTv/Timers/" + timer_id) if timer_id else None,
                rule=viewer.request("/LiveTv/SeriesTimers/" + rule_id) if rule_id else None)


def seed(viewer, user):
    current, other, single = ACTIVE["wait_for"](
        lambda: programs(viewer, user), "Stock Jellyfin did not import the exact current and future test episodes."
    )
    one_time = current["createNotRecorded"][0]
    for program, route in ((one_time, "Timers"), (single, "Timers"), (other, "SeriesTimers")):
        draft = viewer.request("/LiveTv/Timers/Defaults?" + urlencode(dict(ProgramId=program["Id"])))
        draft.update(PrePaddingSeconds=0, PostPaddingSeconds=0)
        viewer.request("/LiveTv/" + route, "POST", draft)
    ACTIVE["wait_for"](lambda: (state := selected_state(viewer, user, one_time))["program"].get("Status") == "InProgress"
                       and state["timer"].get("Status") == "InProgress",
                       "The single current timer did not start recording.")
    return current, other, single


def snapshot(viewer, user, current, other, single):
    return dict(current={key: dict(selected=selected_state(viewer, user, airing),
                                   sibling=selected_state(viewer, user, sibling))
                         for key, (airing, sibling) in current.items()},
                other=selected_state(viewer, user, other), single=selected_state(viewer, user, single))


def verify(before, after, events, initial_tunes, final_tunes):
    assert after["other"] == before["other"] and after["single"] == before["single"]
    assert not events["playback"] and len(events["writes"]) == len(events["creations"]) == len(CHOICES)
    assert initial_tunes == ["/not-recorded.ts"] and sorted(final_tunes) == ["/all.ts", "/not-recorded.ts"]
    for name, (_, _, _, repeat, new_only, skip_recorded) in CHOICES.items():
        old, new = before["current"][name], after["current"][name]
        selected, rule, timer = (new["selected"][key] for key in ("program", "rule", "timer"))
        airing = old["selected"]["program"]
        assert bool(selected.get("IsRepeat")) == repeat and old["selected"]["rule"] is None
        assert selected["SeriesTimerId"] == rule["Id"]
        assert all(rule[key] == airing[key] for key in ("ChannelId", "StartDate", "EndDate"))
        assert rule["ProgramId"] == airing["Id"]
        assert rule["RecordNewOnly"] == new_only and rule["SkipEpisodesInLibrary"] == skip_recorded
        assert dict(program=airing["Id"], status=204, authorized=True, newOnly=new_only,
                    skipRecorded=skip_recorded) in events["creations"]
        if repeat:
            assert timer is None and not selected.get("TimerId") and not selected.get("Status")
        else:
            assert timer["Id"] == selected["TimerId"] and timer["SeriesTimerId"] == rule["Id"]
            assert timer["ProgramId"] == airing["Id"]
            assert selected["Status"] == timer["Status"] == "InProgress"
        if previous := old["selected"]["timer"]:
            assert timer["Id"] == previous["Id"] and previous["Status"] == "InProgress"
        assert new["sibling"]["timer"]["SeriesTimerId"] == rule["Id"]
        assert new["sibling"]["timer"]["Status"] == "New"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Dedicated simulator identifier.")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with ExitStack() as cleanup:
        _, tuner, address = ACTIVE["stock_dvr_server"](cleanup, prepare, tuner_script=TUNER)
        admin = DVR["Jellyfin"](address)
        DVR["initialize_server"](admin, secrets.token_urlsafe(18))
        version = admin.request("/System/Info/Public")["Version"]
        ACTIVE["configure_guide"](admin, tuner_count=2)
        viewer, user, password, token = ACTIVE["authorize_viewer"](admin, address, can_manage=True)
        current, other, single = seed(viewer, user)
        before = snapshot(viewer, user, current, other, single)

        def tuner_opens():
            return [line.split()[-1] for line in ACTIVE["docker"]("logs", tuner).splitlines()
                    if line.startswith("Opened tuner channel ")]

        initial_tunes = tuner_opens()
        def airing_fixture(airing):
            return dict(title=airing["Name"], episode=airing.get("EpisodeTitle"), program=airing["Id"],
                        channelID=airing["ChannelId"])

        stock = dict(selected=airing_fixture(other), sibling=airing_fixture(other), other=airing_fixture(other),
                     single=airing_fixture(single), rule=before["other"]["rule"]["Id"],
                     createsSeries=True, createsCurrentSeries=True)
        for name, (airing, _) in current.items():
            stock[name] = airing_fixture(airing)
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), SERIES["SeriesCreationRelay"]))
        relay.upstream = urlsplit(address)
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.lock = Lock()
        relay.tokens = {token}
        relay.viewer_id = user
        relay.current_timer = None
        relay.deny_current = relay.mismatch_current = relay.deny_program = False
        relay.allowed_deletes = set()
        relay.denied_program = "/LiveTv/Programs/" + current["createNew"][0]["Id"]
        relay.target_modes = {airing["Id"]: (*CHOICES[name][-2:], airing["ChannelId"]) for name, (airing, _) in current.items()}
        relay.creation_channels = {channel for _, _, channel in relay.target_modes.values()}
        relay.channel = current["createNew"][0]["ChannelId"]
        relay.receipt = {key: [] for key in ("reads", "writes", "playback", "creations", "recordingReads")}
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        env = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_GUIDE_SERIES_CANCEL_URL": f"http://127.0.0.1:{relay.server_port}",
            "TEST_RUNNER_MOONFIN_GUIDE_SERIES_CANCEL_KEY": relay.fixture_key,
            "TEST_RUNNER_MOONFIN_GUIDE_SERIES_CANCEL_PASSWORD": password,
            "TEST_RUNNER_MOONFIN_GUIDE_SERIES_CANCEL_STOCK": json.dumps(stock),
        })
        scheme, tests = "MoonfinNative", (TEST,)
        if args.platform == "tvos":
            scheme, tests = "MoonfinNativeTV", (ACTIVE["TV_SEED"], TV_TEST)
            env.update({
                "TEST_RUNNER_MOONFIN_ACTIVE_DVR_URL": env["TEST_RUNNER_MOONFIN_GUIDE_SERIES_CANCEL_URL"],
                "TEST_RUNNER_MOONFIN_ACTIVE_DVR_USER_ID": user,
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
            after = snapshot(viewer, user, current, other, single)
            final_tunes = tuner_opens()
            with relay.lock:
                events = relay.receipt.copy()
                args.receipt.write_text(json.dumps(dict(version=version, before=before, after=after,
                    initialTunes=initial_tunes, finalTunes=final_tunes, **events), indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
            ]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
            verify(before, after, events, initial_tunes, final_tunes)
        return status


if __name__ == "__main__":
    raise SystemExit(main())
