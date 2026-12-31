#!/usr/bin/env python3
"""Verify exact stock channel Watch or read-only iPad Guide previews."""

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
REWIND = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-live-rewind.py"))
ACTIVE = REWIND["FIXTURE"]
TEST = ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
        "testStockJellyfinStandaloneGuideDistinguishesAiringsAndWatchesTheirExactLiveChannel")
TV_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
           "testSiriRemoteStockJellyfinStandaloneGuideWatchesTheSelectedAiringsLiveChannel")
IPAD_TEST = ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
             "testStockJellyfinIPadStandaloneGuidePreviewsTheExactAiringAcrossWidths")
IPAD_LARGE_TEXT_TEST = ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
                        "testStockJellyfinIPadStandaloneTimelineUsesLiveAccessibilityTextSize")
PAST = "Earlier Guide Watch Airing"
CURRENT = "Current Guide Watch Airing"
FUTURE = "Upcoming Guide Watch Airing"
CHANNEL = "DVR Channel"
NEIGHBOR = "Decoy DVR Channel"
FUTURE_PREVIEW = "The exact future guide airing follows the fictional night crew."


def prepare_guide(media, ipad_preview=False):
    ACTIVE["prepare_media"](media)
    ACTIVE["add_decoy_airing"](media)
    guide_path = media / "guide.xml"
    guide = ET.parse(guide_path)
    root = guide.getroot()
    old = root.find("programme")
    root.remove(old)
    now = datetime.now(timezone.utc)
    windows = ((PAST, -62, -35), (CURRENT, -32, 31), (FUTURE, 31, 66))
    for title, start, end in windows:
        airing = ET.SubElement(root, "programme", channel="fixture",
                               start=(now + timedelta(minutes=start)).strftime("%Y%m%d%H%M%S %z"),
                               stop=(now + timedelta(minutes=end)).strftime("%Y%m%d%H%M%S %z"))
        ET.SubElement(airing, "title").text = title
        if ipad_preview and title == FUTURE:
            ET.SubElement(airing, "desc").text = FUTURE_PREVIEW
    guide.write(guide_path, encoding="utf-8", xml_declaration=True)


def guide_snapshot(viewer, user, ipad_preview=False):
    now = datetime.now(timezone.utc)
    query = urlencode({"UserId": user})
    lineup = {row["Name"]: row["Id"] for row in viewer.request("/LiveTv/Channels?" + query)["Items"]}
    if set(lineup) != {CHANNEL, NEIGHBOR}:
        return None
    window = {"UserId": user, "MinEndDate": (now - timedelta(hours=3)).isoformat(),
              "MaxStartDate": (now + timedelta(hours=3)).isoformat()}
    if ipad_preview:
        window["Fields"] = "Overview"
    programmes = {row["Name"]: row for row in viewer.request("/LiveTv/Programs?" + urlencode(window))["Items"]}
    if not {PAST, CURRENT, FUTURE}.issubset(programmes):
        return None
    assert all(programmes[title]["ChannelId"] == lineup[CHANNEL] for title in (PAST, CURRENT, FUTURE))
    assert not any(row.get("TimerId") for row in programmes.values())
    snapshot = dict(channel=CHANNEL, selected=lineup[CHANNEL], neighbor=lineup[NEIGHBOR], viewer=user,
                    current=CURRENT, future=FUTURE, past=PAST)
    if ipad_preview:
        assert programmes[FUTURE].get("Overview") == FUTURE_PREVIEW, programmes[FUTURE].get("Overview")
        snapshot["futureOverview"] = FUTURE_PREVIEW
    return snapshot


