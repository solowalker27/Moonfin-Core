#!/usr/bin/env python3
"""Verify a Jellyfin channel Favorite from the native standalone Apple Guide."""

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
from tempfile import TemporaryDirectory
from threading import Lock, Thread
from urllib.parse import urlencode, urlsplit
import xml.etree.ElementTree as ET


NATIVE = Path(__file__).resolve().parents[1]
ACTIVE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-active-recording.py"))
BROWSE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
TEST = ("MoonfinNativeUITests/LiveTVChannelPickerUITests/"
        "testStockJellyfinStandaloneGuideFavoritesOnlyTheSelectedAiringChannel")
TV_TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
           "testSiriRemoteStockJellyfinStandaloneGuideFavoritesOnlyTheSelectedAiringChannel")
TARGET = "A Favorite Fixture Channel"
NEIGHBOR = "B Favorite Neighbor Channel"
TITLE = "Favorite Fixture Airing"
VIEWER = "guide-viewer"
PEER = "guide-peer"


def guide_files(media):
    now = datetime.now(timezone.utc)
    listing = ET.Element("tv")
    lines = ["#EXTM3U"]
    for index, (name, title) in enumerate(((TARGET, TITLE), (NEIGHBOR, "Favorite Neighbor Airing")), 1):
        channel = f"favorite.fixture.{index}"
        lines.extend([f'#EXTINF:-1 tvg-id="{channel}" tvg-name="{name}",{name}',
                      f"http://127.0.0.1:8096/guide-favorite-not-played/{channel}"])
        row = ET.SubElement(listing, "channel", id=channel)
        ET.SubElement(row, "display-name").text = name
        airing = ET.SubElement(listing, "programme", channel=channel,
                               start=(now - timedelta(minutes=5)).strftime("%Y%m%d%H%M%S %z"),
                               stop=(now + timedelta(minutes=35)).strftime("%Y%m%d%H%M%S %z"))
        ET.SubElement(airing, "title").text = title
    (media / "tuner.m3u").write_text("\n".join(lines) + "\n")
    ET.ElementTree(listing).write(media / "guide.xml", encoding="utf-8", xml_declaration=True)


def stock_server(cleanup):
    root = Path(cleanup.enter_context(TemporaryDirectory(prefix="stock-guide-favorites-")))
    for name in ("config", "cache", "media"):
        (root / name).mkdir()
    guide_files(root / "media")
    docker = ACTIVE["docker"]
    container = docker(
        "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
        "--mount", f"type=bind,source={root / 'config'},target=/config",
        "--mount", f"type=bind,source={root / 'cache'},target=/cache",
        "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
        "ghcr.io/jellyfin/jellyfin:12.4",
    )
    cleanup.callback(docker, "stop", container)
    return root, container, "http://" + docker("port", container, "8096/tcp")


def channel_path(identity):
    return "/LiveTv/Channels/" + identity


def channel_favorite(viewer, viewer_id, identity):
    payload = viewer.request(channel_path(identity) + "?" + urlencode({"UserId": viewer_id}))
    assert payload["Id"] == identity and isinstance(payload["UserData"]["IsFavorite"], bool)
    return payload["UserData"]["IsFavorite"]


def arrange(admin, viewer, viewer_id, peer, peer_id):
    ACTIVE["configure_guide"](admin)
    query = "?" + urlencode({"UserId": viewer_id})
    airing = ACTIVE["wait_for"](
        lambda: next((row for row in viewer.request("/LiveTv/Programs" + query)["Items"] if row["Name"] == TITLE), None),
        "Jellyfin did not import the current synthetic airing.",
    )
    channels = {row["Name"]: row["Id"] for row in viewer.request("/LiveTv/Channels" + query)["Items"]}
    assert channels[TARGET] == airing["ChannelId"] and channels[TARGET] != channels[NEIGHBOR]
    viewer.request("/UserFavoriteItems/" + channels[NEIGHBOR], "POST")
    peer.request("/UserFavoriteItems/" + channels[TARGET], "POST")
    return dict(selected=channels[TARGET], neighbor=channels[NEIGHBOR], title=TITLE, channel=TARGET, viewer=viewer_id)


def snapshot(viewer, viewer_id, peer, peer_id, target):
    return {label: {name: channel_favorite(client, user, target[name]) for name in ("selected", "neighbor")}
            for label, client, user in (("viewer", viewer, viewer_id), ("peer", peer, peer_id))}


