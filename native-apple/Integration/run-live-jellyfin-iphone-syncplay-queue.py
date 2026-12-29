#!/usr/bin/env python3
"""Verify the native SyncPlay queue on stock Jellyfin with a separate owner and exact JoinGroups viewer."""

import argparse
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import selectors
import socket
import subprocess
import time
from threading import Event, Lock, Thread
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
LEAVE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-syncplay-leave.py"))
SyncPlayRelay = LEAVE["SyncPlayRelay"]
GROUP, OWNER, GUEST, TITLE = (LEAVE[key] for key in ("GROUP", "OWNER", "GUEST", "TITLE"))
TEST = "MoonfinNativeUITests/PlaybackChromeUITests/testStockJellyfinEditsOnlyTheExactUpcomingSyncPlayDuplicate"
MODE_TEST = "MoonfinNativeUITests/PlaybackChromeUITests/testStockJellyfinConfirmsGroupQueueModesWithoutChangingPlayback"
TV_MODE_TEST = "MoonfinNativeTVUITests/TVSyncPlayPlaybackUITests/testAppleTVConfirmsGroupQueueModesWithoutChangingPlayback"
TV_TEST = "MoonfinNativeTVUITests/TVSyncPlayPlaybackUITests/testAppleTVEditsOnlyTheExactUpcomingSyncPlayDuplicate"
TV_SEED = "MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVJellyfinSyncPlayGuest"
MOVE, REMOVE = "/SyncPlay/MovePlaylistItem", "/SyncPlay/RemoveFromPlaylist"
REPEAT, SHUFFLE = "/SyncPlay/SetRepeatMode", "/SyncPlay/SetShuffleMode"
MODE_STEPS = {
    "hold-repeat": (REPEAT, "RepeatOne", True),
    "deny-all": (REPEAT, "RepeatAll", False),
    "allow-all": (REPEAT, "RepeatAll", True),
    "allow-off": (REPEAT, "RepeatNone", True),
    "hold-shuffle": (SHUFFLE, "Shuffle", True),
    "deny-sorted": (SHUFFLE, "Sorted", False),
    "allow-sorted": (SHUFFLE, "Sorted", True),
}
OCCURRENCE_CONTROLS = {"hold-move", "release-move", "allow-move", "deny-remove", "allow-remove"}
MODE_CONTROLS = set(MODE_STEPS) | {"release-mode"}
CONTROLS = {"start", "prepare-paused", "finish"} | OCCURRENCE_CONTROLS | MODE_CONTROLS

OWNER_SOCKET = """
const socket = new WebSocket(process.env.MOONFIN_FIXTURE_OWNER_SOCKET);
socket.addEventListener("open", () => console.log(JSON.stringify({open:true})));
socket.addEventListener("message", event => {
  const envelope = JSON.parse(event.data);
  const update = envelope.Data;
  if (envelope.MessageType === "SyncPlayGroupUpdate" && update?.Type === "PlayQueue") {
    const queue = update.Data;
    console.log(JSON.stringify({group: update.GroupId,
      ids: queue.Playlist.map(item => item.PlaylistItemId),
      items: queue.Playlist.map(item => item.ItemId),
      index: queue.PlayingItemIndex,
      repeat: queue.RepeatMode, shuffle: queue.ShuffleMode,
      position: queue.StartPositionTicks, reason: queue.Reason}));
  }
});
socket.addEventListener("close", () => process.exit(0));
socket.addEventListener("error", () => process.exit(1));
const keepalive = setInterval(() => {
  if (socket.readyState === WebSocket.OPEN) socket.send(JSON.stringify({MessageType:"KeepAlive"}));
}, 10000);
process.on("SIGTERM", () => { clearInterval(keepalive); socket.close(); });
"""


def wait_for(predicate, message, timeout=12):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if result := predicate():
            return result
        time.sleep(0.1)
    raise RuntimeError(message)


