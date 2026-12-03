#!/usr/bin/env python3
"""Serve authenticated Watch Party votes and a public tally update."""

from http.server import ThreadingHTTPServer
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
from time import sleep
from urllib.parse import parse_qs, urlsplit

spec = spec_from_file_location("party_membership_fixture", Path(__file__).with_name("run-watch-party-fixture.py"))
membership = module_from_spec(spec)
spec.loader.exec_module(membership)


class VotingFixture(membership.WatchPartyFixture):
    state = {"member": False, "mine": False, "peer": False, "private_vote_read": False}

    @staticmethod
    def room(generation):
        room = membership.WatchPartyFixture.room(generation)
        room["selection_mode"] = "vote"
        return room

    def suggestions(self, public=False):
        with self.lock:
            own_vote = self.state["mine"]
            tally = 1 + int(own_vote) + int(self.state["peer"])
        return [{"id": "film", "content_id": "movie-id", "title": "The Lighthouse",
                 "vote_count": tally, "voted_by_me": own_vote and not public}]

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == self.prefix + "/Rooms/protected/Suggestions" and self.authorized():
            if self.member_authorized():
                rows = self.suggestions()
                if rows[0]["voted_by_me"]:
                    with self.lock:
                        self.state["private_vote_read"] = True
                self.reply({"suggestions": rows})
        elif target.path == self.prefix + "/Rooms/protected/Events" and self.authorized():
            if not self.member_authorized():
                return
            query = parse_qs(target.query)
            cursor = int(query.get("cursor", [0])[0])
            if cursor == 0:
                self.reply({"cursor": 1, "messages": [{"type": "snapshot", "room": self.room(1)}]})
            else:
                sleep(0.6)
                with self.lock:
                    send_peer = cursor == 1 and self.state["private_vote_read"]
                    if send_peer:
                        self.state["peer"] = True
                if send_peer:
                    self.reply({"cursor": 2, "messages": [
                        {"type": "suggestions_update", "suggestions": self.suggestions(public=True)},
                    ]})
                else:
                    self.reply({"cursor": cursor, "messages": []})
        else:
            super().do_GET()

    def do_POST(self):
        if self.path == self.prefix + "/Rooms/protected/Suggestions/film/Vote" and self.authorized():
            if not self.member_authorized():
                return
            vote = self.read_body().get("voted")
            if not isinstance(vote, bool):
                self.send_error(422)
                return
            with self.lock:
                self.state["mine"] = vote
            self.send_response(204)
            self.end_headers()
        else:
            super().do_POST()


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), VotingFixture) as server:
        print(f"MOONFIN_WATCH_PARTY_VOTING_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
