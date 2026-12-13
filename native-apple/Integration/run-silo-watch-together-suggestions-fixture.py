#!/usr/bin/env python3
"""Exercise stock Silo vote-lobby suggestions under distinct host and guest scopes."""

import json
import runpy
import uuid
from pathlib import Path
from threading import Event, Lock
from urllib.parse import parse_qs, urlsplit

LOBBY = runpy.run_path(str(Path(__file__).with_name("run-silo-watch-together-fixture.py")))
BASE, LOCK, PREFIX = (LOBBY[key] for key in ("BASE", "LOCK", "PREFIX"))
ROOM = "bd29afa9-a3c5-4dbe-96fa-48f00a843e91"
CONTENT = {"content_id": "901", "type": "movie", "title": "The Long Way Home", "year": 2026}
PROFILES = {"host": "fixture-family", "guest": "fixture-guest"}
PROOFS = {"host": "vote-room-host", "guest": "vote-room-guest"}
ROUTE = f"{PREFIX}/rooms/{ROOM}"
CURSOR = "vote-page-two"
STATE = {"reads": [], "submissions": [], "rejected": [], "channels": {}, "tickets": {}, "acknowledged": [],
         "creations": [], "votes": {}, "voteRequests": [], "voteConfirmed": [], "pendingVote": None, "rows": [
    {"id": "5a1189ef-831e-4428-9caf-1a5dc42f331e", "content_id": "88", "title": "Existing Suggestion",
     "subtitle": "2024", "vote_count": 1, "voted_by_me": False, "created_at": "2026-01-02T03:04:05Z"},
    {"id": "5a1189ef-831e-4428-9caf-1a5dc42f331f", "content_id": "89", "title": "Second Page Movie",
     "vote_count": 0, "voted_by_me": False, "created_at": "2026-01-02T03:04:06Z"},
]}