class FixtureRelay(BROWSE["LibraryRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def authorized(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return bool(token and token[1] in self.server.tokens)

    def do_POST(self):
        if self.path not in {"/fixture/deny-channel", "/fixture/allow-channel"}:
            return self.exchange()
        if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
            return self.reply(404)
        with self.server.lock:
            self.server.deny_channel = self.path.endswith("deny-channel")
            state = json.dumps(self.server.receipt).encode()
        return self.reply(200, state)

    do_DELETE = BROWSE["LibraryRelay"].exchange

    def request_rejection(self, path, query, body):
        if (self.command == "GET" and path == self.server.read_path
                and (self.server.deny_channel or query.get("userid") != self.server.viewer_id or not self.authorized())):
            self.observe_response(path, query, body, 403)
            return 403
        if (self.command in {"POST", "DELETE"} and path.startswith("/UserFavoriteItems/")
                and (path != self.server.write_path or not self.authorized())):
            self.observe_response(path, query, body, 403)
            return 403
        return None

    def observe_response(self, path, query, body, status):
        event = dict(method=self.command, path=path, status=status, authorized=self.authorized(), viewer=query.get("userid"))
        with self.server.lock:
            if path.startswith("/UserFavoriteItems/"):
                self.server.receipt["writes"].append(event)
            elif self.command == "GET" and path.startswith("/LiveTv/Channels/"):
                self.server.receipt["reads"].append(event)
            elif path == "/LiveTv/Programs" and query.get("enableimages") == "false" and "minenddate" in query:
                self.server.receipt["guide"].append(dict(start=query["minenddate"], end=query["maxstartdate"]))
            elif (path.startswith(("/Sessions/Playing", "/LiveStreams/", "/Videos/"))
                  or path.endswith(("/PlaybackInfo", ".m3u8"))):
                self.server.receipt["playback"].append(event)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        if status == 200 and urlsplit(self.path).path == self.server.read_path:
            favorite = json.loads(body)["UserData"]["IsFavorite"]
            with self.server.lock:
                event = next(event for event in reversed(self.server.receipt["reads"])
                             if event["path"] == self.server.read_path and event["status"] == 200 and "favorite" not in event)
                event["favorite"] = favorite
        return super().reply(status, body, content_type, headers)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="Dedicated simulator identifier.")
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with ExitStack() as cleanup:
        _, _, address = stock_server(cleanup)
        admin = ACTIVE["DVR"]["Jellyfin"](address)
        ACTIVE["DVR"]["initialize_server"](admin, secrets.token_urlsafe(18))
        viewer, viewer_id, password, token = ACTIVE["authorize_viewer"](admin, address, name=VIEWER)
        peer, peer_id, _, _ = ACTIVE["authorize_viewer"](admin, address, name=PEER)
        target = arrange(admin, viewer, viewer_id, peer, peer_id)
        version = admin.request("/System/Info/Public")["Version"]
        before = snapshot(viewer, viewer_id, peer, peer_id, target)
        assert before == {"viewer": {"selected": False, "neighbor": True}, "peer": {"selected": True, "neighbor": False}}
        print("Stock Jellyfin " + version, flush=True)

        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), FixtureRelay))
        relay.upstream = urlsplit(address)
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.lock = Lock()
        relay.tokens = {token}
        relay.viewer_id = viewer_id
        relay.deny_channel = False
        relay.read_path = channel_path(target["selected"])
        relay.write_path = "/UserFavoriteItems/" + target["selected"]
        relay.receipt = {key: [] for key in ("reads", "writes", "guide", "playback")}
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)

        env = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_GUIDE_STOCK_FAVORITE_URL": f"http://127.0.0.1:{relay.server_port}",
            "TEST_RUNNER_MOONFIN_GUIDE_STOCK_FAVORITE_KEY": relay.fixture_key,
            "TEST_RUNNER_MOONFIN_GUIDE_STOCK_FAVORITE_PASSWORD": password,
            "TEST_RUNNER_MOONFIN_GUIDE_STOCK_FAVORITE_AIRING": json.dumps(target),
        })
        scheme, tests = "MoonfinNative", (TEST,)
        if args.platform == "tvos":
            scheme, tests = "MoonfinNativeTV", (ACTIVE["TV_SEED"], TV_TEST)
            env.update({
                "TEST_RUNNER_MOONFIN_ACTIVE_DVR_URL": env["TEST_RUNNER_MOONFIN_GUIDE_STOCK_FAVORITE_URL"],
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
            after = snapshot(viewer, viewer_id, peer, peer_id, target)
            with relay.lock:
                args.receipt.write_text(json.dumps({
                    "version": version, "target": target, "before": before, "after": after, **relay.receipt,
                }, indent=2) + "\n")
        if status == 0:
            result = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle.resolve()),
            ]))
            assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (len(tests), 0, 0)
            assert after == before and not relay.receipt["playback"]
            assert [event["method"] for event in relay.receipt["writes"]] == ["POST", "DELETE"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