class GuideWatchRelay(REWIND["RewindRelay"]):
    def authorized(self, query):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return bool(token and token[1] in self.server.tokens) or query.get("api_key") in self.server.tokens

    def do_POST(self):
        if self.server.content_size_device and self.path.startswith("/fixture/content-size/"):
            sizes = {"standard": "large", "larger": "accessibility-extra-extra-extra-large"}
            size = sizes.get(self.path.rsplit("/", 1)[-1])
            if size is None or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            command = ["xcrun", "simctl", "ui", self.server.content_size_device, "content_size"]
            subprocess.run([*command, size], check=True, stdout=subprocess.DEVNULL)
            applied = subprocess.check_output(command, text=True).strip()
            with self.server.lock:
                self.server.receipt["ipadContentSizes"].append(applied)
            return self.reply(200, json.dumps({"size": applied}).encode())
        if self.path not in {"/fixture/deny-channel", "/fixture/allow-channel"}:
            return self.exchange()
        if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
            return self.reply(404)
        with self.server.lock:
            self.server.deny_channel = self.path.endswith("deny-channel")
            state = json.dumps(self.server.receipt).encode()
        return self.reply(200, state)

    def request_rejection(self, path, query, body):
        if (self.server.ipad_preview and self.command == "GET" and path == "/LiveTv/Programs"
                and "minenddate" in query and (query.get("userid") != self.server.viewer_id or not self.authorized(query))):
            self.observe_response(path, query, body, 403)
            return 403
        if (self.command == "GET" and path == self.server.read_path
                and (self.server.deny_channel or query.get("userid") != self.server.viewer_id or not self.authorized(query))):
            self.observe_response(path, query, body, 403)
            return 403
        return None

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        with self.server.lock:
            if self.command == "GET" and path.startswith("/LiveTv/Channels/"):
                self.server.receipt["reads"].append(dict(path=path, viewer=query.get("userid"), status=status,
                                                         authorized=self.authorized(query)))
            elif path.endswith("/PlaybackInfo"):
                self.server.receipt["prepares"].append(dict(item=path.split("/")[2], status=status,
                                                            authorized=self.authorized(query)))
            elif path == "/LiveTv/Programs" and query.get("enableimages") == "false" and "minenddate" in query:
                self.server.receipt["guide"].append(dict(start=query["minenddate"], end=query["maxstartdate"]))
                if self.server.ipad_preview:
                    self.server.receipt["ipadGuideReads"].append(dict(
                        channels=sorted(query.get("channelids", "").split(",")), start=query["minenddate"],
                        end=query["maxstartdate"], viewer=query.get("userid"), authorized=self.authorized(query),
                        status=status,
                    ))
            elif self.server.ipad_preview and self.command == "GET" and path.startswith("/LiveTv/Programs/"):
                self.server.receipt["ipadPreviewReads"].append(path)
            elif (self.server.ipad_preview and self.command in {"POST", "DELETE"}
                  and (path.startswith("/UserFavoriteItems/") or "/FavoriteItems/" in path)):
                self.server.receipt["ipadFavoriteWrites"].append(path)
            elif (path.lower().startswith(("/videos/", "/livetv/livestreamfiles/"))
                  and path.endswith((".ts", ".m4s", ".mp4")) and 200 <= status < 300):
                self.server.receipt["segments"] += 1
            elif self.command in {"POST", "DELETE", "PUT"} and path.startswith(("/LiveTv/Timers", "/LiveTv/SeriesTimers")):
                self.server.receipt["recordingWrites"] += 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Dedicated simulator identifier.")
    parser.add_argument("--platform", choices=("iphone", "ipad", "ipad-large-text", "tvos"), default="iphone")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with ExitStack() as cleanup:
        ipad_large_text = args.platform == "ipad-large-text"
        ipad_preview = ipad_large_text or args.platform == "ipad"
        _, tuner, address = ACTIVE["stock_dvr_server"](cleanup, lambda media: prepare_guide(media, ipad_preview))
        admin = REWIND["DVR"]["Jellyfin"](address)
        REWIND["DVR"]["initialize_server"](admin, secrets.token_urlsafe(18))
        viewer, user, password, token = ACTIVE["authorize_viewer"](admin, address)
        ACTIVE["configure_guide"](admin)
        target = ACTIVE["wait_for"](lambda: guide_snapshot(viewer, user, ipad_preview),
                                    "Stock Jellyfin did not expose all three Guide airings.")
        verifies_favorites = ipad_preview or args.platform == "tvos"
        if verifies_favorites:
            viewer.request("/UserFavoriteItems/" + target["selected"], "POST")

        def favorites():
            query = urlencode({"UserId": user})
            return {name: viewer.request(f"/LiveTv/Channels/{target[name]}?" + query)["UserData"]["IsFavorite"]
                    for name in ("selected", "neighbor")}

        before_favorites = favorites() if verifies_favorites else None
        version = admin.request("/System/Info/Public")["Version"]
        initial_tuner_opens = ACTIVE["docker"]("logs", tuner).count("Opened tuner channel")
        assert not admin.request("/LiveTv/Timers")["Items"] and initial_tuner_opens == 0
        print("Stock Jellyfin " + version, flush=True)

        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), GuideWatchRelay))
        relay.upstream = urlsplit(address)
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.lock = Lock()
        relay.tokens = {token}
        relay.viewer_id = user
        relay.read_path = "/LiveTv/Channels/" + target["selected"]
        relay.deny_channel = False
        relay.playback_info = False
        relay.ipad_preview = ipad_preview
        relay.content_size_device = args.device if ipad_large_text else None
        relay.receipt = dict(reads=[], prepares=[], guide=[], events=[], recordingWrites=0,
                             segments=0, sawShortWindow=False, windowSeconds=0)
        if ipad_preview:
            tuner_networks = json.loads(ACTIVE["docker"]("inspect", tuner))[0]["NetworkSettings"]["Networks"]
            assert len(tuner_networks) == 1
            network = next(iter(tuner_networks))
            containers = ACTIVE["docker"]("ps", "--quiet", "--no-trunc", "--filter", "network=" + network,
                                          "--filter", "ancestor=ghcr.io/jellyfin/jellyfin:12.4").splitlines()
            assert len(containers) == 1
            relay.receipt.update(ipadGuideReads=[], ipadPreviewReads=[], ipadFavoriteWrites=[],
                                 fixtureStock=containers[0], fixtureTuner=tuner, fixtureNetwork=network,
                                 fixtureStockPort=urlsplit(address).port, fixtureRelayPort=relay.server_port)
        if ipad_large_text:
            relay.receipt["ipadContentSizes"] = []
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)

        env = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_STANDALONE_GUIDE_WATCH_URL": f"http://127.0.0.1:{relay.server_port}",
            "TEST_RUNNER_MOONFIN_STANDALONE_GUIDE_WATCH_KEY": relay.fixture_key,
            "TEST_RUNNER_MOONFIN_STANDALONE_GUIDE_WATCH_PASSWORD": password,
            "TEST_RUNNER_MOONFIN_STANDALONE_GUIDE_WATCH_AIRINGS": json.dumps(target),
        })
        scheme, tests = "MoonfinNative", (TEST,)
        if ipad_preview:
            tests = (IPAD_LARGE_TEXT_TEST if ipad_large_text else IPAD_TEST,)
            env["TEST_RUNNER_MOONFIN_IPAD_GUIDE_PREVIEW"] = "1"
            if ipad_large_text:
                env["TEST_RUNNER_MOONFIN_IPAD_GUIDE_LARGE_TEXT"] = "1"
        if args.platform == "tvos":
            scheme, tests = "MoonfinNativeTV", (ACTIVE["TV_SEED"], TV_TEST)
            env.update({
                "TEST_RUNNER_MOONFIN_ACTIVE_DVR_URL": env["TEST_RUNNER_MOONFIN_STANDALONE_GUIDE_WATCH_URL"],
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
            final_tuner_opens = ACTIVE["docker"]("logs", tuner).count("Opened tuner channel")
            after = guide_snapshot(viewer, user, ipad_preview)
            remaining_timers = len(admin.request("/LiveTv/Timers")["Items"])
            after_favorites = favorites() if verifies_favorites else None
            with relay.lock:
                args.receipt.write_text(json.dumps({
                    "version": version, "target": target, "after": after,
                    "initialTunerOpens": initial_tuner_opens, "finalTunerOpens": final_tuner_opens,
                    "remainingTimers": remaining_timers, "beforeFavorites": before_favorites,
                    "afterFavorites": after_favorites, **relay.receipt,
                }, indent=2) + "\n")
        if status == 0:
            result = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
            ]))
            assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (len(tests), 0, 0)
            assert target == after and remaining_timers == 0
            if verifies_favorites:
                assert before_favorites == after_favorites == {"selected": True, "neighbor": False}
            if ipad_preview:
                assert initial_tuner_opens == final_tuner_opens == 0
                assert not any(relay.receipt[field] for field in (
                    "prepares", "events", "segments", "recordingWrites", "ipadFavoriteWrites", "ipadPreviewReads",
                ))
                return status
            assert final_tuner_opens == 1
            assert relay.receipt["segments"] > 0 and relay.receipt["recordingWrites"] == 0
            assert {entry["item"].replace("-", "").lower() for entry in relay.receipt["prepares"]} == {target["selected"]}
            lifecycle = [event["phase"] for event in relay.receipt["events"] if event["phase"] != "progress"]
            assert lifecycle == ["start", "stop", "close"], lifecycle
        return status


if __name__ == "__main__":
    raise SystemExit(main())
