#!/usr/bin/env python3
"""Verify saved recording to Series and episodes navigation on stock Jellyfin for iPhone and Apple TV."""

import argparse
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path, PurePosixPath
import re
import runpy
import secrets
import subprocess
from threading import Event, Lock, Thread
from urllib.parse import parse_qs, urlencode, urlsplit
from xml.etree import ElementTree as ET

NATIVE = Path(__file__).resolve().parents[1]
WATCHED = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-recording-watched.py"))
LIBRARY = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
ACTIVE = WATCHED["ACTIVE"]
DVR = WATCHED["DVR"]
SIBLING = "A Map of the Harbor"
TEST = (WATCHED["TEST_SUITE"] + "testStockJellyfinCompletedRecordingOpensItsOwnSavedSeriesAndReturns")
TV_TEST = ("MoonfinNativeTVUITests/MoonbaseIncompleteRecordingsUITests/"
           "testAppleTVRemoteOpensItsExactCompletedDVRSeriesAndReturns")


def sibling_episode(root, admin, viewer, user, recorded):
    file = root / "config" / PurePosixPath(recorded["Path"]).relative_to("/config")
    sibling = file.with_name(f"{WATCHED['SERIES']} S03E08 {SIBLING}.ts")
    os.link(file, sibling)
    metadata = ET.Element("episodedetails")
    for key, value in (("title", SIBLING), ("showtitle", WATCHED["SERIES"]), ("season", "3"), ("episode", "8")):
        ET.SubElement(metadata, key).text = value
    ET.ElementTree(metadata).write(sibling.with_suffix(".nfo"), encoding="utf-8", xml_declaration=True)
    admin.request("/Library/Refresh", "POST")
    series = recorded["SeriesId"]
    query = "?" + urlencode(dict(UserId=user))

    def recorded_pair():
        rows = viewer.request(f"/Shows/{series}/Episodes" + query)["Items"]
        if not any(row["Id"] == recorded["Id"] for row in rows):
            return None
        child = next((row for row in rows if row["Name"] == SIBLING and row["SeriesId"] == series), None)
        if child is None:
            return None
        exact = WATCHED["detail"](viewer, user, child["Id"])
        return exact if exact["SeriesId"] == series and exact["IndexNumber"] == 8 else None

    return ACTIVE["wait_for"](recorded_pair, "Stock did not index the exact second DVR episode.", attempts=55)


