#!/usr/bin/env python3
"""Exercise host staging and pause through the SwiftUI Watch Party."""

from http.server import ThreadingHTTPServer
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
from time import sleep
from urllib.parse import parse_qs, urlsplit
from uuid import UUID

spec = spec_from_file_location("party_playback_fixture", Path(__file__).with_name("run-watch-party-playback-fixture.py"))
playback = module_from_spec(spec)
spec.loader.exec_module(playback)


class HostFixture(playback.PlaybackFixture):
    state = {"member": False, "playbackInfo": False, "mediaRequests": 0,
             "attached": False, "ready": False, "playingReport": False,
             "staged": False, "started": False, "paused": False, "pauseReport": False}

    def room(self, generation):
        result = super().room(generation)
        with self.lock:
            staged = self.state["staged"]
            started = self.state["started"]
            attached = self.state["attached"]
            ready = self.state["ready"]
            paused = self.state["paused"]
        result.update({"self_role": "host", "self_can_control_transport": True,
                       "selected_content_id": "feature" if staged else None,
                       "phase": "playing" if started else "lobby",
                       "playback_state": "paused" if paused else "playing" if ready else "waiting" if started else "idle",
                       "generation": 1 + sum((staged, started, attached, ready, paused))})
        return result

    def do_GET(self):
        target = urlsplit(self.path)
        query = parse_qs(target.query)
        if target.path == "/Users/viewer/Items" and self.authorized() and "SearchTerm" in query:
            titles = [playback.TITLE] if query["SearchTerm"][0].casefold() in playback.TITLE["Name"].casefold() else []
            self.reply({"Items": titles, "TotalRecordCount": len(titles)})
        elif target.path == self.prefix + "/Rooms/protected/Events" and self.authorized():
            if not self.member_authorized():
                return
            cursor = int(query.get("cursor", ["0"])[0])
            with self.lock:
                started = self.state["started"]
            if started and cursor < 2:
                self.reply({"cursor": 2, "messages": [
                    {"type": "snapshot", "room": self.room(1)}, self.transport_command("wait", "waiting"),
                ]})
            elif cursor == 0:
                self.reply({"cursor": 1, "messages": [{"type": "snapshot", "room": self.room(1)}]})
            else:
                sleep(1)
                self.reply({"cursor": cursor, "messages": []})
        else:
            super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == self.prefix + "/Rooms" and self.authorized():
            params = self.read_body()
            try:
                UUID(params.get("room_id", ""))
            except ValueError:
                self.send_error(422)
                return
            with self.lock:
                self.state["member"] = True
            self.reply({"room": self.room(1), "token": "party-room-token"})
        elif path in (self.prefix + "/Rooms/protected/Stage", self.prefix + "/Rooms/protected/Start"):
            if not self.authorized() or not self.member_authorized():
                return
            data = self.read_body()
            with self.lock:
                if path.endswith("/Stage"):
                    valid = data.get("content_id") == "feature"
                    if valid:
                        self.state["staged"] = True
                else:
                    valid = self.state["staged"] and data.get("position_seconds") == 0
                    if valid:
                        self.state["started"] = True
            if valid:
                self.reply({"room": self.room(1)})
            else:
                self.send_error(422)
        elif path == self.prefix + "/Rooms/protected/Messages" and self.authorized():
            if not self.member_authorized():
                return
            messages = self.read_body().get("messages", [])
            for message in messages:
                if message.get("type") == "transport_request" and message.get("action") == "pause":
                    with self.lock:
                        self.state["paused"] = self.state["playingReport"] and message.get("is_paused") is False
                        paused = self.state["paused"]
                    if not paused:
                        self.send_error(422)
                        return
                    command = self.transport_command("host-pause", "paused", 0.2)
                    command["command"]["action"] = "pause"
                    command["command"]["position_seconds"] = message["position_seconds"]
                    self.reply({"messages": [{"type": "snapshot", "room": self.room(1)}, command]})
                    return
                if (message.get("type") == "state_report" and message.get("command_id") == "host-pause"
                        and message.get("session_id") == playback.PLAY_SESSION and message.get("is_paused") is True):
                    with self.lock:
                        self.state["pauseReport"] = True
            super().do_POST()
        else:
            super().do_POST()

    def read_body(self):
        if not hasattr(self, "cached_body"):
            self.cached_body = super().read_body()
        return self.cached_body


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), HostFixture) as server:
        print(f"MOONFIN_WATCH_PARTY_HOST_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
