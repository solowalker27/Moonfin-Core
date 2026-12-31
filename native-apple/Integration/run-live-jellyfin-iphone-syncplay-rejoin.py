#!/usr/bin/env python3
"""Verify the signed iPhone’s exact SyncPlay rejoin on stock two-viewer Jellyfin."""

import argparse
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import re
import runpy
import secrets
import selectors
import shutil
import socket
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
import time
from urllib.parse import parse_qs, urlencode, urlsplit

SCRIPTS = Path(__file__).resolve().parent
LEAVE = runpy.run_path(SCRIPTS / "run-live-jellyfin-iphone-syncplay-leave.py")
QUEUE = runpy.run_path(SCRIPTS / "run-live-jellyfin-iphone-syncplay-queue.py")
DOWNLOAD = runpy.run_path(SCRIPTS / "run-download-edition-fixture.py")
TITLE = "Exact SyncPlay Rejoin Fixture"
EDL = "0 4 0\n12 14 3\n"
SELECTOR = "MoonfinNativeTests/LiveSyncPlayTests/testPausedIPhoneRejoinWaitsForTheExactOriginalOccurrenceAndSourceClock"
ACTIVE_SELECTOR = "MoonfinNativeTests/LiveSyncPlayTests/testPlayingIPhoneRejoinWaitsForTheExactOccurrenceAndStockUnpause"