class SeriesRelay(LIBRARY["LibraryRelay"]):
    def exchange(self):
        path = urlsplit(self.path).path
        server = self.server
        if path in {"/fixture/deny-series", "/fixture/mismatch-series", "/fixture/allow-series",
                    "/fixture/hold-series", "/fixture/release-series"}:
            if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
                return self.reply(404)
            with server.lock:
                server.mode = path.rsplit("/", 1)[-1]
                if server.mode == "hold-series":
                    server.released.clear()
                if server.mode == "release-series":
                    server.mode = "allow-series"
                    server.released.set()
                state = json.dumps(server.receipt).encode()
            return self.reply(200, state)
        if self.command == "GET" and path == server.parent_route and server.mode != "allow-series":
            query = {name.lower(): values[0] for name, values in parse_qs(urlsplit(self.path).query).items()}
            if server.mode == "deny-series":
                self.observe_response(path, query, None, 403)
                return self.reply(403)
            if server.mode == "mismatch-series":
                self.observe_response(path, query, None, 200, substitute=True)
                return self.reply(200, server.substitute)
            self.observe_response(path, query, None, 0, pending=True)
            if not server.released.wait(24):
                return self.reply(504)
        return super().exchange()

    def catalog_rejection(self, path, query):
        return None

    def observe_response(self, path, query, body, status, substitute=False, pending=False):
        server = self.server
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        with server.lock:
            if self.command == "GET" and (path in {server.parent_route, server.episode_route} or path.startswith("/Shows/")):
                server.receipt["reads"].append(dict(path=path, viewer=query.get("userid"), status=status,
                    authorized=bool(token and token[1] in server.tokens), substitute=substitute, pending=pending))
            if self.command in {"POST", "PUT", "DELETE"} and path.startswith((
                "/LiveTv/Timers", "/LiveTv/SeriesTimers", "/LiveTv/Recordings", "/UserPlayedItems",
            )):
                server.receipt["writes"].append(path)
            if path.startswith(("/Sessions/Playing", "/LiveStreams/", "/Videos/")) or path.endswith(("/PlaybackInfo", ".m3u8")):
                server.receipt["playback"].append(path)

    do_GET = do_POST = do_HEAD = do_DELETE = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Dedicated simulator.")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with ExitStack() as cleanup:
        root, tuner, address = ACTIVE["stock_dvr_server"](cleanup, WATCHED["prepare_episode"])
        admin = DVR["Jellyfin"](address)
        admin_id = DVR["initialize_server"](admin, secrets.token_urlsafe(18))
        viewer, user, password, token = ACTIVE["authorize_viewer"](admin, address)
        recording, _ = WATCHED["GUIDE"]["completed_recording"](
            admin, admin_id, viewer, user, programme_title=WATCHED["SERIES"], episode_title=WATCHED["EPISODE"],
        )
        sibling = sibling_episode(root, admin, viewer, user, recording)
        query = "?" + urlencode(dict(UserId=user))
        series = viewer.request("/Items/" + recording["SeriesId"] + query)
        season, = viewer.request(f"/Shows/{series['Id']}/Seasons" + query)["Items"]
        assert series["Type"] == "Series" and series["Name"] == WATCHED["SERIES"] and series["Id"] == recording["SeriesId"]
        assert season["Id"] == sibling["SeasonId"] == recording["SeasonId"]
        assert recording["Id"] != sibling["Id"] and sibling["Type"] == recording["Type"] == "Episode"
        assert all(item.get("Status") in (None, "Completed") and not item.get("TimerId") for item in (recording, sibling))

        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), SeriesRelay))
        relay.upstream = urlsplit(address)
        relay.lock = Lock()
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.viewer_id = user
        relay.tokens = {token}
        relay.mode = "allow-series"
        relay.released = Event()
        relay.parent_route = "/Items/" + series["Id"]
        relay.episode_route = "/LiveTv/Recordings/" + recording["Id"]
        relay.substitute = json.dumps(viewer.request("/Items/" + season["Id"] + query)).encode()
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], viewer=user,
            recording=recording["Id"], title=recording["Name"], sibling=sibling["Name"], siblingID=sibling["Id"],
            series=series["Id"], seriesTitle=series["Name"], season=season["Id"], seasonTitle=season["Name"],
            reads=[], writes=[], playback=[])
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        cleanup.callback(relay.released.set)
        initial_opens = ACTIVE["docker"]("logs", tuner).count("Opened tuner channel")
        env = dict(os.environ, TEST_RUNNER_MOONFIN_DVR_SERIES_URL=f"http://127.0.0.1:{relay.server_port}",
                   TEST_RUNNER_MOONFIN_DVR_SERIES_PASSWORD=password, TEST_RUNNER_MOONFIN_DVR_SERIES_KEY=relay.fixture_key)
        scheme, tests = "MoonfinNative", (TEST,)
        if args.platform == "tvos":
            scheme, tests = "MoonfinNativeTV", (ACTIVE["TV_SEED"], TV_TEST)
            env.update({
                "TEST_RUNNER_MOONFIN_ACTIVE_DVR_URL": env["TEST_RUNNER_MOONFIN_DVR_SERIES_URL"],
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
            final_opens = ACTIVE["docker"]("logs", tuner).count("Opened tuner channel")
            with relay.lock:
                args.receipt.write_text(json.dumps(dict(**relay.receipt, initialTunerOpens=initial_opens,
                                                        finalTunerOpens=final_opens), indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
            ]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
            assert initial_opens == final_opens == 1 and not relay.receipt["writes"] and not relay.receipt["playback"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