class OwnerObserver:
    def __init__(self, cleanup, address, owner, group_id):
        endpoint = urlsplit(address)
        token = re.search(r'\bToken="([^"]+)"', owner.authorization)[1]
        device = re.search(r'\bDeviceId="([^"]+)"', owner.authorization)[1]
        query = urlencode({"ApiKey": token, "deviceId": device})
        environment = dict(os.environ, MOONFIN_FIXTURE_OWNER_SOCKET=f"ws://{endpoint.netloc}/socket?{query}")
        self.group_id = group_id
        self.ready = Event()
        self.lock = Lock()
        self.receipts = []
        self.process = subprocess.Popen(["node", "--input-type=module", "-e", OWNER_SOCKET],
                                        text=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=environment)
        self.thread = Thread(target=self.read, daemon=True)
        self.thread.start()
        cleanup.callback(self.stop)
        if not self.ready.wait(8):
            raise RuntimeError("The independent stock owner socket did not open.")

    def read(self):
        for line in self.process.stdout:
            envelope = json.loads(line)
            if envelope.get("open"):
                self.ready.set()
            elif envelope.get("group") == self.group_id:
                with self.lock:
                    self.receipts.append(envelope)

    def latest(self):
        with self.lock:
            return self.receipts[-1] if self.receipts else None

    def stop(self):
        if self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
        self.thread.join(timeout=3)
        self.process.stdout.close()


def queue_event(payload):
    envelope = json.loads(payload)
    update = envelope.get("Data") or {}
    if envelope.get("MessageType") == "SyncPlayGroupUpdate" and update.get("Type") == "PlayQueue":
        snapshot = update["Data"]
        return dict(group=update["GroupId"], ids=[item["PlaylistItemId"] for item in snapshot["Playlist"]],
                    items=[item["ItemId"] for item in snapshot["Playlist"]], position=snapshot.get("StartPositionTicks"),
                    index=snapshot["PlayingItemIndex"], repeat=snapshot.get("RepeatMode"),
                    shuffle=snapshot.get("ShuffleMode"), reason=snapshot.get("Reason"))
    return None


def frame_length(data):
    if len(data) < 2:
        return None
    length = data[1] & 127
    header = 2 if length < 126 else 4 if length == 126 else 10
    if len(data) < header:
        return None
    if header > 2:
        length = int.from_bytes(data[2:header], "big")
    offset = header + (4 if data[1] & 128 else 0)
    return offset, offset + length