class Fixture(LOBBY["Fixture"]):
    def __init__(self, *args, **kwargs):
        self.frame_lock = Lock()
        super().__init__(*args, **kwargs)

    def guest_account(self):
        return self.headers.get("Authorization") == "Bearer fixture-guest-access"

    def has_account(self):
        return self.guest_account() or super().has_account()

    def has_profile(self):
        if self.guest_account():
            return (self.headers.get("X-Profile-Id") == PROFILES["guest"]
                    and self.headers.get("X-Profile-Token") == "fixture-guest-proof")
        return super().has_profile()

    def role(self):
        if not self.has_profile():
            return None
        if self.guest_account():
            return "guest"
        return "host" if self.headers.get("X-Profile-Id") == PROFILES["host"] else None

    def deny(self, error):
        STATE["rejected"].append(error)
        return self.response(403)

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path == "/fixture/watch-together-suggestions":
            with LOCK:
                return self.json({key: STATE[key] for key in ("reads", "submissions", "acknowledged", "rejected", "creations",
                                                              "voteRequests", "voteConfirmed")})
        if target.path == "/fixture/watch-together-confirm-vote":
            with LOCK:
                pending = STATE["pendingVote"]
                if pending is None:
                    return self.deny("no vote awaiting confirmation")
                vote, event = pending
                identifier = vote["suggestion"]
                voters = STATE["votes"].setdefault(identifier, set())
                if vote["method"] == "POST":
                    voters.add(vote["role"])
                else:
                    voters.discard(vote["role"])
                for row in STATE["rows"]:
                    if row["id"] == identifier:
                        row["vote_count"] = len(voters)
                STATE["voteConfirmed"].append(vote)
                STATE["pendingVote"] = None
                event.set()
            return self.response(204)
        if target.path == "/fixture/watch-together-peer-suggestion":
            with LOCK:
                STATE["rows"].append({"id": str(uuid.uuid4()), "content_id": "97", "title": "Suggested from Another Client",
                                      "vote_count": 0, "voted_by_me": False, "created_at": "2026-01-02T03:04:08Z"})
                channels = list(STATE["channels"].values())
            self.publish_suggestions(channels)
            return self.response(204)
        if target.path == "/api/v2/profiles" and self.guest_account():
            return self.json({"items": [{"id": PROFILES["guest"], "name": "Guest", "has_pin": True, "is_primary": True}]})
        if target.path == PREFIX + "/capabilities" and self.role():
            return self.json({"state": "available", "allowed": True, "socket_protocol": "silo.room.v2",
                              "staged_selection": True, "lobby_ready": True, "stop_playback": True,
                              "selection_mode_switch": True})
        if target.path == ROUTE + "/suggestions":
            query = parse_qs(target.query)
            role = self.role()
            with LOCK:
                cursor = query.get("cursor")
                if (not role or self.headers.get("X-Room-Token") != PROOFS[role]
                        or query.get("limit") != ["100"] or cursor not in (None, [CURSOR])):
                    return self.deny("invalid suggestion read authority or cursor")
                voted = sorted(identifier for identifier, members in STATE["votes"].items() if role in members)
                STATE["reads"].append({"role": role, "cursor": cursor[0] if cursor else None, "votedIDs": voted})
                rows = [dict(row, voted_by_me=row["id"] in voted) for row in STATE["rows"]]
                if not cursor and len(rows) > 1:
                    return self.json({"items": rows[:1], "page": {"has_more": True, "next_cursor": CURSOR}})
                return self.json({"items": rows[1:] if cursor else rows, "page": {"has_more": False}})
        if target.path == "/api/v2/catalog/search/capabilities" and self.role() == "host":
            return self.json({"state": "available", "allowed": True, "video_with_episodes_scope": False})
        if target.path == "/api/v2/catalog" and parse_qs(target.query).get("q") == ["Long"] and self.role() == "host":
            query = parse_qs(target.query)
            if query.get("type") != ["movie"] or query.get("limit") != ["20"]:
                with LOCK:
                    return self.deny("movie search was not sent in the correct stock scope")
            return self.json({"items": [CONTENT, {"content_id": "902", "type": "series", "title": "Long Series"}]})
        if target.path == "/api/v2/catalog/items/901" and self.role() == "host":
            if self.headers.get("Cache-Control") != "no-cache":
                with LOCK:
                    return self.deny("suggestion source was not freshly authorized")
            return self.json(CONTENT)
        if target.path.startswith(PREFIX + "/rooms/") and target.path.endswith("/ws"):
            return self.open_socket(target)
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/api/v2/auth/login":
            body = self.body()
            if body == {"username": "viewer", "password": "fixture-password"}:
                return self.json(BASE["TOKENS"])
            if body == {"username": "guest", "password": "fixture-password"}:
                return self.json({"access_token": "fixture-guest-access", "refresh_token": "fixture-guest-refresh",
                                  "expires_in": 3600, "user": {"id": "guest", "username": "guest"}})
            return self.response(401)
        if path == "/api/v2/profiles/fixture-guest/verify-pin" and self.guest_account():
            return self.json({"valid": True, "profile_token": "fixture-guest-proof"} if self.body() == {"pin": "2468"}
                             else {"valid": False})
        if path == PREFIX + "/rooms":
            return self.create_vote_room()
        if path.startswith(ROUTE + "/suggestions/") and path.endswith("/vote"):
            return self.vote("POST", path)
        if path not in {PREFIX + "/join", ROUTE + "/ws-ticket", ROUTE + "/suggestions"}:
            return super().do_POST()
        role = self.role()
        body = self.body()
        with LOCK:
            if not role:
                return self.deny("missing active PIN profile")
            if path == PREFIX + "/join":
                if body != {"code": "VOTE1234"}:
                    return self.deny("wrong vote room code")
                return self.json({"room": self.room_snapshot(ROOM, role == "host"), "room_access_token": PROOFS[role]})
            if self.headers.get("X-Room-Token") != PROOFS[role]:
                return self.deny("wrong vote room proof")
            if path == ROUTE + "/ws-ticket":
                if body:
                    return self.deny("unexpected socket body")
                ticket = uuid.uuid4().hex
                STATE["tickets"][ticket] = role
                return self.json({"ticket": ticket, "protocol": "silo.room.v2", "expires_in": 30, "max_connection_seconds": 300})
            expected = {"content_id": "901", "content_type": "movie", "title": CONTENT["title"], "subtitle": "2026"}
            try:
                identifier = str(uuid.UUID(body["suggestion_id"]))
            except (KeyError, TypeError, ValueError):
                return self.deny("missing immutable proposal ID")
            if role != "host" or body != {**expected, "suggestion_id": identifier}:
                return self.deny("wrong proposal identity, metadata, or host scope")
            previous = STATE["submissions"]
            if len(previous) >= (1 if STATE["creations"] else 2) or (previous and previous[0] != body):
                return self.deny("the unchanged proposal did not reuse its identity")
            previous.append(body)
            if len(previous) == 1 and not STATE["creations"]:
                return self.response(503)
            STATE["acknowledged"].append(identifier)
            STATE["rows"].append({"id": identifier, "content_id": "901", "title": CONTENT["title"],
                                  "subtitle": "2026", "vote_count": 0, "voted_by_me": False,
                                  "created_at": "2026-01-02T03:04:07Z"})
            channels = list(STATE["channels"].values())
        self.publish_suggestions(channels)
        return self.json({"suggestion_id": identifier}, 201)

    def create_vote_room(self):
        global ROOM, ROUTE
        body = self.body()
        with LOCK:
            try:
                room = str(uuid.UUID(body["room_id"]))
            except (KeyError, TypeError, ValueError):
                return self.deny("invalid vote room UUID")
            if (self.role() != "host" or body != {"room_id": room, "selection_mode": "vote"}
                    or STATE["creations"]):
                return self.deny("wrong mode or duplicate vote room creation")
            ROOM, ROUTE = room, f"{PREFIX}/rooms/{room}"
            STATE["creations"].append(body)
            STATE["rows"] = []
            return self.json({"room": self.room_snapshot(room, True), "room_access_token": PROOFS["host"]}, 201)

    def do_DELETE(self):
        path = urlsplit(self.path).path
        if path.startswith(ROUTE + "/suggestions/") and path.endswith("/vote"):
            return self.vote("DELETE", path)
        return super().do_DELETE()

    def vote(self, method, path):
        role = self.role()
        with LOCK:
            identifiers = {row["id"] for row in STATE["rows"]}
            suggestion = path.split("/")[-2]
            proposed = {"role": role, "method": method, "suggestion": suggestion}
            expected = ["POST", "DELETE"]
            count = len(STATE["voteRequests"])
            if (role != "guest" or self.headers.get("X-Room-Token") != PROOFS[role] or suggestion not in identifiers
                    or path != f"{ROUTE}/suggestions/{suggestion}/vote" or int(self.headers.get("Content-Length", "0")) != 0
                    or count >= len(expected) or method != expected[count] or STATE["pendingVote"] is not None):
                return self.deny("vote did not match the guest’s current request")
            event = Event()
            STATE["voteRequests"].append(proposed)
            STATE["pendingVote"] = (proposed, event)
        if not event.wait(timeout=15):
            return self.response(503)
        with LOCK:
            channels = list(STATE["channels"].values())
        self.publish_suggestions(channels)
        return self.response(204)

    def publish_suggestions(self, channels):
        with LOCK:
            payload = json.dumps({"type": "suggestions_update", "suggestions": STATE["rows"]}).encode()
        for channel in channels:
            try:
                channel.send_frame(1, payload)
            except OSError:
                pass

    def accept_socket_member(self, ticket, room_id):
        role = STATE["tickets"].pop(ticket, None)
        return role == "host" if role and room_id == ROOM else None

    def socket_connected(self, room_id, host):
        with LOCK:
            STATE["channels"]["host" if host else "guest"] = self

    def socket_disconnected(self, room_id, host):
        role = "host" if host else "guest"
        with LOCK:
            if STATE["channels"].get(role) is self:
                STATE["channels"].pop(role)

    def send_frame(self, opcode, payload):
        with self.frame_lock:
            super().send_frame(opcode, payload)

    def room_snapshot(self, room_id, host, connected=False):
        snapshot = LOBBY["room"](room_id, host)
        viewer = "host" if host else "guest"
        members = [dict(LOBBY["member"](identifier, name.title(), name == "host", name == viewer),
                        connected=name in STATE["channels"]) for name, identifier in PROFILES.items()]
        snapshot.update({"selection_mode": "vote", "phase": "lobby", "playback_state": "idle", "code": "VOTE1234",
                         "host_connected": "host" in STATE["channels"], "members": members, "member_count": len(members)})
        return snapshot


if __name__ == "__main__":
    main = BASE["main"]
    main.__globals__["Fixture"] = Fixture
    main()
