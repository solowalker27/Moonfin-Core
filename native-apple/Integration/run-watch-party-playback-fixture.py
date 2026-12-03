#!/usr/bin/env python3
"""Exercise AVPlayer with a Moonbase membership and real provider PlaySessionId."""

from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
import argparse
import json
from pathlib import Path
import re
from urllib.parse import parse_qs, urlsplit

from importlib.util import module_from_spec, spec_from_file_location

fixture_spec = spec_from_file_location("watch_party_fixture", Path(__file__).with_name("run-watch-party-fixture.py"))
membership = module_from_spec(fixture_spec)
fixture_spec.loader.exec_module(membership)
WatchPartyFixture = membership.WatchPartyFixture

MEDIA = Path(__file__).resolve().parents[1] / "Resources" / "Demo.mp4"
TITLE = {"Id": "feature", "Type": "Movie", "Name": "The Lighthouse", "RunTimeTicks": 180000000}
PLAY_SESSION = "resolved-fixture-session"


def timestamp(after=0):
    return (datetime.now(timezone.utc) + timedelta(seconds=after)).isoformat(timespec="milliseconds")


class PlaybackFixture(WatchPartyFixture):
    play_session_id = PLAY_SESSION
    state = {"member": False, "playbackInfo": False, "mediaRequests": 0,
             "attached": False, "ready": False, "playingReport": False}

    def room(self, generation):
        with self.lock:
            attached = self.state["attached"]
            ready = self.state["ready"]
        room = super().room(generation)
        room.update({"phase": "playing", "playback_state": "playing" if ready else "waiting",
                     "selected_content_id": "feature", "selection_revision": 1,
                     "anchor_position_seconds": 0, "anchor_at": timestamp(),
                     "self_can_control_transport": False})
        if attached:
            room["attached_session_id"] = self.play_session_id
        return room

    def transport_command(self, command_id, state, after=0):
        return {"type": "transport_command", "command": {
            "command_id": command_id, "session_id": self.play_session_id, "selection_revision": 1,
            "action": "play" if state == "playing" else "seek", "position_seconds": 0,
            "execute_at": timestamp(after), "playback_state": state,
        }}

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/fixture/state":
            with self.lock:
                self.reply(self.state)
        elif target.path == "/Users/viewer/Items/feature" and self.authorized():
            self.reply(TITLE)
        elif target.path == "/Videos/feature/stream" and parse_qs(target.query).get("api_key") == ["party-user-token"]:
            self.serve_media()
        elif target.path == self.prefix + "/Rooms/protected/Events" and self.authorized():
            if not self.member_authorized():
                return
            query = parse_qs(target.query)
            if query.get("cursor") == ["0"]:
                self.reply({"cursor": 1, "messages": [
                    {"type": "snapshot", "room": self.room(1)}, self.transport_command("wait", "waiting"),
                ]})
            else:
                from time import sleep
                sleep(1)
                self.reply({"cursor": 1, "messages": []})
        else:
            super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/Items/feature/PlaybackInfo" and self.authorized():
            self.read_body()
            with self.lock:
                self.state["playbackInfo"] = True
            self.reply({"PlaySessionId": self.play_session_id, "MediaSources": [
                {"Id": "fixture-source", "RunTimeTicks": 180000000, "SupportsDirectPlay": True},
            ]})
        elif path == self.prefix + "/Rooms/protected/Messages" and self.authorized():
            if not self.member_authorized():
                return
            replies = []
            for message in self.read_body().get("messages", []):
                if message.get("type") == "ping":
                    replies.append({"type": "pong", "client_sent_at": message["client_sent_at"],
                                    "server_received_at": timestamp(), "server_sent_at": timestamp()})
                elif message.get("type") == "attach_session":
                    with self.lock:
                        valid = self.state["playbackInfo"] and message.get("session_id") == self.play_session_id
                        if valid:
                            self.state["attached"] = True
                    if not valid:
                        self.reply({"code": "invalid_session"}, status=422)
                        return
                    replies.append({"type": "snapshot", "room": self.room(2)})
                elif message.get("type") == "state_report" and message.get("session_id") == self.play_session_id:
                    with self.lock:
                        if message.get("command_id") == "wait" and message.get("is_ready") is True:
                            self.state["ready"] = True
                            send_play = True
                        else:
                            send_play = False
                        if message.get("command_id") == "go" and message.get("is_paused") is False:
                            self.state["playingReport"] = True
                    if send_play:
                        replies.extend([{"type": "snapshot", "room": self.room(3)}, self.transport_command("go", "playing", 0.4)])
            self.reply({"messages": replies})
        elif path.startswith("/Sessions/Playing") and self.authorized():
            self.read_body()
            self.send_response(204)
            self.end_headers()
        else:
            super().do_POST()

    def serve_media(self):
        content = MEDIA.read_bytes()
        with self.lock:
            self.state["mediaRequests"] += 1
        match = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        if not match:
            self.send_response(200)
        else:
            start = int(match.group(1))
            end = min(int(match.group(2) or len(content)), len(content) - 1)
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {start}-{end}/{len(content)}")
            content = content[start:end + 1]
        self.send_header("Content-Length", str(len(content)))
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Accept-Ranges", "bytes")
        self.end_headers()
        if self.command != "HEAD":
            try:
                self.wfile.write(content)
            except (BrokenPipeError, ConnectionResetError):
                pass


class EmbyPlaybackFixture(PlaybackFixture):
    play_session_id = "emby-provider-fixture-session"
    state = dict(PlaybackFixture.state, embyPrefix=False, streamUsesProviderSession=False)

    def do_GET(self):
        if self.path == "/fixture/state":
            super().do_GET()
            return
        if not self.strip_emby_prefix():
            return
        target = urlsplit(self.path)
        if target.path == "/Videos/feature/stream":
            if parse_qs(target.query).get("PlaySessionId") != [self.play_session_id]:
                self.reply({"error": "Expected the Emby PlaybackInfo session"}, status=422)
                return
            with self.lock:
                self.state["streamUsesProviderSession"] = True
        super().do_GET()

    def do_POST(self):
        if self.strip_emby_prefix():
            super().do_POST()

    def strip_emby_prefix(self):
        if not self.path.startswith("/emby/"):
            self.send_error(404)
            return False
        with self.lock:
            self.state["embyPrefix"] = True
        self.path = self.path[len("/emby"):]
        return True


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=("jellyfin", "emby"), default="jellyfin")
    args = parser.parse_args()
    handler = EmbyPlaybackFixture if args.provider == "emby" else PlaybackFixture
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        key = "MOONFIN_EMBY_WATCH_PARTY_URL" if args.provider == "emby" else "MOONFIN_WATCH_PARTY_PLAYBACK_URL"
        print(f"{key}=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
