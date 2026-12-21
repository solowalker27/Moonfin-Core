#!/usr/bin/env python3
"""Serve two authenticated channels and enforce tuner handoff order over rolling HLS."""

import argparse
from base64 import b64decode
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory
from threading import Event, Lock
import time
from urllib.parse import parse_qs, urlsplit


DVR = run_path(Path(__file__).with_name("run-dvr-series-fixture.py"))
generate_segments = run_path(Path(__file__).with_name("run-live-hls-fixture.py"))["generate_segments"]
TOKEN = DVR["TOKEN"]
GUIDE_TIMER = "beta-upcoming-once"
GUIDE_REPLACEMENT_TIMER = "beta-upcoming-replacement"
GUIDE_OTHER_TIMER = "unrelated-upcoming-once"
GUIDE_SERIES = "beta-series-rule"
CHANNELS = (
    {"Id": "alpha", "Name": "Alpha Channel", "ChannelNumber": "12", "ImageTags": {"Primary": "alpha-logo"}},
    {"Id": "beta", "Name": "Beta Channel", "ChannelNumber": "101.2", "ImageTags": {"Primary": "beta-logo"}},
)
CHANNEL_LOGOS = {
    "alpha": b64decode("iVBORw0KGgoAAAANSUhEUgAAACAAAAAYCAYAAACbU/80AAAALElEQVR4nO3OIQEAAAgDMCLQPx0RaAAxbibmV9tzSSUgICAgICAgICAgkA48+eKdefg90mkAAAAASUVORK5CYII="),
    "beta": b64decode("iVBORw0KGgoAAAANSUhEUgAAACAAAAAYCAYAAACbU/80AAAAK0lEQVR4nO3OIQEAAAgDMGIQmsA4iHEzMb/a6UsqAQEBAQEBAQEBAYF04AErwdFq5N24LAAAAABJRU5ErkJggg=="),
}

PROGRAM_PRIMARY = b64decode("iVBORw0KGgoAAAANSUhEUgAAAEAAAAAoCAIAAADBrGu+AAAAU0lEQVR4nO3PQQkAIRAAQMuIHxNoEZvYzAq2MMHBVbCDsL+BKTDp6zlUXSNUEhAQEBAQEBAQEBAQEBB4DJR5Qv27hRIQEBAQEBAQEBAQEBAQeHQBHGvd0yRjtpcAAAAASUVORK5CYII=")
STALE_PROGRAM_PRIMARY = b64decode("iVBORw0KGgoAAAANSUhEUgAAAEAAAAAoCAIAAADBrGu+AAAAWklEQVR4nO3PUQkAIBTAwNfJ/llMYAdD+HEIgwW4zVn764YLGtCCBrSgAS1oQAsa0IIGtKABLWhACxrQgga0oAEtaEALGtCCBrSgAS1oQAsa0IIGtKABLXjsAoXN9x7UxV2TAAAAAElFTkSuQmCC")
SERIES_PRIMARY = b64decode("iVBORw0KGgoAAAANSUhEUgAAACgAAABACAIAAADnO6INAAAAUElEQVR4nO3NIRXAIAAFQGqg5laDIpjFIsQsAXgza0WHrxD33vkr435j1/pjRSwWi8VisVgsFovF4oPi76mxNntMLBaLxWKxWCwWi8Xig+INaaQdU0pSwUAAAAAASUVORK5CYII=")

PARENT_PRIMARY = b64decode("iVBORw0KGgoAAAANSUhEUgAAAEAAAAAoCAIAAADBrGu+AAAAVElEQVR4nO3PMQ0AIRAAMLwQZLBiAi1IwA4OGNlfwAvBA8ltTWqg6asjVJkrVBIQEBAQEBAQEBAQEBAQeAz8J4fqbYcSEBAQEBAQEBAQEBAQEHh0AQplguJmdZzCAAAAAElFTkSuQmCC")
PARENT_THUMB = b64decode("iVBORw0KGgoAAAANSUhEUgAAAEAAAAAkCAIAAAC2bqvFAAAAUUlEQVR4nO3PMQ3AIAAEQHxgoUtXTCChO566sWGnY8Wg4geSS87AldVrVPtnVBEQEBAQEBAQEBAQEDg28Fxv1D2+KAEBAQEBAQEBAQEBgWMDG4yUJjUlxlnZAAAAAElFTkSuQmCC")


SERIES_ARTWORK_OWNERS = {
    "held-series": 7101,
    "beta-series": 7102,
    "unused-series": 7103,
    "denied-series": 7104,
    "redirect-series": 7105,
}

PARENT_ARTWORK_OWNERS = {
    "held-parent": 7201,
    "beta-parent": 7202,
    "unused-parent": 7203,
    "redirect-parent": 7204,
    "wrong-parent": 7205,
    "denied-parent": 7206,
    "wrong-id-parent": 7207,
}
THUMB_ARTWORK_OWNERS = {
    "held-thumb": 7301,
    "beta-thumb": 7302,
    "unused-thumb": 7303,
    "redirect-thumb": 7304,
    "wrong-thumb": 7305,
    "denied-thumb": 7306,
}
ARTWORK_OWNERS = SERIES_ARTWORK_OWNERS | PARENT_ARTWORK_OWNERS | THUMB_ARTWORK_OWNERS
GUIDE_RECORDING = {"Id": "f00d0000000000000000000000000001", "Name": "Guide Archive Recording"}