class QueueRelay(SyncPlayRelay):
    def exchange(self):
        path = urlsplit(self.path).path
        if path.startswith("/fixture/") and path.rsplit("/", 1)[1] in CONTROLS:
            fixture = self.server
            if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != fixture.fixture_key:
                return self.reply(404)
            action = path.rsplit("/", 1)[1]
            if (action in MODE_CONTROLS and fixture.feature != "modes"
                    or action in OCCURRENCE_CONTROLS and fixture.feature != "occurrence"):
                return self.reply(404)
            if action == "start":
                fixture.start_group()
            elif action == "prepare-paused":
                fixture.prepare_paused()
            if action == "hold-move":
                initial = fixture.companion.latest()
                current, first, target = initial["ids"]
                assert initial["index"] == 0 and set(initial["items"]) == {fixture.receipt["item"]}
                with fixture.lock:
                    fixture.receipt.update(initialOrder=initial["ids"], target=target, current=current, survivingDuplicate=first)
                    fixture.hold_match = {"ids": [current, target, first]}
            with fixture.lock:
                fixture.mode = action
                fixture.mode_dispatched = False
                if action == "hold-repeat":
                    fixture.hold_match = {"repeat": "RepeatOne", "reason": "RepeatMode"}
                    fixture.release_queue.clear()
                elif action == "hold-shuffle":
                    fixture.hold_match = {"shuffle": "Shuffle", "reason": "ShuffleMode"}
                    fixture.release_queue.clear()
            if action in {"release-move", "release-mode"}:
                fixture.release_queue.set()
            return self.reply(200, json.dumps(fixture.snapshot()).encode())
        if path == "/fixture/state":
            if self.command != "GET" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            return self.reply(200, json.dumps(self.server.snapshot()).encode())
        if path.startswith("/fixture/") and path != "/fixture/start":
            return self.reply(404)
        return super().exchange()

    def frame_event(self, payload):
        return queue_event(payload)

    def bridge_socket(self):
        # Relay stock bytes unchanged, holding only the approved queue broadcast.
        self.close_connection = True
        fixture = self.server
        endpoint = fixture.upstream
        with socket.create_connection((endpoint.hostname, endpoint.port), timeout=10) as upstream:
            headers = [(name, value) for name, value in self.headers.items() if name.lower() != "host"]
            request = f"{self.requestline}\r\nHost: {endpoint.netloc}\r\n"
            request += "".join(f"{name}: {value}\r\n" for name, value in headers) + "\r\n"
            upstream.sendall(request.encode("iso-8859-1"))
            upstream.settimeout(None)
            buffer = bytearray()
            held = []
            upgraded = False
            with selectors.DefaultSelector() as selector:
                selector.register(self.connection, selectors.EVENT_READ)
                selector.register(upstream, selectors.EVENT_READ)
                try:
                    idle_until = time.monotonic() + 90
                    while time.monotonic() < idle_until:
                        if held and fixture.release_queue.is_set():
                            for packet in held:
                                self.connection.sendall(packet)
                            held.clear()
                        for event, _ in selector.select(timeout=0.15):
                            data = event.fileobj.recv(65536)
                            if not data:
                                return
                            idle_until = time.monotonic() + 90
                            if event.fileobj == self.connection:
                                upstream.sendall(data)
                                continue
                            buffer.extend(data)
                            if not upgraded:
                                marker = buffer.find(b"\r\n\r\n")
                                if marker < 0:
                                    continue
                                header = bytes(buffer[:marker + 4])
                                self.connection.sendall(header)
                                if not header.startswith(b"HTTP/1.1 101"):
                                    self.connection.sendall(buffer[marker + 4:])
                                    return
                                del buffer[:marker + 4]
                                upgraded = True
                            while bounds := frame_length(buffer):
                                start, end = bounds
                                if len(buffer) < end:
                                    break
                                packet = bytes(buffer[:end])
                                del buffer[:end]
                                if packet[0] == 0x81 and not (packet[1] & 128) and fixture.hold_match:
                                    try:
                                        update = self.frame_event(packet[start:])
                                    except (UnicodeDecodeError, json.JSONDecodeError):
                                        update = None
                                    with fixture.lock:
                                        if (update and update["group"] == fixture.group_id
                                                and all(update[key] == value for key, value in fixture.hold_match.items())
                                                and not fixture.release_queue.is_set()):
                                            if fixture.feature == "modes":
                                                fixture.receipt["heldModes"][fixture.mode] = update
                                            else:
                                                fixture.receipt["heldQueue"] = update
                                            held.append(packet)
                                            continue
                                if held:
                                    held.append(packet)
                                else:
                                    self.connection.sendall(packet)
                except (BrokenPipeError, ConnectionResetError):
                    return

    def request_rejection(self, path, query, payload):
        fixture = self.server
        if self.command == "POST" and path in {REPEAT, SHUFFLE} and fixture.feature == "modes":
            body = json.loads(payload or b"{}")
            with fixture.lock:
                expected = MODE_STEPS.get(fixture.mode)
                allowed = (expected and self.authorized() and not fixture.mode_dispatched
                           and path == expected[0] and body == {"Mode": expected[1]})
                if allowed:
                    fixture.mode_dispatched = True
            if not allowed or not expected[2]:
                self.record(path, body, 403)
                return 403
        if self.command == "POST" and path in {MOVE, REMOVE}:
            body = json.loads(payload or b"{}")
            target = fixture.receipt.get("target")
            if path == MOVE:
                expected = {"PlaylistItemId": target, "NewIndex": 1 if fixture.mode == "hold-move" else 2}
                allowed = fixture.mode in {"hold-move", "allow-move"}
            else:
                expected = {"PlaylistItemIds": [target], "ClearPlaylist": False, "ClearPlayingItem": False}
                allowed = fixture.mode == "allow-remove"
            if not (target and self.authorized() and body == expected and allowed):
                self.record(path, body, 403)
                return 403
        return super().request_rejection(path, query, payload)

    def observe_response(self, path, query, payload, status):
        super().observe_response(path, query, payload, status)
        if self.command not in {"POST", "DELETE", "PUT", "PATCH"}:
            return
        allowed = {"/Users/AuthenticateByName", "/Sessions/Capabilities", "/Sessions/Capabilities/Full",
                   "/SyncPlay/Join", "/SyncPlay/Ping", "/SyncPlay/Ready", "/SyncPlay/Buffering",
                   "/Sessions/Playing", "/Sessions/Playing/Progress"}
        allowed.update({REPEAT, SHUFFLE} if self.server.feature == "modes" else {MOVE, REMOVE})
        if path not in allowed and not path.endswith("/PlaybackInfo"):
            with self.server.lock:
                self.server.receipt["otherWrites"].append(path)

    def record(self, path, payload, status):
        with self.server.lock:
            self.server.receipt["events"].append(dict(path=path, status=status, authorized=self.authorized(),
                item=payload.get("ItemId"), session=payload.get("PlaySessionId"), ticks=payload.get("PositionTicks"),
                paused=payload.get("IsPaused"), occurrence=payload.get("PlaylistItemId"),
                index=payload.get("NewIndex"), removals=payload.get("PlaylistItemIds"),
                clear=payload.get("ClearPlaylist"), clearPlaying=payload.get("ClearPlayingItem"),
                requestedMode=payload.get("Mode")))

    do_GET = do_POST = do_HEAD = do_DELETE = exchange


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    parser.add_argument("--platform", choices=("iphone", "tvos"), default="iphone")
    parser.add_argument("--feature", choices=("occurrence", "modes"), default="occurrence")
    args = parser.parse_args()
    apple_tv = args.platform == "tvos"
    mode_test = args.feature == "modes"
    scheme = "MoonfinNativeTV" if apple_tv else "MoonfinNative"
    tests = [TV_SEED, TV_MODE_TEST if mode_test else TV_TEST] if apple_tv else [MODE_TEST if mode_test else TEST]

    with ExitStack() as cleanup:
        admin, address, owner, guest, guest_id, password, group_id, item = LEAVE["stock"](cleanup)
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), QueueRelay))
        relay.upstream = urlsplit(address)
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.viewer_id = guest_id
        relay.owner = owner
        relay.group_id = group_id
        relay.tokens = set()
        relay.lock = Lock()
        relay.mode = "allow"
        relay.refuse_leave = True
        relay.release_queue = Event()
        relay.hold_match = {}
        relay.feature = args.feature
        relay.mode_dispatched = False
        relay.companion = None
        companion_cleanup = cleanup.enter_context(ExitStack())
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], id=group_id, name=GROUP,
                             item=item, title=TITLE, owner=OWNER, guest=GUEST, events=[], otherWrites=[], ownerSetup=[])
        if mode_test:
            relay.receipt["heldModes"] = {}

        def start_group():
            assert set(LEAVE["group"](owner, group_id)["Participants"]) == {OWNER, GUEST}
            relay.companion = OwnerObserver(companion_cleanup, address, owner, group_id)
            owner.request("/SyncPlay/SetNewQueue", "POST",
                          {"PlayingQueue": [item, item, item], "PlayingItemPosition": 1 if mode_test else 0,
                           "StartPositionTicks": LEAVE["POSITION"]})
            relay.receipt["ownerSetup"].append("SetNewQueue")
            wait_for(relay.companion.latest, "The stock owner did not receive the exact real queue.")

        def prepare_paused():
            owner.request("/SyncPlay/Unpause", "POST")
            relay.receipt["ownerSetup"].append("Unpause")
            wait_for(lambda: LEAVE["group"](owner, group_id)["State"] == "Playing",
                     "Stock did not enter Playing during controlled owner setup.", timeout=4)
            owner.request("/SyncPlay/Pause", "POST")
            relay.receipt["ownerSetup"].append("Pause")

        def snapshot():
            current = LEAVE["group"](owner, group_id)
            with relay.lock:
                return dict(**relay.receipt, stock=current, ownerQueue=relay.companion.latest() if relay.companion else None)

        relay.start_group = start_group
        relay.prepare_paused = prepare_paused
        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        cleanup.callback(relay.release_queue.set)
        url = f"http://127.0.0.1:{relay.server_port}"
        environment = dict(os.environ, TEST_RUNNER_MOONFIN_SYNCPLAY_QUEUE_URL=url,
                           TEST_RUNNER_MOONFIN_SYNCPLAY_QUEUE_PASSWORD=password,
                           TEST_RUNNER_MOONFIN_SYNCPLAY_QUEUE_KEY=relay.fixture_key)
        if mode_test:
            environment["TEST_RUNNER_MOONFIN_SYNCPLAY_QUEUE_FEATURE"] = "modes"
        if apple_tv:
            guest_token = re.search(r'\bToken="([^"]+)"', guest.authorization)[1]
            relay.tokens.add(guest_token)
            environment.update(TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_URL=url,
                               TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_USER=guest_id,
                               TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_TOKEN=guest_token,
                               TEST_RUNNER_MOONFIN_SYNCPLAY_QUEUE_USER=guest_id)
        try:
            status = subprocess.run(["xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", scheme, "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *["-only-testing:" + test for test in tests],
            ], env=environment).returncode
        finally:
            receipt = snapshot()
            receipt["ownerQueueHistory"] = relay.companion.receipts if relay.companion else []
            args.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                         "--path", str(args.result_bundle.resolve())]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
            assert not relay.receipt["otherWrites"]
            if mode_test:
                assert set(relay.receipt["heldModes"]) == {"hold-repeat", "hold-shuffle"}
            else:
                assert relay.receipt["heldQueue"]["ids"] == relay.hold_match["ids"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
