#!/usr/bin/env python3
"""Serve authorized Home On Now listings, rejection phases and signed HLS tuning."""

import argparse
from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory
from threading import Event, Lock
import time
from urllib.parse import parse_qs, urlsplit

shared = run_path(Path(__file__).with_name("run-live-channel-picker-fixture.py"))
Base = shared["Fixture"]
CHANNELS = shared["CHANNELS"]


class OnNowFixture(Base):
    def media_response(self, channel, contents, mime):
        if mime == "video/mp2t":
            with self.server.lock:
                self.server.state["segments"][channel] += 1
        return super().media_response(channel, contents, mime)

    def program(self, channel):
        item = super().program(channel)
        if self.server.on_now_carousel:
            item["Overview"] = {
                "alpha-program": "Alpha's currently authorized programme summary.",
                "alpha-replacement": "Alpha's replacement programme summary.",
                "beta-program": "Beta's separate programme summary.",
            }[item["Id"]]
        return item

    def do_GET(self):
        target = urlsplit(self.path)
        query = parse_qs(target.query)
        if self.server.on_now_image_types and {"a" * 32, "b" * 32}.intersection(target.path.split("/")):
            with self.server.lock:
                self.server.state["programmeDetails"].append(target.path)
            return self.reply(403)
        if (self.server.on_now_image_types or self.server.on_now_carousel) and target.path.startswith("/Items/") and "/Images/" in target.path:
            if target.path not in ("/Items/alpha/Images/Primary", "/Items/beta/Images/Primary"):
                return self.scoped_programme_art(target.path, query)
        if self.server.on_now_artwork:
            if target.path == "/fixture/on-now-artwork-redirect-target":
                with self.server.lock:
                    self.server.state["redirectTargetHits"] += 1
                return self.reply(404)
            components = target.path.strip("/").split("/")
            if (len(components) == 4 and components[0] == "Items" and components[2] == "Images"
                    and components[1] in ("alpha-program", "alpha-replacement", "beta-program", "alpha-expired", "alpha-upcoming", "unknown-program")):
                return self.recommendation_image(components[1], components[3], query)
        if target.path == "/LiveTv/Programs/Recommended":
            if not self.authenticated():
                return self.reply(401)
            is_probe = query == {"Limit": ["1"], "IsAiring": ["true"]}
            if not is_probe and query != {"Limit": ["15"], "IsAiring": ["true"]}:
                return self.reject()
            with self.server.lock:
                self.server.state["programProbes" if is_probe else "recommendations"] += 1
                alpha = self.programs("alpha")
                beta = self.program("beta")
                unknown = {**beta, "Id": "unknown-program", "Name": "Unlisted Program", "ChannelId": "unlisted"}
                items = [alpha[1]] if is_probe else [alpha[0], alpha[1], beta, alpha[2], unknown]
                if self.server.on_now_artwork and not is_probe:
                    for item in items:
                        if item["Id"] != "beta-program" or self.server.airing_changed:
                            item["ImageTags"] = {"Primary": item["Id"] + "-primary"}
                if self.server.on_now_image_types and not is_probe:
                    for item in items:
                        owner = item["Id"]
                        item["ImageTags"] = {"Primary": owner + "-primary"}
                        item["BackdropImageTags"] = [owner + "-backdrop", owner + "-unused-backdrop"]
                        item["SeriesId"] = "a" * 32
                        item["SeriesPrimaryImageTag"] = "foreign-series"
                        item["ParentPrimaryImageItemId"] = "b" * 32
                        item["ParentPrimaryImageTag"] = "foreign-parent"
                        if owner in ("alpha-program", "alpha-replacement"):
                            item["ImageTags"].update(Thumb=owner + "-thumb", Banner=owner + "-banner")
                    # Deliberately differs from channel-number order and keeps invalid items around the current ones.
                    items = [alpha[0], beta, alpha[1], alpha[2], unknown]
                if self.server.on_now_carousel and not is_probe:
                    items = [alpha[0], beta, alpha[1], alpha[2], unknown]
                    for item in items:
                        item["ImageTags"] = {"Primary": item["Id"] + "-primary"}
            return self.reply(200, {"Items": items})
        if target.path == "/LiveTv/Channels":
            if not self.authenticated() or query.get("UserId") != ["viewer"]:
                return self.reply(401)
            is_probe = query == {"Limit": ["1"], "UserId": ["viewer"]}
            if not is_probe and (query.get("EnableUserData") != ["true"] or query.get("AddCurrentProgram") != ["true"]):
                return self.reject()
            with self.server.lock:
                self.server.state["channelProbes" if is_probe else "lineups"] += 1
                channels = [dict(channel, CurrentProgram=self.program(channel["Id"]),
                                 UserData={"IsFavorite": channel["Id"] in self.server.favorites})
                            for channel in CHANNELS if not (self.server.beta_revoked and channel["Id"] == "beta")]
                return self.reply(200, {"Items": channels[:1] if is_probe else channels})
        if target.path == "/LiveTv/Programs":
            key = "scheduleChecks" if query.get("EnableTotalRecordCount") == ["false"] else "playbackScheduleChecks"
            with self.server.lock:
                self.server.state[key].append(query.get("ChannelIds", [""])[0])
        if (self.server.on_now_artwork or self.server.on_now_image_types or self.server.on_now_carousel) and target.path.startswith("/LiveTv/Programs/"):
            with self.server.lock:
                self.server.state["programmeDetails"].append(target.path)
            return self.reply(404)
        return super().do_GET()

    def scoped_programme_art(self, path, query):
        parts = path.strip("/").split("/")
        owner = parts[1]
        kind = "/".join(parts[3:])
        variants = {
            "Primary": ("primary", shared["PROGRAM_PRIMARY"]),
            "Thumb": ("thumb", shared["PARENT_THUMB"]),
            "Banner": ("banner", shared["PARENT_PRIMARY"]),
            "Backdrop/0": ("backdrop", shared["SERIES_PRIMARY"]),
        }
        if owner not in ("alpha-program", "alpha-replacement", "beta-program") or kind not in variants:
            return self.reject()
        if owner == "beta-program" and kind in ("Thumb", "Banner"):
            return self.reject()
        part, image = variants[kind]
        if not self.authenticated() or query != {
            "tag": [owner + "-" + part], "maxWidth": ["640"], "maxHeight": ["640"],
        }:
            return self.reject()
        with self.server.lock:
            self.server.state["artworkTypes"].append(owner + ":" + kind)
        self.send_response(200)
        self.send_header("Content-Type", "image/png")
        self.send_header("Content-Length", str(len(image)))
        self.end_headers()
        try:
            self.wfile.write(image)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def recommendation_image(self, item_id, image_type, query):
        if (image_type != "Primary" or not self.authenticated() or "Authorization" not in self.headers or query != {
            "tag": [item_id + "-primary"], "maxWidth": ["640"], "maxHeight": ["640"],
        }):
            return self.reject()
        with self.server.lock:
            self.server.state["programmeImages"].append(item_id)
        if item_id == "beta-program":
            self.send_response(302)
            self.send_header("Location", f"http://localhost:{self.server.server_port}/fixture/on-now-artwork-redirect-target")
            self.send_header("Content-Length", "0")
            return self.end_headers()
        if item_id == "alpha-program":
            if not self.server.release_old_artwork.wait(timeout=90):
                return self.reply(504)
            with self.server.lock:
                self.server.state["releasedArtwork"] = True
            image = shared["STALE_PROGRAM_PRIMARY"]
        elif item_id == "alpha-replacement":
            image = shared["PROGRAM_PRIMARY"]
        else:
            return self.reject()
        self.send_response(200)
        self.send_header("Content-Type", "image/png")
        self.send_header("Content-Length", str(len(image)))
        self.end_headers()
        try:
            self.wfile.write(image)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/fixture/release-on-now-artwork" and self.server.on_now_artwork:
            self.server.release_old_artwork.set()
            return self.reply(204)
        if path == "/fixture/revoke-beta":
            with self.server.lock:
                self.server.beta_revoked = True
                return self.reply(204)
        return super().do_POST()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", choices=("jellyfin", "emby"), default="jellyfin")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--programme-artwork", action="store_true")
    modes.add_argument("--programme-image-types", action="store_true")
    modes.add_argument("--programme-carousel", action="store_true")
    args = parser.parse_args()
    with TemporaryDirectory(prefix="moonfin-home-on-now-hls-") as temp:
        folder = Path(temp)
        segments = shared["generate_segments"](folder)
        content = {segment: (folder / segment).read_bytes() for _, segment in segments}
    with ThreadingHTTPServer(("127.0.0.1", 0), OnNowFixture) as server:
        server.provider = args.provider
        server.on_now_artwork = args.programme_artwork
        server.on_now_image_types = args.programme_image_types
        server.on_now_carousel = args.programme_carousel
        server.release_old_artwork = Event()
        # This fixture reuses the ordinary tuner and guide methods with all extra guide modes off.
        for flag in ("standalone_guide_artwork", "standalone_guide_gap", "standalone_guide_library_artwork",
                     "guide_now_next_profile", "guide_categories", "guide_extra_categories", "guide_focus",
                     "guide_cancel", "guide_gaps", "guide_date", "guide_paging", "guide_premiere_paging",
                     "guide_favorite", "gap_beta_replaced", "favorite_readback_held", "arm_favorite_readback_hold"):
            setattr(server, flag, False)
        server.alpha_in_lineup = server.beta_in_lineup = True
        server.channels = CHANNELS
        server.reject_close = False
        server.segments = segments
        server.media = content
        server.lock = Lock()
        server.favorites = {"alpha"}
        server.active = None
        server.clock = time.monotonic()
        now = datetime.now(timezone.utc)
        server.airing_changed = server.beta_revoked = False
        server.start = now - timedelta(minutes=5)
        server.end = now + timedelta(hours=1)
        server.state = dict(lifecycle=[], favoriteChanges=[], invalidRequests=0, recordingWrites=0,
                            recommendations=0, lineups=0, channelProbes=0, programProbes=0,
                            scheduleChecks=[], playbackScheduleChecks=[],
                            media={"alpha": 0, "beta": 0}, segments={"alpha": 0, "beta": 0},
                            artwork={"alpha": 0, "beta": 0})
        if server.on_now_artwork:
            server.state.update(programmeImages=[], programmeDetails=[], redirectTargetHits=0, releasedArtwork=False)
        if server.on_now_image_types or server.on_now_carousel:
            server.state.update(artworkTypes=[], programmeDetails=[])
        print(f"MOONFIN_HOME_ON_NOW_URL=http://127.0.0.1:{server.server_port}", flush=True)
        server.serve_forever()
