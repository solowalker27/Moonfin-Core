#!/usr/bin/env python3
"""Serve authenticated Watch Party chat history and room broadcasts."""

import argparse
from http.server import ThreadingHTTPServer
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
from time import sleep
from urllib.parse import parse_qs, urlsplit


fixture_spec = spec_from_file_location("watch_party_fixture", Path(__file__).with_name("run-watch-party-fixture.py"))
membership = module_from_spec(fixture_spec)
fixture_spec.loader.exec_module(membership)


class ConversationFixture(membership.WatchPartyFixture):
    state = {"member": False, "broadcasts": []}

    @staticmethod
    def room(generation):
        room = membership.WatchPartyFixture.room(generation)
        room.update({"chat_enabled": True, "reactions_enabled": True, "self_member_id": "sam"})
        return room

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path != self.prefix + "/Rooms/protected/Events":
            return super().do_GET()
        if not self.authorized():
            return self.send_error(401)
        if not self.member_authorized():
            return

        cursor = int(parse_qs(target.query).get("cursor", ["0"])[0])
        if cursor == 0:
            return self.reply({"cursor": 1, "messages": [
                {"type": "snapshot", "room": self.room(1)},
                {"type": "chat_history", "messages": [{
                    "id": "c1", "member_id": "maya", "display_name": "Maya",
                    "text": "Everyone got snacks?", "sent_at": "2026-11-09T21:05:00.000Z",
                }]},
            ]})
        with self.lock:
            broadcasts = self.state["broadcasts"][cursor - 1:]
        if not broadcasts:
            sleep(0.5)
        self.reply({"cursor": cursor + len(broadcasts), "messages": broadcasts})

    def do_POST(self):
        if self.path != self.prefix + "/Rooms/protected/Messages":
            return super().do_POST()
        if not self.authorized():
            return self.send_error(401)
        if not self.member_authorized():
            return

        messages = self.read_body().get("messages")
        if messages == [{"type": "chat", "text": "I brought popcorn"}]:
            broadcast = {"type": "chat", "message": {
                "id": "c2", "member_id": "sam", "display_name": "Sam",
                "text": "I brought popcorn", "sent_at": "2026-11-09T21:06:00.000Z",
            }}
        elif messages == [{"type": "reaction", "reaction": "popcorn"}]:
            broadcast = {"type": "reaction", "member_id": "maya", "display_name": "Maya", "reaction": "love"}
        else:
            return self.send_error(422)
        with self.lock:
            self.state["broadcasts"].append(broadcast)
        self.reply({"messages": []})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", args.port), ConversationFixture) as server:
        print(f"MOONFIN_WATCH_PARTY_CONVERSATION_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