class Fixture(DVR["Fixture"]):
    def reject(self):
        with self.server.lock:
            self.server.state["invalidRequests"] += 1
        self.reply(422)

    def media_response(self, channel, contents, mime):
        with self.server.lock:
            self.server.state["media"][channel] += 1
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(contents)))
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        try:
            self.wfile.write(contents)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def program_artwork_detail(self, program, query):
        if not self.authenticated() or "Authorization" not in self.headers or query != {"UserId": ["viewer"]}:
            return self.reject()
        if self.server.standalone_guide_parent_thumb:
            return self.thumb_artwork_program(program)
        if self.server.standalone_guide_parent_primary:
            return self.parent_artwork_program(program)
        if self.server.standalone_guide_series_artwork:
            return self.series_artwork_program(program)
        program_id = program["Id"]
        with self.server.lock:
            receipt = self.server.state["programArtwork"]
            receipt["details"].append(program_id)
            held = program_id == "beta-program" and not receipt["held"]
            if held:
                receipt["held"] = True
        if held:
            if not self.server.release_program_artwork.wait(timeout=45):
                return self.reply(504)
            with self.server.lock:
                receipt["released"] = True
        payload = dict(program)
        if program_id in ("alpha-program", "beta-program", "beta-upcoming"):
            payload["ImageTags"] = {"Primary": program_id + "-primary"}
        if program_id == "beta-program" and not held:
            payload["ChannelId"] = "alpha"
            with self.server.lock:
                receipt["mismatched"] = True
        try:
            return self.reply(200, payload)
        except (BrokenPipeError, ConnectionResetError):
            if not held:
                raise

    def series_artwork_program(self, program):
        payload = dict(program)
        program_id = payload["Id"]
        with self.server.lock:
            receipt = self.server.state["programArtwork"]
            occurrence = receipt["details"].count(program_id) + 1
            receipt["details"].append(program_id)
        owner = {
            "beta-program": "held-series" if occurrence == 1 else "beta-series",
            "beta-upcoming": "unused-series",
            "alpha-program": "denied-series",
            "alpha-upcoming": "redirect-series",
        }.get(program_id)
        if owner:
            payload.update(SeriesId=self.artwork_owner_id(owner), SeriesPrimaryImageTag=owner + "-primary")
        if program_id == "beta-upcoming":
            payload["ImageTags"] = {"Primary": "beta-upcoming-primary"}
        if (program_id == "beta-upcoming" and occurrence >= 2) or (program_id == "alpha-upcoming" and occurrence >= 3):
            payload["SeriesPrimaryImageTag"] = {"Invalid": "legacy shape"}
        if program_id == "alpha-program":
            payload.update(ParentPrimaryImageItemId="unrelated-parent", ParentPrimaryImageTag="unrelated-primary")
        return self.reply(200, payload)

    def parent_artwork_program(self, program):
        payload = dict(program)
        program_id = payload["Id"]
        with self.server.lock:
            receipt = self.server.state["programArtwork"]
            occurrence = receipt["details"].count(program_id) + 1
            receipt["details"].append(program_id)
        if program_id == "beta-upcoming":
            payload.update(ImageTags={"Primary": "beta-upcoming-primary"},
                           SeriesId=self.artwork_owner_id("unused-series"), SeriesPrimaryImageTag="unused-series-primary")
            parent = "unused-parent"
        elif program_id == "beta-program":
            if occurrence == 1:
                parent = "held-parent"
            elif occurrence == 2:
                payload.update(SeriesId=self.artwork_owner_id("beta-series"), SeriesPrimaryImageTag="beta-series-primary")
                parent = "unused-parent"
            else:
                payload["SeriesId"] = self.artwork_owner_id("beta-series")
                parent = "beta-parent"
        elif program_id == "alpha-program":
            series_id = self.artwork_owner_id("denied-series") if occurrence == 1 else "Root"
            payload.update(SeriesId=series_id, SeriesPrimaryImageTag="denied-series-primary")
            parent = "unused-parent"
        elif program_id == "alpha-upcoming":
            options = {1: "redirect-parent", 2: "wrong-parent", 3: "wrong-id-parent", 4: "denied-parent"}
            parent = options.get(occurrence)
            if parent is None:
                payload.update(ParentPrimaryImageItemId="Root", ParentPrimaryImageTag="root-primary")
            payload.update(ParentThumbItemId="unrelated-thumb", ParentThumbImageTag="unrelated-thumb-tag")
        else:
            parent = None
        if parent:
            payload.update(ParentPrimaryImageItemId=self.artwork_owner_id(parent), ParentPrimaryImageTag=parent + "-primary")
        return self.reply(200, payload)

    def thumb_artwork_program(self, program):
        payload = dict(program)
        program_id = payload["Id"]
        with self.server.lock:
            receipt = self.server.state["programArtwork"]
            occurrence = receipt["details"].count(program_id) + 1
            receipt["details"].append(program_id)
        if program_id == "beta-upcoming":
            payload.update(ImageTags={"Primary": "beta-upcoming-primary"},
                           SeriesId=self.artwork_owner_id("unused-series"), SeriesPrimaryImageTag="unused-series-primary",
                           ParentPrimaryImageItemId=self.artwork_owner_id("unused-parent"), ParentPrimaryImageTag="unused-parent-primary")
            owner = "unused-thumb"
        elif program_id == "beta-program":
            if occurrence == 1:
                owner = "held-thumb"
            elif occurrence == 2:
                payload.update(SeriesId=self.artwork_owner_id("beta-series"), SeriesPrimaryImageTag="beta-series-primary")
                owner = "unused-thumb"
            elif occurrence == 3:
                payload.update(ParentPrimaryImageItemId=self.artwork_owner_id("beta-parent"), ParentPrimaryImageTag="beta-parent-primary")
                owner = "unused-thumb"
            else:
                payload["ParentPrimaryImageItemId"] = self.artwork_owner_id("beta-parent")
                owner = "beta-thumb"
        elif program_id == "alpha-program":
            parent_id = self.artwork_owner_id("denied-parent") if occurrence == 1 else "Root"
            payload.update(ParentPrimaryImageItemId=parent_id, ParentPrimaryImageTag="denied-parent-primary")
            owner = "unused-thumb"
        elif program_id == "alpha-upcoming":
            owner = {1: "redirect-thumb", 2: "wrong-thumb", 3: "denied-thumb"}.get(occurrence)
            if owner is None:
                payload.update(ParentThumbItemId="Root", ParentThumbImageTag="root-thumb")
        else:
            owner = None
        if owner:
            payload.update(ParentThumbItemId=self.artwork_owner_id(owner), ParentThumbImageTag=owner + "-thumb")
        return self.reply(200, payload)

    def artwork_owner_id(self, owner):
        number = ARTWORK_OWNERS[owner]
        return f"{number:032x}" if self.server.provider == "jellyfin" else str(number)

    def artwork_owner(self, owner, query):
        expected = {"UserId": ["viewer"]} if self.server.provider == "jellyfin" else {}
        if not self.authenticated() or "Authorization" not in self.headers or query != expected:
            return self.reject()
        is_parent = owner in PARENT_ARTWORK_OWNERS
        is_thumb = owner in THUMB_ARTWORK_OWNERS
        owner_field = "thumbOwners" if is_thumb else "parentOwners" if is_parent else "seriesOwners"
        is_held = owner in ("held-series", "held-parent", "held-thumb")
        with self.server.lock:
            receipt = self.server.state["programArtwork"]
            first_occurrence = owner not in receipt[owner_field]
            receipt[owner_field].append(owner)
            if is_held:
                receipt["held"] = True
        if is_held:
            if not self.server.release_program_artwork.wait(timeout=45):
                return self.reply(504)
            with self.server.lock:
                receipt["released"] = True
        if owner in ("denied-series", "denied-parent", "denied-thumb"):
            return self.reply(403)
        payload = {
            "Id": self.artwork_owner_id(owner), "Name": "Confirmed artwork owner",
            "Type": "Season" if is_parent or is_thumb else "Series",
            "ImageTags": {"Thumb": owner + "-thumb", "Primary": "different-primary-tag"} if is_thumb else {"Primary": owner + "-primary"},
        }
        if owner == "redirect-series" and not first_occurrence:
            payload["Id"] = self.artwork_owner_id("unused-series")
            with self.server.lock:
                receipt["mismatched"] = True
        if owner == "wrong-id-parent":
            payload["Id"] = self.artwork_owner_id("unused-parent")
        if owner == "wrong-parent":
            payload["ImageTags"] = {"Primary": "different-primary-tag"}
            with self.server.lock:
                receipt["mismatched"] = True
        if owner == "wrong-thumb":
            payload["ImageTags"] = {"Thumb": "different-thumb-tag", "Primary": "wrong-thumb-thumb"}
            with self.server.lock:
                receipt["mismatched"] = True
        try:
            return self.reply(200, payload)
        except (BrokenPipeError, ConnectionResetError):
            if not is_held:
                raise

    def program_artwork_image(self, program_id, image_type, query):
        expected_type = "Thumb" if program_id in THUMB_ARTWORK_OWNERS else "Primary"
        if image_type != expected_type or not self.authenticated() or "Authorization" not in self.headers or query != {
            "tag": [program_id + "-" + expected_type.lower()], "maxWidth": ["640"], "maxHeight": ["640"],
        }:
            return self.reject()
        with self.server.lock:
            receipt = self.server.state["programArtwork"]
            receipt["images"].append(program_id)
            if image_type == "Thumb":
                receipt["thumbImages"].append(program_id)
        if program_id in ("alpha-program", "redirect-series", "redirect-parent", "redirect-thumb"):
            self.send_response(302)
            self.send_header("Location", f"http://localhost:{self.server.server_port}/fixture/program-artwork-redirect-target")
            self.send_header("Content-Length", "0")
            return self.end_headers()
        image = {
            "beta-upcoming": PROGRAM_PRIMARY,
            "beta-series": SERIES_PRIMARY,
            "beta-parent": PARENT_PRIMARY,
            "beta-thumb": PARENT_THUMB,
        }.get(program_id, STALE_PROGRAM_PRIMARY)
        self.send_response(200)
        self.send_header("Content-Type", "image/png")
        self.send_header("Content-Length", str(len(image)))
        self.end_headers()
        self.wfile.write(image)

    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if route.path == "/fixture/state":
            with self.server.lock:
                return self.reply(200, self.server.state)
        if self.server.current_record and route.path == "/LiveTv/Timers/Defaults":
            if not self.authenticated() or "Authorization" not in self.headers or query != {"ProgramId": ["alpha-program"]}:
                return self.reject()
            with self.server.lock:
                self.server.state["playerRecordReceipts"].append("defaults:alpha-program")
            return self.reply(200, {"ProgramId": "alpha-program", "ChannelId": "alpha", "PrePaddingSeconds": 90})
        if self.server.guide_recordings and route.path == "/LiveTv/Recordings":
            if not self.authenticated():
                return self.reply(401)
            shared = {"UserId": ["viewer"], "Fields": ["Overview"], "EnableImages": ["true"]}
            if query == dict(shared, Limit=["40"]):
                shelf = "recent"
                rows = [GUIDE_RECORDING]
            else:
                shelf = next((name for name, flag in (
                    ("movies", "IsMovie"), ("series", "IsSeries"), ("sports", "IsSports"), ("kids", "IsKids"),
                ) if query == dict(shared, Limit=["60"], **{flag: ["true"]})), None)
                if shelf is None:
                    return self.reject()
                rows = []
            with self.server.lock:
                self.server.state["recordingReads"].append(shelf)
            return self.reply(200, {"Items": rows})
        if self.server.guide_recordings and route.path == f"/LiveTv/Recordings/{GUIDE_RECORDING['Id']}":
            if not self.authenticated() or "Authorization" not in self.headers or query != {"UserId": ["viewer"]}:
                return self.reject()
            with self.server.lock:
                self.server.state["recordingReads"].append("details")
            return self.reply(200, dict(GUIDE_RECORDING, Overview="The confirmed guide archive programme.",
                                       Status="Completed", UserData={"IsFavorite": False}))
        if self.server.standalone_guide_artwork:
            if route.path == "/fixture/program-artwork-redirect-target":
                with self.server.lock:
                    self.server.state["programArtwork"]["redirectTargetHits"] += 1
                return self.reply(404)
            if self.server.standalone_guide_library_artwork:
                allowed = SERIES_ARTWORK_OWNERS
                if self.server.standalone_guide_parent_primary:
                    allowed = SERIES_ARTWORK_OWNERS | PARENT_ARTWORK_OWNERS
                if self.server.standalone_guide_parent_thumb:
                    allowed = ARTWORK_OWNERS
                owners = {self.artwork_owner_id(owner): owner for owner in allowed}
                owner_prefix = "/Items/" if self.server.provider == "jellyfin" else "/Users/viewer/Items/"
                item_id = route.path.rsplit("/", 1)[-1]
                if item_id in owners and route.path.startswith(("/Items/", "/Users/")):
                    if route.path != owner_prefix + item_id:
                        return self.reject()
                    return self.artwork_owner(owners[item_id], query)
                if item_id == "unrelated-parent" or route.path == "/Items/unrelated-parent/Images/Primary":
                    return self.reject()
                if (self.server.standalone_guide_parent_primary or self.server.standalone_guide_parent_thumb) and (
                    item_id.lower() in ("root", "unrelated-thumb")
                    or route.path.lower().startswith(("/items/root/", "/items/unrelated-thumb/"))
                ):
                    return self.reject()
                components = route.path.strip("/").split("/")
                if len(components) == 4 and components[0] == "Items" and components[2] == "Images" and components[1] in owners:
                    return self.program_artwork_image(owners[components[1]], components[3], query)
            if route.path.startswith("/LiveTv/Programs/"):
                program_id = route.path.rsplit("/", 1)[-1]
                program = next((item for channel in ("alpha", "beta") for item in self.programs(channel)
                                if item["Id"] == program_id), None)
                if program is not None:
                    return self.program_artwork_detail(program, query)
            if route.path in tuple(f"/Items/{program_id}/Images/Primary" for program_id in (
                    "alpha-program", "beta-program", "beta-upcoming")):
                return self.program_artwork_image(route.path.split("/")[2], "Primary", query)
        if route.path == "/System/Info/Public" and self.server.guide_now_next_profile:
            name = f"Guide {self.server.guide_now_next_profile.title()} Fixture {self.server.server_port}"
            return self.reply(200, {"ServerName": name})
        if route.path in ("/Items/alpha/Images/Primary", "/Items/beta/Images/Primary"):
            channel = route.path.split("/")[2]
            key = "ApiKey" if self.server.provider == "jellyfin" else "api_key"
            if query.get(key) != [TOKEN] or query.get("tag") != [channel + "-logo"]:
                return self.reject()
            with self.server.lock:
                self.server.state["artwork"][channel] += 1
            artwork = CHANNEL_LOGOS[channel]
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(artwork)))
            self.end_headers()
            self.wfile.write(artwork)
            return
        if route.path.startswith("/live/"):
            _, channel, asset = route.path.strip("/").split("/")
            with self.server.lock:
                valid = channel == self.server.active
            if not valid or query.get("api_key") != [TOKEN]:
                return self.reply(404)
            if asset == "index.m3u8":
                if any(query.get(key) != [channel + suffix] for key, suffix in [
                    ("MediaSourceId", "-source"), ("PlaySessionId", "-session"), ("LiveStreamId", "-tuner"),
                ]):
                    return self.reject()
                with self.server.lock:
                    start = min(int((time.monotonic() - self.server.clock) / 2), len(self.server.segments) - 40)
                lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:2",
                         f"#EXT-X-MEDIA-SEQUENCE:{start}", "#EXT-X-INDEPENDENT-SEGMENTS"]
                for duration, segment in self.server.segments[start:start + 40]:
                    lines.extend([f"#EXTINF:{duration},", f"/live/{channel}/{segment}?api_key={TOKEN}"])
                return self.media_response(channel, ("\n".join(lines) + "\n").encode(), "application/vnd.apple.mpegurl")
            if asset in self.server.media:
                return self.media_response(channel, self.server.media[asset], "video/mp2t")
            return self.reply(404)
        if route.path in ("/LiveTv/Channels", "/LiveTv/Programs", "/LiveTv/Timers"):
            if not self.authenticated() or query.get("UserId") != ["viewer"]:
                return self.reply(401)
            if route.path == "/LiveTv/Channels":
                if query.get("EnableUserData") != ["true"] or query.get("AddCurrentProgram") != ["true"]:
                    return self.reject()
                with self.server.lock:
                    if self.server.favorite_readback_held:
                        self.server.state["favoriteReadbackFailures"] += 1
                        return self.reply(503)
                    if self.server.current_channel_favorite and self.server.active == "alpha":
                        status = "on" if "alpha" in self.server.favorites else "off"
                        self.server.state["playerFavoriteReceipts"].append(f"read:alpha:{status}")
                    rows = [
                        dict(channel, UserData={"IsFavorite": channel["Id"] in self.server.favorites},
                             CurrentProgram=self.program(channel["Id"]))
                        for channel in self.server.channels
                        if channel["Id"] != "beta" or self.server.beta_in_lineup
                        if channel["Id"] != "alpha" or self.server.alpha_in_lineup
                    ]
                    if self.server.gap_beta_replaced:
                        for row in rows:
                            if row["Id"] == "beta":
                                row["Id"] = "beta-replacement"
                return self.reply(200, {"Items": rows})
            if route.path == "/LiveTv/Programs":
                channels = query.get("ChannelIds", [""])[0].split(",")
                uses_large_lineup = self.server.guide_paging or self.server.guide_premiere_paging
                known_channels = {channel["Id"] for channel in self.server.channels} if uses_large_lineup else {"alpha", "beta"}
                if self.server.guide_gaps:
                    known_channels.add("beta-replacement")
                if any(channel not in known_channels for channel in channels):
                    return self.reject()
                if self.server.guide_premiere_paging and any(name in query for name in (
                    "IsPremiere", "IsNew", "IsRepeat", "IsNewOrPremiere",
                    "IsMovie", "IsSeries", "IsSports", "IsNews", "IsKids",
                )):
                    return self.reject()
                if "EnableTotalRecordCount" in query and (
                    len(channels) != 1 or query.get("EnableTotalRecordCount") != ["false"]
                    or query.get("Fields") != ["Overview"]
                ):
                    return self.reject()
                start_time = None
                with self.server.lock:
                    if self.server.current_record and channels == ["alpha"] and "EnableTotalRecordCount" not in query:
                        fields = [query.get(key, [""])[0] for key in ("MinEndDate", "MaxStartDate")]
                        try:
                            lower, upper = (datetime.fromisoformat(field.replace("Z", "+00:00")) for field in fields)
                        except ValueError:
                            self.server.state["invalidRequests"] += 1
                            return self.reply(422)
                        if upper - lower == timedelta(seconds=60):
                            self.server.state["playerRecordReceipts"].append("airing:alpha-program")
                    if "guideWindows" in self.server.state and "EnableTotalRecordCount" not in query:
                        start = query.get("MinEndDate", [""])[0]
                        end = query.get("MaxStartDate", [""])[0]
                        try:
                            start_time = datetime.fromisoformat(start.replace("Z", "+00:00"))
                            end_time = datetime.fromisoformat(end.replace("Z", "+00:00"))
                            duration = end_time - start_time
                        except ValueError:
                            self.server.state["invalidRequests"] += 1
                            return self.reply(422)
                        if duration == timedelta(hours=3):
                            if (("beta" in channels and not self.server.beta_in_lineup)
                                    or ("alpha" in channels and not self.server.alpha_in_lineup)):
                                self.server.state["invalidRequests"] += 1
                                return self.reply(422)
                            if self.server.standalone_guide_library_artwork and not self.server.state["guideWindows"]:
                                self.server.start = start_time - timedelta(minutes=1)
                                self.server.end = start_time + timedelta(minutes=85)
                                self.server.state["focusSchedule"] = dict(
                                    start=self.server.start.isoformat(), end=self.server.end.isoformat(),
                                    upcomingEnd=(self.server.end + timedelta(hours=1)).isoformat(),
                                )
                            self.server.state["guideWindows"].append(dict(channels=channels, start=start, end=end))
                    if self.server.guide_gaps:
                        # Alpha has no timetable. Beta has a future airing after a real gap.
                        rows = (
                            [self.programs("beta")[-1]]
                            if "beta" in channels and self.server.beta_in_lineup and not self.server.gap_beta_replaced
                            else []
                        )
                    elif self.server.guide_date and start_time and (
                        duration == timedelta(hours=3) and start_time > datetime.now(timezone.utc) + timedelta(hours=12)
                    ):
                        rows = [{
                            "Id": channel + "-calendar-program",
                            "Name": channel.capitalize() + " Calendar Program",
                            "ChannelId": channel,
                            "StartDate": (start_time + timedelta(minutes=5)).isoformat(),
                            "EndDate": (start_time + timedelta(minutes=45)).isoformat(),
                        } for channel in channels]
                    elif self.server.guide_premiere_paging and start_time and duration == timedelta(hours=3):
                        rows = [program for channel in channels for program in self.premiere_programs(channel, start_time)]
                    elif self.server.guide_paging and start_time and duration == timedelta(hours=3):
                        rows = [{
                            "Id": channel + "-window-program",
                            "Name": ("Later Programme " if start_time > datetime.now(timezone.utc) + timedelta(hours=1)
                                     else "Programme ") + channel.removeprefix("guide-"),
                            "ChannelId": channel,
                            "StartDate": (start_time + timedelta(minutes=2)).isoformat(),
                            "EndDate": (start_time + timedelta(minutes=45)).isoformat(),
                        } for channel in channels if channel != "guide-052"]
                    else:
                        rows = [
                            program for channel in channels for program in self.programs(channel)
                            if not self.server.guide_cancel or channel != "beta" or self.server.beta_in_lineup
                        ]
                return self.reply(200, {"Items": rows})
            with self.server.lock:
                receipt = self.server.state.get("guideCancellation")
                rows = (
                    [
                        {"Id": timer, "ProgramId": "alpha-upcoming" if timer == GUIDE_OTHER_TIMER else "beta-upcoming",
                         "Status": "New", "StartDate": self.server.end.isoformat()}
                        for timer in receipt["timerIDs"]
                    ] if receipt else []
                )
                if self.server.current_record and self.server.state["recordingWrites"] == 1:
                    self.server.state["playerRecordReceipts"].append("timer:alpha-program")
                    rows.append({"Id": "alpha-recording", "ProgramId": "alpha-program", "Status": "New"})
            return self.reply(200, {"Items": rows})
        return super().do_GET()

    def premiere_programs(self, channel, start):
        number = 61 if channel == "alpha" else int(channel.removeprefix("guide-"))
        ordinary = {
            "Id": channel + "-premiere-ordinary", "Name": f"Premiere Marathon on {number:03d}", "ChannelId": channel,
            "StartDate": start.isoformat(), "EndDate": (start + timedelta(minutes=15)).isoformat(),
            "IsPremiere": False, "IsRepeat": True,
        }
        if number == 54:
            ordinary.pop("IsPremiere")
            ordinary["IsRepeat"] = False
            if self.server.provider == "emby":
                ordinary["IsNew"] = True
        if number not in range(61, 91) and number not in range(111, 141):
            return [ordinary]
        premiere = {
            "Id": channel + "-premiere", "Name": f"Premiere {number:03d}", "ChannelId": channel,
            "StartDate": (start + timedelta(minutes=35)).isoformat(),
            "EndDate": (start + timedelta(minutes=65)).isoformat(), "IsPremiere": True,
        }
        return [ordinary, premiere]

    def program(self, channel):
        changed = channel == "alpha" and self.server.airing_changed
        program = {
            "Id": channel + ("-replacement" if changed else "-program"),
            "Name": channel.capitalize() + (" Replacement" if changed else " Program"),
            "Overview": "Description for the current program.",
            "ChannelId": channel, "StartDate": self.server.start.isoformat(), "EndDate": self.server.end.isoformat(),
        }
        if self.server.guide_categories:
            program["IsMovie"] = channel == "alpha"
            program["IsSeries"] = False
            if channel == "beta":
                program["Name"] = "Beta Movie Marathon"
        if self.server.guide_extra_categories:
            program.update(IsPremiere=channel == "alpha", IsSports=channel == "alpha",
                           IsNews=False, IsKids=False, IsNew=channel == "beta")
            if channel == "beta":
                program["Name"] = "Beta Sports News Kids Premiere"
        if self.server.guide_focus and channel == "beta":
            program.update(Overview="About the current Beta airing.", EpisodeTitle="Evening News",
                           ParentIndexNumber=2, IndexNumber=3, IsSeries=True, TimerId="shown-beta-recording")
        if self.server.guide_now_next_profile and channel == "beta":
            program.update(EpisodeTitle="Evening News from the Local Studio", ParentIndexNumber=2, IndexNumber=3)
        return program

    def programs(self, channel):
        expired = {
            "Id": channel + "-expired", "Name": channel.capitalize() + " Expired", "ChannelId": channel,
            "StartDate": (self.server.start - timedelta(hours=1)).isoformat(),
            "EndDate": self.server.start.isoformat(),
        }
        upcoming = {
            "Id": channel + "-upcoming", "Name": channel.capitalize() + " Upcoming", "ChannelId": channel,
            "StartDate": self.server.end.isoformat(), "EndDate": (self.server.end + timedelta(hours=1)).isoformat(),
            "Overview": "Description for the next program.",
        }
        if self.server.guide_categories:
            upcoming.update(IsMovie=False, IsSeries=True,
                            EndDate=(self.server.end + timedelta(minutes=30)).isoformat())
        if self.server.guide_extra_categories:
            upcoming.update(IsPremiere=False, IsSports=False, IsNew=True, IsNews=channel == "alpha",
                            IsKids=channel == "beta", EndDate=(self.server.end + timedelta(minutes=30)).isoformat())
        if self.server.guide_focus and channel == "beta":
            upcoming.update(Overview="About the next Beta airing.", EpisodeTitle="Night Edition",
                            ParentIndexNumber=2, IndexNumber=4, IsSeries=True)
        if self.server.guide_now_next_profile and channel == "beta":
            upcoming.update(EpisodeTitle="Night Edition", ParentIndexNumber=2, IndexNumber=4)
        if self.server.guide_cancel and channel == "beta":
            upcoming["IsSeries"] = True
            upcoming["SeriesTimerId"] = GUIDE_SERIES
            current_timer = next(
                (timer for timer in self.server.state["guideCancellation"]["timerIDs"] if timer != GUIDE_OTHER_TIMER),
                None,
            )
            if current_timer:
                upcoming["TimerId"] = current_timer
        return [expired, self.program(channel), upcoming]

    def favorite(self, path, enabled):
        prefix = "/UserFavoriteItems/" if self.server.provider == "jellyfin" else "/Users/viewer/FavoriteItems/"
        channel = "alpha" if self.server.current_channel_favorite else "beta"
        if not self.authenticated():
            return self.reply(401)
        if path != prefix + channel:
            return self.reject()
        with self.server.lock:
            if self.server.current_channel_favorite:
                if self.server.active != channel or "Authorization" not in self.headers:
                    self.server.state["invalidRequests"] += 1
                    return self.reply(422)
                status = "on" if enabled else "off"
                self.server.state["playerFavoriteReceipts"].append(f"write:{channel}:{status}")
            if self.server.guide_favorite and not self.server.beta_in_lineup:
                self.server.state["invalidRequests"] += 1
                return self.reply(422)
            if enabled:
                self.server.favorites.add(channel)
            else:
                self.server.favorites.discard(channel)
            prefix = "+" if enabled else "-"
            self.server.state["favoriteChanges"].append(prefix + channel)
            if self.server.arm_favorite_readback_hold:
                self.server.arm_favorite_readback_hold = False
                self.server.favorite_readback_held = True
        self.reply(204)

    def do_POST(self):
        route = urlsplit(self.path)
        path = route.path
        if path == "/fixture/release-program-artwork" and self.server.standalone_guide_artwork:
            self.server.release_program_artwork.set()
            return self.reply(204)
        if path == "/fixture/change-airing":
            with self.server.lock:
                self.server.airing_changed = True
            return self.reply(204)
        if path in ("/fixture/revoke-beta", "/fixture/restore-beta"):
            with self.server.lock:
                self.server.beta_in_lineup = path.endswith("/restore-beta")
            return self.reply(204)
        if path in ("/fixture/revoke-alpha", "/fixture/restore-alpha"):
            if not self.server.guide_premiere_paging:
                return self.reply(404)
            with self.server.lock:
                self.server.alpha_in_lineup = path.endswith("/restore-alpha")
            return self.reply(204)
        if path in ("/fixture/replace-gap-channel", "/fixture/restore-gap-channel"):
            if not self.server.guide_gaps:
                return self.reply(404)
            with self.server.lock:
                self.server.gap_beta_replaced = path.endswith("/replace-gap-channel")
            return self.reply(204)
        if path in ("/fixture/replace-guide-timer", "/fixture/restore-guide-timer"):
            if not self.server.guide_cancel:
                return self.reply(404)
            with self.server.lock:
                target = GUIDE_TIMER if path.endswith("/restore-guide-timer") else GUIDE_REPLACEMENT_TIMER
                self.server.state["guideCancellation"]["timerIDs"] = [target, GUIDE_OTHER_TIMER]
            return self.reply(204)
        if path in ("/fixture/hold-favorite-readback", "/fixture/release-favorite-readback"):
            if not self.server.guide_favorite:
                return self.reply(404)
            with self.server.lock:
                if path.endswith("/hold-favorite-readback"):
                    self.server.arm_favorite_readback_hold = True
                else:
                    self.server.favorite_readback_held = False
            return self.reply(204)
        if path == "/Users/AuthenticateByName":
            return super().do_POST()
        if "FavoriteItems" in path:
            return self.favorite(path, enabled=True)
        if not self.authenticated():
            return self.reply(401)
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or "{}")
        if path == "/LiveStreams/Close":
            return self.close_tuner(route.query)
        if self.server.guide_gaps and path == "/Items/beta-replacement/PlaybackInfo":
            return self.reject()
        with self.server.lock:
            state = self.server.state
            channel = self.server.active
            if self.server.current_record and path == "/LiveTv/Timers" and channel == "alpha" and not state["recordingWrites"]:
                if "Authorization" in self.headers and payload == {
                    "ProgramId": "alpha-program", "ChannelId": "alpha", "PrePaddingSeconds": 90,
                }:
                    state["recordingWrites"] += 1
                    state["playerRecordReceipts"].append("schedule:alpha-program")
                    return self.reply(204)
            if path in ("/LiveTv/Timers", "/LiveTv/SeriesTimers"):
                state["recordingWrites"] += 1
                return self.reply(422)
            if path in ("/Items/alpha/PlaybackInfo", "/Items/beta/PlaybackInfo"):
                requested = path.split("/")[2]
                if requested == "alpha" and not self.server.alpha_in_lineup:
                    state["invalidRequests"] += 1
                    return self.reply(422)
                ordered = state["lifecycle"] in ([], ["prepare:alpha", "start:alpha", "stop:alpha", "close:alpha"])
                expected = "alpha" if not state["lifecycle"] else "beta"
                if self.server.standalone_guide_gap:
                    ordered = not state["lifecycle"]
                    expected = "beta"
                allowed = requested != "beta" or (self.server.beta_in_lineup and not self.server.gap_beta_replaced)
                if channel is None and ordered and expected == requested and allowed and payload.get("AutoOpenLiveStream") is True:
                    self.server.active = requested
                    self.server.clock = time.monotonic()
                    state["lifecycle"].append("prepare:" + requested)
                    return self.reply(200, {
                        "PlaySessionId": requested + "-session",
                        "MediaSources": [{
                            "Id": requested + "-source", "LiveStreamId": requested + "-tuner", "Container": "ts",
                            "SupportsDirectStream": True, "DirectStreamUrl": f"/live/{requested}/index.m3u8",
                        }],
                    })
                state["invalidRequests"] += 1
                return self.reply(422)
            if path.startswith("/Sessions/Playing"):
                # A second release would drop another viewer from the shared tuner.
                reported_tuner = None if path.endswith("/Stopped") or channel is None else channel + "-tuner"
                if channel is None or any(payload.get(key) != value for key, value in [
                    ("ItemId", channel), ("PlaySessionId", channel + "-session"),
                    ("LiveStreamId", reported_tuner), ("MediaSourceId", channel + "-source"),
                ]):
                    state["invalidRequests"] += 1
                    return self.reply(422)
                if path == "/Sessions/Playing":
                    state["lifecycle"].append("start:" + channel)
                elif path == "/Sessions/Playing/Stopped":
                    state["lifecycle"].append("stop:" + channel)
                return self.reply(204)
        return self.reply(404)

    def close_tuner(self, query):
        with self.server.lock:
            channel = self.server.active
            state = self.server.state
            if channel is None or parse_qs(query).get("LiveStreamId") != [channel + "-tuner"] or state["lifecycle"][-1] != "stop:" + channel:
                state["invalidRequests"] += 1
                return self.reply(422)
        # Leave the old tuner active while simulating the release request.
        time.sleep(0.25)
        with self.server.lock:
            if self.server.reject_close:
                state["lifecycle"].append("close-failed:" + channel)
                return self.reply(503)
            state["lifecycle"].append("close:" + channel)
            self.server.active = None
        return self.reply(204)

    def do_DELETE(self):
        route = urlsplit(self.path)
        if "FavoriteItems" in route.path:
            return self.favorite(route.path, enabled=False)
        if self.server.guide_cancel and route.path.startswith(("/LiveTv/Timers/", "/LiveTv/SeriesTimers/")):
            if not self.authenticated():
                return self.reply(401)
            _, _, kind, timer = route.path.split("/")
            with self.server.lock:
                receipt = self.server.state["guideCancellation"]
                receipt["deleteAttempts"].append(timer)
                if kind != "Timers" or timer != GUIDE_TIMER or not self.server.beta_in_lineup or timer not in receipt["timerIDs"]:
                    self.server.state["invalidRequests"] += 1
                    return self.reply(422)
                receipt["timerIDs"].remove(timer)
                self.server.state["recordingWrites"] += 1
            return self.reply(204)
        self.reply(404)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("provider", choices=["jellyfin", "emby"])
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--reject-close", action="store_true")
    parser.add_argument("--player-order", choices=["iphone", "tvos"])
    parser.add_argument("--guide-cancel", action="store_true")
    parser.add_argument("--guide-favorite", action="store_true")
    parser.add_argument("--current-channel-favorite", action="store_true")
    parser.add_argument("--current-record", action="store_true")
    parser.add_argument("--guide-filter", action="store_true")
    parser.add_argument("--guide-tv-favorites", action="store_true")
    parser.add_argument("--guide-categories", action="store_true")
    parser.add_argument("--guide-extra-categories", action="store_true")
    parser.add_argument("--guide-gaps", action="store_true")
    parser.add_argument("--standalone-guide-gap", action="store_true")
    parser.add_argument("--guide-focus", action="store_true")
    parser.add_argument("--standalone-guide-focus", action="store_true")
    parser.add_argument("--standalone-guide-top-edge", action="store_true")
    parser.add_argument("--standalone-guide-artwork", action="store_true")
    parser.add_argument("--standalone-guide-series-artwork", action="store_true")
    parser.add_argument("--standalone-guide-parent-primary", action="store_true")
    parser.add_argument("--standalone-guide-parent-thumb", action="store_true")
    parser.add_argument("--guide-sort", action="store_true")
    parser.add_argument("--guide-now-next-profile", choices=["first", "second"])
    parser.add_argument("--guide-date", action="store_true")
    parser.add_argument("--guide-recordings", action="store_true")
    parser.add_argument("--guide-paging", action="store_true")
    parser.add_argument("--guide-in-player-anchor", action="store_true")
    parser.add_argument("--guide-favorites-paging", action="store_true")
    parser.add_argument("--guide-premiere-paging", action="store_true")
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-channel-picker-") as temp:
        folder = Path(temp)
        # A real rolling stream must outlast native Picker accessibility transitions.
        duration = 600 if args.guide_extra_categories or args.guide_premiere_paging or args.guide_sort or args.guide_tv_favorites else 180
        segments = generate_segments(folder, duration=duration)
        with ThreadingHTTPServer(("127.0.0.1", args.port), Fixture) as server:
            server.provider = args.provider
            server.guide_cancel = args.guide_cancel
            server.guide_favorite = args.guide_favorite or args.guide_filter
            server.current_channel_favorite = args.current_channel_favorite
            server.current_record = args.current_record
            server.guide_filter = args.guide_filter or args.guide_tv_favorites
            server.guide_categories = args.guide_categories
            server.guide_extra_categories = args.guide_extra_categories
            server.guide_gaps = args.guide_gaps or args.standalone_guide_gap
            server.standalone_guide_gap = args.standalone_guide_gap
            server.standalone_guide_series_artwork = args.standalone_guide_series_artwork
            server.standalone_guide_parent_primary = args.standalone_guide_parent_primary
            server.standalone_guide_parent_thumb = args.standalone_guide_parent_thumb
            server.standalone_guide_library_artwork = (server.standalone_guide_series_artwork or server.standalone_guide_parent_primary
                                                       or server.standalone_guide_parent_thumb)
            server.standalone_guide_artwork = args.standalone_guide_artwork or server.standalone_guide_library_artwork
            server.guide_focus = (args.guide_focus or args.standalone_guide_focus or server.standalone_guide_artwork
                                  or args.standalone_guide_top_edge or args.guide_sort or args.guide_tv_favorites)
            server.release_program_artwork = Event()
            server.guide_now_next_profile = args.guide_now_next_profile
            server.guide_date = args.guide_date
            server.guide_recordings = args.guide_recordings
            server.guide_paging = args.guide_paging or args.guide_favorites_paging or args.guide_in_player_anchor
            server.guide_premiere_paging = args.guide_premiere_paging
            server.gap_beta_replaced = False
            server.arm_favorite_readback_hold = False
            server.favorite_readback_held = False
            server.reject_close = args.reject_close
            server.segments = segments
            server.media = {segment: (folder / segment).read_bytes() for _, segment in segments}
            server.lock = Lock()
            server.channels = CHANNELS
            if server.guide_paging:
                server.channels = tuple({
                    "Id": f"guide-{number:03d}", "Name": f"Guide Channel {number:03d}", "ChannelNumber": str(number),
                } for number in range(1, 106))
            if args.guide_in_player_anchor:
                # The Live TV library uses server order. Number sorting places the playing channel at row 61 in Guide.
                server.channels = (dict(CHANNELS[0], ChannelNumber="61"), *(
                    channel for channel in server.channels if channel["Id"] != "guide-061"
                ))
            if server.guide_premiere_paging:
                server.channels = tuple(
                    dict(CHANNELS[0], ChannelNumber="61") if number == 61 else
                    {"Id": f"guide-{number:03d}", "Name": f"Guide Channel {number:03d}", "ChannelNumber": str(number)}
                    for number in range(1, 176)
                )
            if args.guide_now_next_profile == "second":
                server.channels = (CHANNELS[0], dict(CHANNELS[1], Name="Independent Beta Channel"))
            if args.player_order:
                server.channels = (
                    dict(CHANNELS[0], Name="Later Alpha Channel", ChannelNumber="10.10"),
                    dict(CHANNELS[1], Name="Earlier Beta Channel", ChannelNumber="10.2"),
                )
            if args.guide_sort:
                server.channels = (
                    dict(CHANNELS[0], Name="Later Alpha Channel"),
                    dict(CHANNELS[1], Name="Earlier Beta Channel"),
                )
            if args.guide_tv_favorites:
                server.favorites = {"beta"}
            elif args.guide_favorites_paging:
                server.favorites = {"guide-007", "guide-103"}
            elif args.guide_paging:
                server.favorites = {"guide-103"}
            elif args.guide_favorite and not args.guide_filter:
                server.favorites = set()
            else:
                server.favorites = {"alpha", "beta"} if args.player_order == "tvos" else {"alpha"}
            server.active = None
            server.clock = time.monotonic()
            now = datetime.now(timezone.utc)
            server.airing_changed = False
            server.beta_in_lineup = True
            server.alpha_in_lineup = True
            server.start = now - timedelta(minutes=5)
            shortened_window = server.guide_categories or server.guide_extra_categories or server.guide_now_next_profile
            server.end = now + (timedelta(minutes=25) if shortened_window else timedelta(hours=1))
            if args.standalone_guide_top_edge:
                window_start = now.replace(minute=30 * (now.minute // 30), second=0, microsecond=0)
                server.start = window_start - timedelta(minutes=1)
                server.end = window_start + timedelta(minutes=85, seconds=19)
            server.state = dict(lifecycle=[], favoriteChanges=[], invalidRequests=0, recordingWrites=0,
                                media={"alpha": 0, "beta": 0}, artwork={"alpha": 0, "beta": 0})
            if server.current_channel_favorite:
                server.state["playerFavoriteReceipts"] = []
            if server.current_record:
                server.state["playerRecordReceipts"] = []
            if server.guide_recordings:
                server.state["recordingReads"] = []
            if server.guide_focus:
                server.state["focusSchedule"] = dict(
                    start=server.start.isoformat(), end=server.end.isoformat(),
                    upcomingEnd=(server.end + timedelta(hours=1)).isoformat(),
                )
            if server.guide_favorite:
                server.state["favoriteReadbackFailures"] = 0
            if (server.guide_filter or server.guide_categories or server.guide_extra_categories
                    or server.guide_now_next_profile or server.guide_date or server.guide_paging or server.guide_premiere_paging):
                server.state["guideWindows"] = []
            if (server.standalone_guide_gap or args.standalone_guide_focus or server.standalone_guide_artwork
                    or args.standalone_guide_top_edge):
                server.state["guideWindows"] = []
            if server.standalone_guide_artwork:
                server.state["programArtwork"] = dict(details=[], images=[], held=False, released=False,
                                                      mismatched=False, redirectTargetHits=0)
            if server.standalone_guide_library_artwork:
                server.state["programArtwork"]["seriesOwners"] = []
            if server.standalone_guide_parent_primary or server.standalone_guide_parent_thumb:
                server.state["programArtwork"]["parentOwners"] = []
            if server.standalone_guide_parent_thumb:
                server.state["programArtwork"].update(thumbOwners=[], thumbImages=[])
            if args.guide_cancel:
                server.state["guideCancellation"] = dict(
                    timerIDs=[GUIDE_TIMER, GUIDE_OTHER_TIMER], seriesIDs=[GUIDE_SERIES], deleteAttempts=[]
                )
            print(f"http://127.0.0.1:{server.server_port}", flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
