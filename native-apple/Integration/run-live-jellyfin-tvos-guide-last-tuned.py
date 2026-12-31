#!/usr/bin/env python3
"""Verify native Guide initial focus with two ordinary stock Jellyfin viewers."""

import argparse
from contextlib import ExitStack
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


NATIVE = Path(__file__).resolve().parents[1]
GUIDE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-guide-watch-channel.py"))
ACTIVE = GUIDE["ACTIVE"]
REWIND = GUIDE["REWIND"]
SEED = "MoonfinNativeTVTests/LiveTVChannelPickerTests/testSeedAppleTVStockHomeAccountViewers"
TEST = ("MoonfinNativeTVUITests/LiveTVChannelPickerUITests/"
        "testSiriRemoteStockJellyfinStandaloneGuideRemembersOnlyTheLastPlayingChannel")
OWNER = "guide-owner"
PEER = "guide-peer"


def prepare(media):
    GUIDE["prepare_guide"](media)
    playlist = media / "tuner.m3u"
    playlist.write_text(playlist.read_text().replace('tvg-id="fixture"', 'tvg-id="fixture" tvg-chno="20"')
                        .replace('tvg-id="decoy"', 'tvg-id="decoy" tvg-chno="10"'))


class Relay(GUIDE["GuideWatchRelay"]):
    def reply(self, status, body=b"", content_type="application/json", headers=None):
        if self.command == "POST" and self.path == "/Users/AuthenticateByName" and status == 200:
            authentication = json.loads(body)
            viewer = authentication["User"]["Id"]
            if viewer in self.server.viewers:
                with self.server.lock:
                    token = authentication["AccessToken"]
                    self.server.tokens.add(token)
                    self.server.token_viewers[token] = viewer
        return super().reply(status, body, content_type, headers)

    def viewer(self, query):
        authorization = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        token = authorization[1] if authorization else query.get("api_key")
        return self.server.token_viewers.get(token)

    def request_rejection(self, path, query, body):
        if (self.command == "GET" and path == "/LiveTv/Channels" and self.server.deny_channel
                and query.get("userid") == self.server.viewer_id == self.viewer(query)):
            self.server.deny_channel = False
            self.observe_response(path, query, body, 403)
            return 403
        return super().request_rejection(path, query, body)

    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        with self.server.lock:
            if self.command == "GET" and (path == "/LiveTv/Channels" or
                    path == "/LiveTv/Programs" and query.get("enableimages") == "false"):
                viewer = query.get("userid")
                self.server.receipt["viewerReads"].append(dict(path=path, viewer=viewer,
                                                              authorized=viewer is not None and self.viewer(query) == viewer,
                                                              status=status))
            if self.command in {"POST", "DELETE"} and (
                path.startswith("/UserFavoriteItems/") or "/FavoriteItems/" in path
            ):
                self.server.receipt["favoriteWrites"] += 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    with ExitStack() as cleanup:
        root, tuner, address = ACTIVE["stock_dvr_server"](cleanup, prepare)
        admin = REWIND["DVR"]["Jellyfin"](address)
        REWIND["DVR"]["initialize_server"](admin, secrets.token_urlsafe(18))
        owner, owner_id, owner_password, owner_token = ACTIVE["authorize_viewer"](admin, address, name=OWNER)
        peer, peer_id, peer_password, peer_token = ACTIVE["authorize_viewer"](admin, address, name=PEER)
        ACTIVE["configure_guide"](admin)
        target = ACTIVE["wait_for"](lambda: GUIDE["guide_snapshot"](owner, owner_id),
                                    "Stock Jellyfin did not expose the exact Guide lineup.")
        peer_target = GUIDE["guide_snapshot"](peer, peer_id)
        assert peer_target and peer_target["selected"] == target["selected"] and peer_target["neighbor"] == target["neighbor"]
        target.update(peerName=PEER, peer=peer_id)
        owner.request("/UserFavoriteItems/" + target["neighbor"], "POST")

        def favorites():
            query = lambda user: urlencode({"UserId": user})
            return {
                role: {name: viewer.request(f"/LiveTv/Channels/{target[name]}?{query(user)}")["UserData"]["IsFavorite"]
                       for name in ("selected", "neighbor")}
                for role, viewer, user in (("owner", owner, owner_id), ("peer", peer, peer_id))
            }

        before = favorites()
        assert before == {"owner": {"selected": False, "neighbor": True}, "peer": {"selected": False, "neighbor": False}}
        version = admin.request("/System/Info/Public")["Version"]
        assert not admin.request("/LiveTv/Timers")["Items"]
        tuners_before = ACTIVE["docker"]("logs", tuner).count("Opened tuner channel")
        assert tuners_before == 0
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), Relay))
        network, = json.loads(ACTIVE["docker"]("inspect", tuner))[0]["NetworkSettings"]["Networks"]
        stock, = ACTIVE["docker"]("ps", "--quiet", "--no-trunc", "--filter", "network=" + network,
                                 "--filter", "ancestor=ghcr.io/jellyfin/jellyfin:12.4").splitlines()
        resources = dict(fixtureRoot=str(root), fixtureStock=stock, fixtureTuner=tuner, fixtureNetwork=network,
                         fixtureStockPort=urlsplit(address).port, fixtureRelayPort=relay.server_port)
        print("Stock Jellyfin " + version + " " + json.dumps(resources), flush=True)

        relay.upstream = urlsplit(address)
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.lock = Lock()
        relay.tokens = {owner_token, peer_token}
        relay.token_viewers = {owner_token: owner_id, peer_token: peer_id}
        relay.viewers = {owner_id, peer_id}
        relay.viewer_id = owner_id
        relay.read_path = "/LiveTv/Channels/" + target["neighbor"]
        relay.deny_channel = False
        relay.playback_info = False
        relay.ipad_preview = False
        relay.content_size_device = None
        relay.receipt = dict(reads=[], prepares=[], guide=[], events=[], recordingWrites=0, favoriteWrites=0,
                             viewerReads=[], segments=0, sawShortWindow=False, windowSeconds=0)
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        endpoint = f"http://127.0.0.1:{relay.server_port}"
        environment = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_TV_HOME_ACCOUNT_URL": endpoint,
            "TEST_RUNNER_MOONFIN_TV_HOME_ACCOUNT_EAST_NAME": OWNER,
            "TEST_RUNNER_MOONFIN_TV_HOME_ACCOUNT_EAST_PASSWORD": owner_password,
            "TEST_RUNNER_MOONFIN_TV_HOME_ACCOUNT_WEST_NAME": PEER,
            "TEST_RUNNER_MOONFIN_TV_HOME_ACCOUNT_WEST_PASSWORD": peer_password,
            "TEST_RUNNER_MOONFIN_STANDALONE_GUIDE_WATCH_URL": endpoint,
            "TEST_RUNNER_MOONFIN_STANDALONE_GUIDE_WATCH_KEY": relay.fixture_key,
            "TEST_RUNNER_MOONFIN_STANDALONE_GUIDE_WATCH_AIRINGS": json.dumps(target),
        })
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                "-only-testing:" + SEED, "-only-testing:" + TEST,
            ], env=environment).returncode
        finally:
            tuners_after = ACTIVE["docker"]("logs", tuner).count("Opened tuner channel")
            after = favorites()
            timers = len(admin.request("/LiveTv/Timers")["Items"])
            with relay.lock:
                receipt = dict(version=version, target=target, beforeFavorites=before, afterFavorites=after,
                               initialTunerOpens=tuners_before, finalTunerOpens=tuners_after, remainingTimers=timers,
                               **resources, **relay.receipt)
            args.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
        if status == 0:
            assert tuners_after == 1 and timers == 0 and before == after
            assert receipt["segments"] > 0 and receipt["favoriteWrites"] == receipt["recordingWrites"] == 0
            assert {entry["item"].replace("-", "").lower() for entry in receipt["prepares"]} == {target["selected"]}
            assert [row["phase"] for row in receipt["events"] if row["phase"] != "progress"] == ["start", "stop", "close"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
