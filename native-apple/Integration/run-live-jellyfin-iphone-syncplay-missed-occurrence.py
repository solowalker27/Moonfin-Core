#!/usr/bin/env python3
"""Verify confirmed predecessor Stop on an iPhone’s paused stock SyncPlay successor."""

import argparse
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
import secrets
import socket
from threading import Event, Lock, Thread
from urllib.parse import urlsplit

REJOIN = runpy.run_path(Path(__file__).with_name("run-live-jellyfin-iphone-syncplay-rejoin.py"))
LABEL = "iphone-syncplay-missed-occurrence"
SELECTOR = "MoonfinNativeTests/LiveSyncPlayTests/testPausedIPhoneRejoinRetiresTheExactPredecessorBeforeTheAuthorizedSuccessor"


class MissedOccurrenceRelay(REJOIN["RejoinRelay"]):
    def control(self, action):
        if action not in {"interrupt-again", "retry-refused", "accept-stop", "refuse-stop"}:
            return super().control(action)
        fixture = self.server
        if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != fixture.fixture_key:
            return self.reply(404)
        with fixture.lock:
            if action == "interrupt-again":
                if fixture.phase != 1 or fixture.guest_socket is None:
                    return self.reply(409)
                fixture.phase = 2
                fixture.allow_connect.clear()
                fixture.release_queue.clear()
                fixture.release_stop.clear()
                fixture.receipt.update(heldOccurrence=None, heldTicks=None, heldStop=None, acknowledgedPausedRejoin=False)
                guest_socket = fixture.guest_socket
            elif action == "retry-refused":
                if fixture.phase != 2 or not fixture.receipt["refusedStop"]:
                    return self.reply(409)
                fixture.phase = 3
                fixture.release_queue.clear()
                fixture.release_stop.clear()
                fixture.refuse_stop = False
                fixture.receipt.update(heldOccurrence=None, heldTicks=None, heldStop=None, acknowledgedPausedRejoin=False)
            else:
                if not fixture.receipt["heldStop"] or fixture.release_stop.is_set():
                    return self.reply(409)
                fixture.refuse_stop = action == "refuse-stop"
                fixture.release_stop.set()
            body = json.dumps(fixture.receipt).encode()
        if action == "interrupt-again":
            guest_socket.shutdown(socket.SHUT_RDWR)
        return self.reply(200, body)

    def request_rejection(self, path, query, body):
        fixture = self.server
        if path != "/Sessions/Playing/Stopped" or self.viewer() != "guest" or not fixture.interrupted.is_set():
            return None
        values = json.loads(body or b"{}")
        with fixture.lock:
            phase = fixture.phase
            predecessor_index = 0 if phase == 1 else 1
            predecessor = fixture.originals[predecessor_index]
            if values.get("ItemId") != predecessor or fixture.receipt["heldStop"] is not None:
                return None
            session = fixture.receipt["starts"]["guest"][predecessor_index]
            stop = {"item": values.get("ItemId"), "source": values.get("MediaSourceId"),
                    "session": values.get("PlaySessionId")}
            if stop != {"item": predecessor, "source": predecessor, "session": session}:
                return 422
            fixture.receipt["heldStop"] = stop
        if not fixture.release_stop.wait(9):
            return 504
        with fixture.lock:
            if fixture.refuse_stop:
                fixture.receipt["refusedStop"] = stop
                return 403
        return None

    def observe_response(self, path, query, body, status):
        fixture = self.server
        if (fixture.interrupted.is_set() and self.viewer() == "guest" and self.command == "GET"
                and status == 200 and path == f"/Users/{fixture.identities['guest']}/Items/{self.destination}"):
            with fixture.lock:
                field = "ordinaryTargetReads" if fixture.receipt["heldStop"] else "approvedTargets"
                fixture.receipt[field].append(self.destination)
        # Each response proves its exact authorized item at fixture setup. The common relay checks
        # Start and Stop identity using one movie, so use this relay’s two-item authorization.
        if path in {"/Sessions/Playing", "/Sessions/Playing/Stopped"} and self.command == "POST":
            role = self.viewer()
            if role:
                values = json.loads(body or b"{}")
                with fixture.lock:
                    accepted = 200 <= status < 300 and values.get("ItemId") in fixture.originals
                    if not accepted or values.get("MediaSourceId") != values.get("ItemId"):
                        fixture.receipt["unexpectedMediaReports"].append(path)
                    field = "stops" if path.endswith("/Stopped") else "starts"
                    fixture.receipt[field].setdefault(role, []).append(values.get("PlaySessionId"))
            return
        super().observe_response(path, query, body, status)

    @property
    def destination(self):
        return self.server.originals[1 if self.server.phase == 1 else 0]

    def observe_rejoin_frame(self, frame, start):
        fixture = self.server
        if fixture.phase != 3 or frame[0] != 0x81 or frame[1] & 128:
            return
        packet = json.loads(frame[start:])
        if packet.get("MessageType") != "SyncPlayCommand":
            return
        action = packet["Data"]
        with fixture.lock:
            if action["Command"] == "Stop" and action["PlaylistItemId"] == fixture.receipt["heldOccurrence"]:
                fixture.receipt["revokedOccurrence"] = action["PlaylistItemId"]

    def is_authoritative_queue(self, frame, start):
        if frame[0] != 0x81 or frame[1] & 128:
            return False
        packet = json.loads(frame[start:])
        if packet.get("MessageType") != "SyncPlayGroupUpdate":
            return False
        update = packet["Data"]
        fixture = self.server
        with fixture.lock:
            if update["Type"] == "GroupJoined":
                state = update["Data"]["State"]
                fixture.receipt["acknowledgedPausedRejoin"] = state == "Paused"
                fixture.receipt["preReleaseFrames"].append({"event": "GroupJoined", "phase": fixture.phase, "state": state})
            if update["Type"] != "PlayQueue" or not fixture.receipt["acknowledgedPausedRejoin"]:
                return False
            queue = update["Data"]
            current = queue["Playlist"][queue["PlayingItemIndex"]]
            position = 170_000_000 if fixture.phase == 1 else 230_000_000
            if not (queue["Reason"] == "NewPlaylist" and queue["PlayingItemIndex"] == (1 if fixture.phase == 1 else 0)
                    and not queue["IsPlaying"] and queue["StartPositionTicks"] == position
                    and current["ItemId"] == self.destination):
                return False
            state = {"event": "PlayQueue", "phase": fixture.phase, "positionTicks": position, "item": current["ItemId"],
                     "occurrence": current["PlaylistItemId"]}
            fixture.receipt["preReleaseFrames"].append(state)
            fixture.receipt["heldOccurrence"] = current["PlaylistItemId"]
            fixture.receipt["heldTicks"] = position
            return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    parser.add_argument("--edl-plugin", type=Path, required=True)
    parser.add_argument("--xctestrun", type=Path, required=True)
    parser.add_argument("--result", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    options = parser.parse_args()
    assert (options.edl_plugin / "Jellyfin.Plugin.Edl.dll").is_file()
    with ExitStack() as cleanup:
        address, identities, credentials, version = REJOIN["stock"](
            cleanup, options.edl_plugin, ("Missed Occurrence First", "Missed Occurrence Second"), LABEL)
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), MissedOccurrenceRelay))
        relay.upstream = urlsplit(address)
        relay.identities = identities
        relay.originals = (credentials["MOONFIN_SYNCPLAY_REJOIN_ITEM"], credentials["MOONFIN_SYNCPLAY_REJOIN_SUCCESSOR"])
        relay.item = relay.originals[0]
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.viewer_id = identities["guest"]
        relay.tokens = set()
        relay.viewer_tokens = {}
        relay.lock = Lock()
        relay.guest_socket = None
        relay.interrupted = Event()
        relay.allow_connect = Event()
        relay.release_queue = Event()
        relay.release_stop = Event()
        relay.phase = 1
        relay.refuse_stop = False
        relay.receipt = dict(jellyfin=version, authorizedOriginals=relay.originals,
                             independentlyAuthorizedEDL=REJOIN["EDL"].splitlines(),
                             heldOccurrence=None, heldTicks=None, acknowledgedPausedRejoin=False, preReleaseFrames=[],
                             heldStop=None, refusedStop=None, revokedOccurrence=None, approvedTargets=[], ordinaryTargetReads=[],
                             guestReadyTicks=[], guestReadyOccurrences=[], guestReadyPlaying=[], guestWrites=[], guestJoins=0,
                             starts={}, stops={}, playbackInfo={}, unexpectedMediaReports=[], edlRequests=0,
                             transcodeRequests=0)
        worker = Thread(target=relay.serve_forever, daemon=True)
        worker.start()
        cleanup.callback(worker.join)
        cleanup.callback(relay.shutdown)
        cleanup.callback(relay.release_queue.set)
        cleanup.callback(relay.allow_connect.set)
        cleanup.callback(relay.release_stop.set)
        environment = credentials | {"MOONFIN_LIVE_JELLYFIN_URL": f"http://127.0.0.1:{relay.server_port}",
                                     "MOONFIN_SYNCPLAY_REJOIN_KEY": relay.fixture_key}
        print(f"Stock Jellyfin {version} independently authorized both original sidecars for both viewers.", flush=True)
        try:
            REJOIN["DOWNLOAD"]["run_hosted_test"](options.device, options.xctestrun.resolve(), options.result.resolve(),
                                                  environment, SELECTOR)
        finally:
            options.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
        assert not relay.receipt["unexpectedMediaReports"]


if __name__ == "__main__":
    main()