def stock(cleanup, edl_plugin, titles=(TITLE,), fixture_label="iphone-syncplay-rejoin"):
    root = Path(cleanup.enter_context(TemporaryDirectory(prefix="stock-syncplay-rejoin-")))
    (root / "cache").mkdir()
    shutil.copytree(edl_plugin, root / "config" / "plugins" / "Edl")
    for index, title in enumerate(titles):
        media = root / "media" / "movies" / (title + " (2025)")
        media.mkdir(parents=True)
        clip = media / (media.name + ".mp4")
        LEAVE["LIVE"]["run"](
            "ffmpeg", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=duration=56:size=320x180:rate=24",
            "-f", "lavfi", "-i", f"sine=frequency={470 + 220 * index}:duration=56",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "ultrafast",
            "-c:a", "aac", "-movflags", "+faststart", str(clip),
        )
        clip.with_suffix(".nfo").write_text(f"<movie><title>{title}</title><year>2025</year></movie>\n")
        clip.with_suffix(".edl").write_text(EDL)
        sidecars = media / "edl"
        sidecars.mkdir()
        (sidecars / (clip.stem + ".edl")).write_text(EDL)
    docker = LEAVE["docker"]
    container = docker("run", "--detach", "--rm", "--label", f"org.moonfin.fixture={fixture_label}",
                       "--publish", "127.0.0.1::8096",
                       "--mount", f"type=bind,source={root / 'config'},target=/config",
                       "--mount", f"type=bind,source={root / 'cache'},target=/cache",
                       "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                       "ghcr.io/jellyfin/jellyfin:12.4")
    cleanup.callback(docker, "stop", container)
    address = "http://" + docker("port", container, "8096/tcp")
    admin = LEAVE["LIVE"]["Jellyfin"](address)
    LEAVE["DVR"]["initialize_server"](admin, secrets.token_urlsafe(18))
    admin.add_library("SyncPlay rejoin fixture", "movies", "/media/movies")
    time.sleep(2)
    admin.request("/Library/Refresh", "POST")
    host, host_id, host_password = LEAVE["viewer"](admin, address, LEAVE["OWNER"], "CreateAndJoinGroups")
    guest, guest_id, guest_password = LEAVE["viewer"](admin, address, LEAVE["GUEST"], "JoinGroups")
    originals = []
    for title in titles:
        query = urlencode(dict(Recursive="true", IncludeItemTypes="Movie", SearchTerm=title, Fields="MediaSources"))

        def matching_movie():
            response = host.request(f"/Users/{host_id}/Items?{query}")
            return next((item for item in response["Items"]
                         if item["Name"] in (title, title + " (2025)") and item.get("MediaSources")), None)

        item = QUEUE["wait_for"](matching_movie, "Stock Jellyfin did not index the exact Original.", 40)
        source, = item["MediaSources"]
        assert source["Id"] == item["Id"] and source["Container"] == "mp4"
        edl_query = urlencode({"mediaSourceId": source["Id"]})
        for viewer, identity in ((host, host_id), (guest, guest_id)):
            verified = viewer.request(f"/Users/{identity}/Items/{item['Id']}?Fields=MediaSources")
            assert verified["Id"] == item["Id"] and verified["MediaSources"][0]["Id"] == source["Id"]
            value = viewer.request(f"/Plugins/Edl/ByItem/{item['Id']}?{edl_query}")
            assert value.decode().splitlines() == EDL.splitlines()
        originals.append(item["Id"])
    credentials = dict(MOONFIN_LIVE_JELLYFIN_USER=LEAVE["OWNER"], MOONFIN_LIVE_JELLYFIN_PASSWORD=host_password,
                       MOONFIN_LIVE_SYNCPLAY_GUEST=LEAVE["GUEST"], MOONFIN_LIVE_SYNCPLAY_GUEST_PASSWORD=guest_password,
                       MOONFIN_SYNCPLAY_REJOIN_ITEM=originals[0])
    if len(originals) == 2:
        credentials["MOONFIN_SYNCPLAY_REJOIN_SUCCESSOR"] = originals[1]
    return address, {"host": host_id, "guest": guest_id}, credentials, admin.request("/System/Info/Public")["Version"]


class RejoinRelay(LEAVE["DVR_RELAY"]):
    on_join = "Paused"
    acknowledgement = "acknowledgedPausedRejoin"
    authority_positions = range(170_000_000, 170_000_001)

    def catalog_rejection(self, path, query):
        return None

    def viewer(self):
        authorization = self.headers.get("Authorization", "")
        token = re.search(r'\bToken="([^"]+)"', authorization)
        return self.server.viewer_tokens.get(token[1]) if token else None

    def exchange(self):
        path = urlsplit(self.path).path
        if path.startswith("/fixture/"):
            try:
                return self.control(path.rsplit("/", 1)[1])
            except (AssertionError, OSError):
                return self.reply(409)
        if path == "/socket":
            token, = parse_qs(urlsplit(self.path).query).get("ApiKey", [None])
            viewer = self.server.viewer_tokens.get(token)
            if not viewer:
                return self.reply(403)
            return self.bridge(viewer)
        return super().exchange()

    do_GET = exchange
    do_POST = exchange

    def control(self, action):
        fixture = self.server
        if self.headers.get("X-Moonfin-Fixture-Key") != fixture.fixture_key:
            return self.reply(404)
        if self.command == "GET" and action == "state":
            with fixture.lock:
                body = json.dumps(fixture.receipt).encode()
            return self.reply(200, body)
        if self.command != "POST":
            return self.reply(404)
        if action == "interrupt":
            with fixture.lock:
                assert fixture.guest_socket is not None and not fixture.interrupted.is_set()
                guest_socket = fixture.guest_socket
                fixture.interrupted.set()
            guest_socket.shutdown(socket.SHUT_RDWR)
        elif action == "allow-connect":
            fixture.allow_connect.set()
        elif action == "release-queue":
            fixture.release_queue.set()
        else:
            return self.reply(404)
        with fixture.lock:
            body = json.dumps(fixture.receipt).encode()
        return self.reply(200, body)

    def observe_response(self, path, query, body, status):
        fixture = self.server
        with fixture.lock:
            role = self.viewer()
            if path.endswith("/PlaybackInfo") and role:
                counts = fixture.receipt["playbackInfo"]
                counts[role] = counts.get(role, 0) + 1
            if path.startswith("/Plugins/Edl/"):
                fixture.receipt["edlRequests"] += 1
            if ".m3u8" in path or "ActiveEncodings" in path:
                fixture.receipt["transcodeRequests"] += 1
            if path in {"/Sessions/Playing", "/Sessions/Playing/Stopped"} and self.command == "POST" and role:
                values = json.loads(body or b"{}")
                if not (200 <= status < 300 and values.get("ItemId") == fixture.item and values.get("MediaSourceId") == fixture.item):
                    fixture.receipt["unexpectedMediaReports"].append(path)
                field = "stops" if path.endswith("/Stopped") else "starts"
                fixture.receipt[field].setdefault(role, []).append(values.get("PlaySessionId"))
            if role != "guest" or not fixture.interrupted.is_set() or not path.startswith("/SyncPlay/"):
                return
            action = path.rsplit("/", 1)[1]
            if action == "Join":
                fixture.receipt["guestJoins"] += 1
            elif action == "Ready":
                values = json.loads(body or b"{}")
                fixture.receipt["guestReadyTicks"].append(values["PositionTicks"])
                fixture.receipt["guestReadyOccurrences"].append(values["PlaylistItemId"])
                fixture.receipt["guestReadyPlaying"].append(values["IsPlaying"])
            elif action not in {"List", "Ping", "Leave"}:
                fixture.receipt["guestWrites"].append(action)

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        if self.path == "/Users/AuthenticateByName" and status == 200:
            login = json.loads(body)
            viewer = next((role for role, identity in self.server.identities.items() if identity == login["User"]["Id"]), None)
            if viewer:
                with self.server.lock:
                    self.server.viewer_tokens[login["AccessToken"]] = viewer
        try:
            return super().reply(status, body, content_type, headers)
        except (BrokenPipeError, ConnectionResetError):
            return None

    def bridge(self, viewer):
        self.close_connection = True
        fixture = self.server
        rejoining = viewer == "guest" and fixture.interrupted.is_set()
        if rejoining and not fixture.allow_connect.wait(10):
            return self.reply(504)
        try:
            return self.bridge_open_socket(viewer, rejoining)
        except (BrokenPipeError, ConnectionResetError):
            return None

    def bridge_open_socket(self, viewer, rejoining):
        fixture = self.server
        endpoint = fixture.upstream
        with socket.create_connection((endpoint.hostname, endpoint.port), timeout=10) as upstream:
            if viewer == "guest":
                with fixture.lock:
                    fixture.guest_socket = self.connection
            headers = [(name, value) for name, value in self.headers.items() if name.lower() != "host"]
            request = f"{self.requestline}\r\nHost: {endpoint.netloc}\r\n"
            request += "".join(f"{name}: {value}\r\n" for name, value in headers) + "\r\n"
            upstream.sendall(request.encode("iso-8859-1"))
            upstream.settimeout(None)
            buffered = bytearray()
            held = []
            upgraded = False
            with selectors.DefaultSelector() as selector:
                selector.register(self.connection, selectors.EVENT_READ)
                selector.register(upstream, selectors.EVENT_READ)
                while True:
                    if held and fixture.release_queue.is_set():
                        self.connection.sendall(b"".join(held))
                        held.clear()
                    for event, _ in selector.select(timeout=0.1):
                        packet = event.fileobj.recv(65_536)
                        if not packet:
                            return
                        if event.fileobj == self.connection:
                            upstream.sendall(packet)
                            continue
                        if not rejoining:
                            self.connection.sendall(packet)
                            continue
                        buffered.extend(packet)
                        if not upgraded:
                            marker = buffered.find(b"\r\n\r\n")
                            if marker < 0:
                                continue
                            header = bytes(buffered[:marker + 4])
                            self.connection.sendall(header)
                            if not header.startswith(b"HTTP/1.1 101"):
                                self.connection.sendall(buffered[marker + 4:])
                                return
                            del buffered[:marker + 4]
                            upgraded = True
                        while bounds := QUEUE["frame_length"](buffered):
                            start, end = bounds
                            if end > len(buffered):
                                break
                            frame = bytes(buffered[:end])
                            del buffered[:end]
                            self.observe_rejoin_frame(frame, start)
                            pending_release = not fixture.release_queue.is_set()
                            hold_this = pending_release and self.is_authoritative_queue(frame, start)
                            if pending_release and (held or hold_this):
                                held.append(frame)
                                continue
                            if held:
                                self.connection.sendall(b"".join(held))
                                held.clear()
                            self.connection.sendall(frame)

    def observe_rejoin_frame(self, frame, start):
        pass

    def is_authoritative_queue(self, frame, start):
        if frame[0] != 0x81 or frame[1] & 128:
            return False
        packet = json.loads(frame[start:])
        if packet.get("MessageType") != "SyncPlayGroupUpdate":
            return False
        update = packet["Data"]
        with self.server.lock:
            if update["Type"] == "GroupJoined":
                status = update["Data"]["State"]
                self.server.receipt["preReleaseFrames"].append({"event": "GroupJoined", "status": status})
                self.server.receipt[self.acknowledgement] = status == self.on_join
            if update["Type"] != "PlayQueue" or not self.server.receipt[self.acknowledgement]:
                return False
            queue = update["Data"]
            self.server.receipt["preReleaseFrames"].append(
                {"event": "PlayQueue", "reason": queue["Reason"], "ticks": queue["StartPositionTicks"]})
            current = queue["Playlist"][queue["PlayingItemIndex"]]
            if not (queue["Reason"] == "NewPlaylist" and queue["PlayingItemIndex"] == 1
                    and not queue["IsPlaying"] and queue["StartPositionTicks"] in self.authority_positions
                    and current["ItemId"] == self.server.item):
                return False
            self.server.receipt["heldOccurrence"] = current["PlaylistItemId"]
            self.server.receipt["heldTicks"] = queue["StartPositionTicks"]
            return True


class ActiveRejoinRelay(RejoinRelay):
    on_join = "Playing"
    acknowledgement = "acknowledgedPlayingRejoin"
    # The still-playing owner can advance slightly before Jellyfin parks it.
    authority_positions = range(170_000_000, 200_000_000)

    def request_rejection(self, path, query, body):
        if path == "/SyncPlay/Ready" and self.viewer() == "guest" and self.server.interrupted.is_set():
            with self.server.lock:
                self.server.receipt["guestReadyRequests"] += 1
        return super().request_rejection(path, query, body)

    def observe_rejoin_frame(self, frame, start):
        if frame[0] != 0x81 or frame[1] & 128:
            return
        packet = json.loads(frame[start:])
        command = packet.get("Data") or {}
        if packet.get("MessageType") != "SyncPlayCommand" or command.get("Command") != "Unpause":
            return
        with self.server.lock:
            if command.get("PlaylistItemId") == self.server.receipt["heldOccurrence"]:
                self.server.receipt["stockUnpauses"].append(dict(
                    occurrence=command["PlaylistItemId"], ticks=command["PositionTicks"],
                    readyCount=self.server.receipt["guestReadyRequests"],
                    afterAuthority=self.server.release_queue.is_set(),
                ))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    parser.add_argument("--active", action="store_true", help="Rejoin the exact occurrence of an actively playing group.")
    parser.add_argument("--edl-plugin", type=Path, required=True, help="Directory containing an installed test EDL plugin.")
    parser.add_argument("--xctestrun", type=Path, required=True)
    parser.add_argument("--result", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    options = parser.parse_args()
    assert (options.edl_plugin / "Jellyfin.Plugin.Edl.dll").is_file()
    with ExitStack() as cleanup:
        fixture_label = "iphone-syncplay-active-rejoin" if options.active else "iphone-syncplay-rejoin"
        address, identities, credentials, version = stock(cleanup, options.edl_plugin, fixture_label=fixture_label)
        relay_type = ActiveRejoinRelay if options.active else RejoinRelay
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), relay_type))
        relay.upstream = urlsplit(address)
        relay.identities = identities
        relay.item = credentials["MOONFIN_SYNCPLAY_REJOIN_ITEM"]
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.viewer_id = identities["guest"]
        relay.tokens = set()
        relay.viewer_tokens = {}
        relay.lock = Lock()
        relay.guest_socket = None
        relay.interrupted = Event()
        relay.allow_connect = Event()
        relay.release_queue = Event()
        relay.receipt = dict(jellyfin=version, source=relay.item, independentlyAuthorizedEDL=EDL.splitlines(),
                             heldOccurrence=None, heldTicks=None, acknowledgedPausedRejoin=False, preReleaseFrames=[],
                             guestReadyTicks=[], guestReadyOccurrences=[], guestReadyPlaying=[],
                             guestWrites=[], guestJoins=0,
                             starts={}, stops={}, playbackInfo={}, unexpectedMediaReports=[], edlRequests=0,
                             transcodeRequests=0)
        if options.active:
            relay.receipt.update(acknowledgedPlayingRejoin=False, guestReadyRequests=0, stockUnpauses=[])
        worker = Thread(target=relay.serve_forever, daemon=True)
        worker.start()
        cleanup.callback(worker.join)
        cleanup.callback(relay.shutdown)
        cleanup.callback(relay.release_queue.set)
        cleanup.callback(relay.allow_connect.set)
        environment = credentials | {"MOONFIN_LIVE_JELLYFIN_URL": f"http://127.0.0.1:{relay.server_port}",
                                     "MOONFIN_SYNCPLAY_REJOIN_KEY": relay.fixture_key}
        print(f"Stock Jellyfin {version} authenticated the exact EDL for both ordinary viewers.", flush=True)
        try:
            DOWNLOAD["run_hosted_test"](options.device, options.xctestrun.resolve(), options.result.resolve(),
                                        environment, ACTIVE_SELECTOR if options.active else SELECTOR)
        finally:
            options.receipt.write_text(json.dumps(relay.receipt, indent=2) + "\n")
        assert not relay.receipt["unexpectedMediaReports"]


if __name__ == "__main__":
    main()
