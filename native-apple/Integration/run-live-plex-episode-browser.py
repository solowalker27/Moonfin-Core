"""Start a disposable stock Plex server with generated TV episodes and a scoped test credential."""

import argparse
import contextlib
import json
import re
import signal
import subprocess
import tempfile
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Event, Lock
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import Request, urlopen

IMAGE = "sha256:a19e49b18432058b13fef630ae2d42357da3b82f03db692246c236323c35cd95"
TITLE = "Moonfin Plex Episode Fixture"
TEST_TOKEN = "stock-plex-synthetic-viewer"
HLS = "/video/:/transcode/universal"
ENCODER = r"[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}"
CAPPED_KBPS = "4000"
SPLIT_EPISODES = (
    ((32, "teal", 350), (93, "blue", 440)),
    ((42, "maroon", 520), (86, "lime", 990)),
)
SPLIT_BOOKMARKS = (62_000, 65_000)
SPLIT_REPLACEMENT_CUE = "Bonjour Split"
SPLIT_SIDECAR_CUES = ("Saved first file sidecar", "Saved second file sidecar")
EPISODE_CUES = {1: "Default caption from the original episode", 2: "Default caption from the picked episode"}
CHOSEN_CUES = {1: "Chosen Japanese caption from the original episode", 2: "Chosen Japanese caption from the picked episode"}
EMBEDDED_DEFAULT_CUES = {1: "English default original episode", 2: "English default picked episode"}
EMBEDDED_CHOSEN_CUES = {1: "Bonjour Original", 2: "Bonjour Replacement"}


def command(*arguments):
    return subprocess.check_output(arguments, stderr=subprocess.PIPE, text=True).strip()


def timeline_seed(upstream, episode, position=65000, duration=120_000):
    parameters = {"ratingKey": episode, "key": f"/library/metadata/{episode}", "duration": duration,
                  "identifier": "com.plexapp.plugins.library", "X-Plex-Session-Identifier": "episode-fixture-seed"}
    for state, time_ms in [("playing", position - 1000), ("playing", position), ("stopped", position)]:
        upstream("/:/timeline?" + urlencode({**parameters, "state": state, "time": time_ms}))
        time.sleep(0.4)


class AuthenticatedLoopback(BaseHTTPRequestHandler):
    def do_GET(self):
        if urlsplit(self.path).path == "/fixture/episode-audio" and self.server.episode_tracks:
            with self.server.lock:
                body = json.dumps({**self.server.episode_tracks, "events": self.server.events}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self.forward()

    def do_POST(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if not self.server.next_up or not self.is_fixture_viewer(query):
            self.send_error(404)
            return
        if route.path == "/fixture/next-up-preview-observed":
            self.record("preview-observed", self.server.episode_tracks["episodes"][0]["id"])
        elif route.path == "/fixture/next-up-release-stop" and self.server.holds_stop:
            self.server.releases_stop.set()
        elif route.path == "/fixture/next-up-release-encoder" and self.server.capped == "held":
            self.server.releases_encoder.set()
        else:
            self.send_error(404)
            return
        self.send_response(204)
        self.end_headers()

    def do_HEAD(self):
        self.forward()

    def do_PUT(self):
        route = urlsplit(self.path)
        if self.server.episode_tracks and re.fullmatch(r"/library/parts/\d+", route.path):
            query = parse_qs(route.query)
            if self.is_fixture_viewer(query):
                if self.server.split_caption_replacement:
                    self.switch_split_caption(route.path, query)
                    return
                if self.server.capped_embedded_carry:
                    self.switch_capped_embedded(route.path, query)
                    return
                if self.server.capped_audio_switch or self.server.capped_next_up_audio_carry:
                    self.switch_capped_audio(route.path, query)
                    return
                self.record("preference-write", route.path.rsplit("/", 1)[-1])
        self.send_error(405)

    def switch_split_caption(self, path, query):
        original = self.server.episode_tracks["episodes"][0]
        part = original["splitParts"][1]
        alternate = part["alternateSubtitleID"]
        if path != f"/library/parts/{part['part']}" or query != {"subtitleStreamID": [str(alternate)], "allParts": ["0"]}:
            self.record("unexpected-preference-write", path)
            self.send_error(400)
            return
        self.record("caption-preference-write", part["part"], position=str(alternate))
        headers = {"X-Plex-Client-Identifier": "plex-episode-browser", "X-Plex-Product": "Moonfin", "Accept": "application/json"}
        request = Request(self.server.upstream + path + "?" + urlencode(query, doseq=True), method="PUT", headers=headers)
        try:
            with urlopen(request, timeout=15) as response:
                body = response.read()
                info = Request(f"{self.server.upstream}/library/metadata/{original['id']}", headers=headers)
                with urlopen(info, timeout=15) as readback:
                    item = json.load(readback)["MediaContainer"]["Metadata"][0]
                rendition = item["Media"][0]
                first, second = rendition["Part"]
                for actual, expected in zip((first, second), original["splitParts"]):
                    caption = alternate if expected["part"] == part["part"] else expected["savedSubtitleID"]
                    selected = [(row["streamType"], row["id"]) for row in actual["Stream"] if row.get("selected")]
                    if (str(item["ratingKey"]) != original["id"] or str(rendition["id"]) != original["rendition"]
                            or str(actual["id"]) != expected["part"]
                            or sorted(selected) != [(2, expected["defaultAudioID"]), (3, caption)]):
                        self.send_error(409)
                        return
                self.record("split-caption-verified-readback", original["id"], position=str(alternate))
                with self.server.lock:
                    self.server.capped_embedded_selection[original["id"]] = alternate
                self.send_response(response.code)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
        except HTTPError as error:
            self.send_error(error.code)

    def switch_capped_audio(self, path, query):
        episodes = self.server.episode_tracks["episodes"]
        eligible = episodes if self.server.capped_next_up_audio_carry else episodes[-1:]
        episode = next((item for item in eligible if path == f"/library/parts/{item['part']}"), None)
        alternate = episode.get("alternateAudioID") if episode else None
        expected = {"audioStreamID": [str(alternate)], "allParts": ["0"]}
        if alternate is None or query != expected:
            self.record("unexpected-preference-write", path)
            self.send_error(400)
            return
        if self.server.capped_next_up_audio_carry and episode == episodes[-1] and not self.old_title_ended(episodes[0]["id"]):
            self.record("unexpected-preference-write", path)
            self.send_error(409)
            return
        self.record("preference-write", episode["part"], position=expected["audioStreamID"][0])
        if self.server.capped_audio_switch == "rejected" or (self.server.capped_next_up_audio_carry == "preference-rejected"
                                                          and episode == episodes[-1]):
            with self.server.lock:
                self.server.capped_audio_denials.add(episode["id"])
            self.send_error(503)
            return
        headers = {"X-Plex-Client-Identifier": "plex-episode-browser", "X-Plex-Product": "Moonfin", "Accept": "application/json"}
        request = Request(self.server.upstream + path + "?" + urlencode(query, doseq=True), method="PUT", headers=headers)
        try:
            with urlopen(request, timeout=15) as response:
                body = response.read()
                with self.server.lock:
                    self.server.capped_audio_selection[episode["id"]] = episode["alternateAudioID"]
                self.send_response(response.code)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
        except HTTPError as error:
            self.send_error(error.code)

    def old_title_ended(self, item):
        with self.server.lock:
            active = next((row for row in reversed(self.server.events)
                           if row["event"] == "encoder-started" and row["item"] == item), None)
            return (active and any(row["event"] == "encoder-scoped-absence" and row["session"] == active["session"]
                                   for row in self.server.events)
                    and any(row["event"] == "stopped" and row["item"] == item for row in self.server.events))

    def switch_capped_embedded(self, path, query):
        first, successor = self.server.episode_tracks["episodes"]
        match = next((episode for episode in (first, successor) if path == f"/library/parts/{episode['part']}"), None)
        full = match["embedded"]["fullIDs"] if match else []
        caption_id = full[0] if len(full) == 1 else None
        if caption_id is None or query != {"subtitleStreamID": [str(caption_id)], "allParts": ["0"]}:
            self.record("unexpected-preference-write", path)
            self.send_error(400)
            return
        if match == successor and not self.old_title_ended(first["id"]):
            self.record("unexpected-preference-write", path)
            self.send_error(409)
            return

        self.record("caption-preference-write", match["part"], position=str(caption_id))
        if match == successor and self.server.capped_embedded_carry == "preference-rejected":
            with self.server.lock:
                self.server.denied_embedded.add(match["id"])
            self.send_error(503)
            return

        headers = {"X-Plex-Client-Identifier": "plex-episode-browser", "X-Plex-Product": "Moonfin", "Accept": "application/json"}
        request = Request(self.server.upstream + path + "?" + urlencode(query, doseq=True), method="PUT", headers=headers)
        try:
            with urlopen(request, timeout=15) as response:
                body = response.read()
                with self.server.lock:
                    self.server.capped_embedded_selection[match["id"]] = caption_id
                self.send_response(response.code)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
        except HTTPError as error:
            self.send_error(error.code)

    def embedded_readback(self, item, body):
        episode = next((ep for ep in self.server.episode_tracks["episodes"]
                        if item == f"/library/metadata/{ep['id']}"), None)
        if not episode:
            return
        with self.server.lock:
            expected = self.server.capped_embedded_selection.get(episode["id"])
            refused = episode["id"] in self.server.denied_embedded
        if expected is None and not refused:
            return
        expected = episode["savedSubtitleID"] if refused else expected
        item_data = json.loads(body)["MediaContainer"]["Metadata"][0]
        media = item_data["Media"][0]
        part = media["Part"][0]
        audio = [int(row["id"]) for row in part["Stream"] if row["streamType"] == 2 and row.get("selected")]
        captions = [int(row["id"]) for row in part["Stream"] if row["streamType"] == 3 and row.get("selected")]
        if (str(item_data["ratingKey"]) == episode["id"] and str(media["id"]) == episode["rendition"]
                and str(part["id"]) == episode["part"] and audio == [episode["defaultAudioID"]] and captions == [expected]):
            event = "refused-caption-readback" if refused else "caption-preference-readback"
            self.record(event, episode["id"], position=str(expected))

    def is_fixture_viewer(self, query):
        token = self.headers.get("X-Plex-Token") or query.get("X-Plex-Token", [None])[0]
        device = self.headers.get("X-Plex-Client-Identifier") or query.get("X-Plex-Client-Identifier", [None])[0]
        return token == TEST_TOKEN and device == "plex-episode-browser"

    def record(self, event, item, session=None, position=None):
        with self.server.lock:
            record = {"event": event, "item": item, "session": session, "time": position}
            if self.server.next_up:
                record["recordedAt"] = time.monotonic()
            self.server.events.append(record)

    def capped_request(self, path, query):
        if not self.server.capped:
            return None
        leaf = re.fullmatch(fr"{HLS}/session/({ENCODER})/base/(index\.m3u8|\d+\.ts)", path)
        if leaf:
            session, resource = leaf.groups()
            with self.server.lock:
                plan = self.server.encoder_plans.get(session)
            return ("playlist" if resource.endswith(".m3u8") else "segment", plan, session) if plan else None
        if path not in (HLS + "/decision", HLS + "/start.m3u8", HLS + "/stop"):
            return None
        session = query.get("session", [None])[0]
        if not session or not re.fullmatch(ENCODER, session):
            return None
        if path.endswith("/stop"):
            with self.server.lock:
                plan = self.server.encoder_plans.get(session)
            return "release", plan, session
        if (query.get("maxVideoBitrate") != [CAPPED_KBPS] or query.get("protocol") != ["hls"]
                or query.get("mediaIndex") != ["0"]):
            return None
        episode = next((ep for ep in self.server.episode_tracks["episodes"]
                        if query.get("path") == [f"/library/metadata/{ep['id']}"]), None)
        if not episode:
            return None
        part = query.get("partIndex")
        if parts := episode.get("splitParts"):
            if part not in (["0"], ["1"]):
                return None
            episode = {**episode, **parts[int(part[0])]}
        elif part != ["0"]:
            return None
        return ("decision" if path.endswith("/decision") else "start", episode, session)

    def before_capped_request(self, action, episode, session):
        if action not in {"decision", "start", "release"}:
            return True
        item = episode["id"] if episode else ""
        self.record("encoder-" + action + "-requested", item, session, CAPPED_KBPS if action != "release" else None)
        if action == "release" and item == self.server.episode_tracks["episodes"][0]["id"]:
            if self.server.capped_next_up_audio_carry or self.server.capped_embedded_carry or self.server.split_caption_replacement:
                with self.server.lock:
                    title_stopped = any(row["event"] == "stopped" and row["item"] == item for row in self.server.events)
                if not title_stopped:
                    return True
            if self.server.capped == "rejected":
                self.record("encoder-release-rejected", item, session)
                self.send_error(503)
                return False
            if self.server.capped == "held" and not self.server.releases_encoder.wait(timeout=18):
                self.send_error(504)
                return False
        return True

    def after_capped_request(self, action, episode, session, status, body, path):
        if not episode or self.command != "GET":
            return
        item = episode["id"]
        if action == "decision" and status == 200:
            container = json.loads(body)["MediaContainer"]
            selected = container["Metadata"][0]
            media = selected["Media"][0]
            if episode.get("splitParts"):
                parts = media["Part"]
                expected = [file["part"] for file in episode["splitParts"]]
                active = [row for row in parts if row.get("selected")]
                if [str(row["id"]) for row in parts] != expected or len(active) != 1:
                    raise ValueError("Stock Plex did not confirm the exact ordered split file graph.")
                part = active[0]
            else:
                part = media["Part"][0]
            audio = [int(track["id"]) for track in part["Stream"]
                     if track["streamType"] == 2 and track.get("selected")]
            with self.server.lock:
                requested_audio = self.server.capped_audio_selection.get(item)
                requested_caption = self.server.capped_embedded_selection.get(item)
            expected_audio = requested_audio or episode["defaultAudioID"]
            if (str(selected["ratingKey"]) != item or str(media["id"]) != episode["rendition"]
                    or str(part["id"]) != episode["part"] or part["decision"] != "transcode"
                    or container["resourceSession"] != session or audio != [expected_audio]):
                raise ValueError("Stock Plex did not confirm the exact capped file and saved audio.")
            with self.server.lock:
                self.server.encoder_plans[session] = episode
            self.record("encoder-decision-confirmed", item, session, str(media["bitrate"]))
            if episode.get("splitParts"):
                video = [track for track in part["Stream"] if track["streamType"] == 1 and track.get("decision") == "transcode"]
                captions = [(int(row["id"]), row.get("decision")) for row in part["Stream"] if row["streamType"] == 3]
                expected_caption = (requested_caption if requested_caption is not None
                                    and requested_caption == episode.get("alternateSubtitleID") else episode["savedSubtitleID"])
                burned = [identifier for identifier, verdict in captions if verdict == "burn"]
                if len(video) != 1 or not 0 < int(video[0]["bitrate"]) <= int(CAPPED_KBPS) or burned != [expected_caption]:
                    raise ValueError("Stock Plex did not confirm the split file’s saved caption and capped video.")
                self.record("encoder-selected-part", item, session, episode["part"])
                self.record("encoder-split-caption-confirmed", item, session, str(expected_caption))
            elif self.server.capped_mixed:
                video = [row for row in part["Stream"] if row["streamType"] == 1 and row.get("decision") == "transcode"]
                if (len(video) != 1 or not 0 < int(video[0]["bitrate"]) <= int(CAPPED_KBPS)
                        or any(row.get("decision") == "burn" for row in part["Stream"] if row["streamType"] == 3)):
                    raise ValueError("Stock Plex did not confirm capped video with a local saved SRT.")
                self.record("encoder-selected-part", item, session, episode["part"])
            if (self.server.capped_audio_switch or self.server.capped_next_up_audio_carry
                    or self.server.capped_embedded_carry or self.server.manual_capped_split or self.server.capped_mixed):
                self.record("encoder-audio-confirmed", item, session, str(expected_audio))
            if self.server.capped_embedded_carry:
                video = [row for row in part["Stream"] if row["streamType"] == 1 and row.get("decision") == "transcode"]
                captions = [(int(row["id"]), row.get("decision")) for row in part["Stream"] if row["streamType"] == 3]
                expect = (requested_caption, "burn") if requested_caption is not None else (episode["savedSubtitleID"], "ignore")
                if len(video) != 1 or not 0 < int(video[0]["bitrate"]) <= int(CAPPED_KBPS) or captions != [expect]:
                    raise ValueError("Stock Plex did not confirm the capped episode's exact caption and video decision.")
                self.record("encoder-caption-confirmed", item, session, f"{expect[1]}:{expect[0]}")
        elif action == "release":
            self.record("encoder-release-receipt", item, session, str(status))
        elif action == "start" and status == 200:
            self.record("encoder-started", item, session)
        elif action == "playlist" and status == 404:
            self.record("encoder-scoped-absence", item, session, str(status))
        elif action == "segment" and status in (200, 206):
            if (self.server.capped_audio_switch or self.server.capped_next_up_audio_carry
                    or self.server.capped_embedded_carry or self.server.manual_capped_split or self.server.capped_mixed):
                if status != 200:
                    return
                with self.server.lock:
                    if session in self.server.capped_audio_samples:
                        return
                    self.server.capped_audio_samples.add(session)
                if self.server.capped_artifacts:
                    (self.server.capped_artifacts / f"episode-{item}-{session}-first.ts").write_bytes(body)
                self.record("encoder-first-segment", item, session)
            elif path.endswith("/00000.ts"):
                if self.server.capped_artifacts and status == 200:
                    (self.server.capped_artifacts / f"episode-{item}-first.ts").write_bytes(body)
                self.record("encoder-first-segment", item, session)

    def capped_mixed_catalog_snapshot(self, path, body):
        old, picked = self.server.episode_tracks["episodes"]
        if path == f"/library/metadata/{picked['id']}":
            with self.server.lock:
                old_stopped = any(row["event"] == "stopped" and row["item"] == old["id"] for row in self.server.events)
            if old_stopped:
                self.record("picked-fresh-rendition-read", picked["id"])
                return body
            stale_event = "picked-stale-original-confirmed"
        elif path == f"/library/metadata/{picked['season']}/children":
            stale_event = "picked-stale-original-listed"
        else:
            return body
        data = json.loads(body)
        episode, = [row for row in data["MediaContainer"]["Metadata"] if str(row["ratingKey"]) == picked["id"]]
        rendition, = episode["Media"]
        parts = rendition["Part"]
        if (str(rendition["id"]) != picked["rendition"]
                or [str(part["id"]) for part in parts] != [file["part"] for file in picked["splitParts"]]):
            raise ValueError("The stock picker listing did not contain the exact mixed split rendition.")
        changed = parts[-1]
        changed["key"] = changed["key"].rsplit("/", 1)[0] + "/stale-original.mp4"
        self.record(stale_event, picked["id"], position=str(changed["id"]))
        return json.dumps(data).encode()

    def forward(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        capped = self.capped_request(route.path, query)
        if self.server.direct_split and route.path.startswith(HLS + "/") and self.is_fixture_viewer(query):
            self.record("unexpected-encoder", route.path)
            self.send_error(400)
            return
        is_caption = any(episode.get("caption") == route.path
                         or any(track["route"] == route.path for track in episode.get("alternates", []))
                         or any(part.get("caption") == route.path for part in episode.get("splitParts", []))
                         for episode in (self.server.episode_tracks or {}).get("episodes", []))
        if not (route.path == "/:/timeline" or route.path.startswith(("/library/sections", "/library/metadata/", "/library/parts/"))
                or (is_caption and self.server.episode_tracks) or capped):
            self.send_error(404)
            return
        device = self.headers.get("X-Plex-Client-Identifier") or query.get("X-Plex-Client-Identifier", [None])[0]
        # AVPlayer obtains child playlist and segment URLs from the approved stock master.
        if not self.is_fixture_viewer(query):
            token = self.headers.get("X-Plex-Token") or query.get("X-Plex-Token", [None])[0]
            if (not capped or capped[0] not in {"playlist", "segment"}
                    or token not in (None, TEST_TOKEN) or device not in (None, "plex-episode-browser")):
                self.send_error(401)
                return
            device = "plex-episode-browser"
        if capped and not self.before_capped_request(*capped):
            return
        if is_caption and self.command == "GET":
            self.record("caption", route.path)
            if route.path == self.server.unavailable_caption:
                self.send_error(404)
                return
        if self.server.next_up and route.path == "/:/timeline" and query.get("state") == ["stopped"]:
            item = query.get("ratingKey", [""])[0]
            first = self.server.episode_tracks["episodes"][0]["id"]
            if item == first:
                self.record("stop-requested", item, query.get("X-Plex-Session-Identifier", [None])[0],
                            query.get("time", [None])[0])
                if self.server.rejects_stop:
                    self.record("stop-rejected", item)
                    self.send_error(503)
                    return
                if self.server.holds_stop and not self.server.releases_stop.wait(timeout=18):
                    self.send_error(504)
                    return
        query.pop("X-Plex-Token", None)
        forwarded = self.server.upstream + route.path + "?" + urlencode(query, doseq=True)
        media_request = "/parts/" in route.path or is_caption or (capped and capped[0] in {"start", "playlist", "segment"})
        headers = {"X-Plex-Client-Identifier": device, "X-Plex-Product": "Moonfin", "Accept": "*/*" if media_request else "application/json"}
        if range_header := self.headers.get("Range"):
            headers["Range"] = range_header
        transfer = Request(forwarded, method=self.command, headers=headers)
        try:
            response = urlopen(transfer, timeout=15)
        except HTTPError as error:
            response = error
        with contextlib.closing(response):
            body = response.read() if self.command != "HEAD" else b""
            changed_body = False
            if self.server.stale_capped_mixed_original and response.code == 200 and self.command == "GET":
                snapshot = self.capped_mixed_catalog_snapshot(route.path, body)
                changed_body = snapshot is not body
                body = snapshot
            if capped:
                action, episode, session = capped
                if ((self.server.manual_capped_split or self.server.capped_mixed) and action == "playlist" and episode
                        and self.is_fixture_viewer(parse_qs(route.query))
                        and self.headers.get("X-Plex-Token") == TEST_TOKEN):
                    self.record("encoder-authenticated-playlist", episode["id"], session, str(response.code))
                self.after_capped_request(*capped, response.code, body, route.path)
            if is_caption and self.server.capped_artifacts and response.code == 200 and self.command == "GET":
                track_id = route.path.rsplit("/", 1)[-1]
                (self.server.capped_artifacts / f"saved-caption-{track_id}.srt").write_bytes(body)
            if self.server.episode_tracks and response.code < 300 and self.command == "GET":
                if route.path == "/:/timeline":
                    self.record(query.get("state", ["unknown"])[0], query.get("ratingKey", [""])[0],
                                query.get("X-Plex-Session-Identifier", [None])[0], query.get("time", [None])[0])
                elif match := re.match(r"/library/parts/(\d+)(?:/|$)", route.path):
                    self.record("part", match[1])
                elif self.server.capped_embedded_carry and route.path.startswith("/library/metadata/"):
                    self.embedded_readback(route.path, body)
                elif self.server.capped_next_up_audio_carry:
                    successor = self.server.episode_tracks["episodes"][-1]
                    with self.server.lock:
                        expected_audio = self.server.capped_audio_selection.get(successor["id"])
                        refused = successor["id"] in self.server.capped_audio_denials
                    if refused:
                        expected_audio = successor["defaultAudioID"]
                    if expected_audio and route.path == f"/library/metadata/{successor['id']}":
                        item = json.loads(body)["MediaContainer"]["Metadata"][0]
                        part = item["Media"][0]["Part"][0]
                        audio = [int(row["id"]) for row in part["Stream"] if row["streamType"] == 2 and row.get("selected")]
                        captions = [row["key"] for row in part["Stream"] if row["streamType"] == 3 and row.get("selected")]
                        if audio == [expected_audio] and captions == [successor["caption"]]:
                            kind = "refused-audio-readback" if refused else "carried-audio-readback"
                            self.record(kind, successor["id"], position=str(expected_audio))
            self.send_response(response.code)
            for field in ("Content-Type", "Content-Length", "Content-Range", "Accept-Ranges"):
                if changed_body and field == "Content-Length":
                    self.send_header(field, str(len(body)))
                elif response.headers.get(field):
                    self.send_header(field, response.headers[field])
            self.end_headers()
            if self.command != "HEAD":
                try:
                    self.wfile.write(body)
                except (ConnectionResetError, BrokenPipeError):
                    pass


def create_episode_audio(output, color, tracks, embedded=(), duration=120, capped=False):
    arguments = ["ffmpeg", "-nostdin", "-v", "error", "-filter_threads", "1",
                 "-f", "lavfi", "-i", f"color=c={color}:s=320x180:r=12"]
    for _, frequency in tracks:
        arguments.extend(("-f", "lavfi", "-i", f"sine=frequency={frequency}:sample_rate=44100"))
    for _, path, _ in embedded:
        arguments.extend(("-i", str(path)))
    arguments.extend(("-map", "0:v", "-t", str(duration), "-c:v", "libx264", "-threads", "1",
                      "-preset", "ultrafast", "-c:a", "aac", "-movflags", "+faststart"))
    if capped:
        arguments.extend(("-b:v", "6000k", "-minrate", "6000k", "-maxrate", "6000k", "-bufsize", "12000k",
                          "-x264-params", "nal-hrd=cbr"))
    for index, (language, _) in enumerate(tracks):
        arguments.extend(("-map", f"{index + 1}:a", f"-metadata:s:a:{index}", f"language={language}",
                          f"-disposition:a:{index}", "default" if index == 0 else "0"))
    if embedded:
        arguments.extend(("-c:s", "mov_text"))
        for index, (language, _, forced) in enumerate(embedded):
            title = "Default English" if language == "eng" else "Chosen French Forced" if forced else "Chosen French"
            disposition = "default" if language == "eng" else "forced" if forced else "0"
            arguments.extend(("-map", f"{len(tracks) + index + 1}:s", "-metadata:s:s:" + str(index), f"language={language}",
                              "-metadata:s:s:" + str(index), f"handler_name={title}",
                              "-disposition:s:" + str(index), disposition))
    command(*arguments, str(output))


def write_embedded_cue(path, text, duration=None):
    def timestamp(milliseconds):
        seconds, remaining = divmod(milliseconds, 1000)
        minutes, seconds = divmod(seconds, 60)
        return f"00:{minutes:02d}:{seconds:02d},{remaining:03d}"

    caption_end = duration * 1_000 if duration is not None else 180_000
    times = range(100, min(178_000, caption_end), 2_000)
    path.write_text("\n\n".join(f"{index}\n{timestamp(start)} --> {timestamp(min(start + 1_850, caption_end))}\n{text}"
                                    for index, start in enumerate(times, 1)) + "\n")


def embedded_fixture_tracks(upstream, episode, part, season, mode, *, capped=False):
    def read_part():
        detail = json.loads(upstream(f"/library/metadata/{episode}"))["MediaContainer"]["Metadata"][0]
        media = detail["Media"][0]
        return media["id"], media["Part"][0]

    forced_only = mode == "forced" and season == 2
    expected = 2 if mode == "ambiguous" and season == 2 else int(not forced_only)
    for _ in range(18):
        rendition, current = read_part()
        captions = [row for row in current.get("Stream", []) if row.get("streamType") == 3
                    and not row.get("key") and row.get("codec") in {"mov_text", "tx3g"}]
        english = [row for row in captions if row.get("languageCode") in {"en", "eng"}]
        french = [row for row in captions if row.get("languageCode") in {"fr", "fra", "fre"}]
        forced = [row for row in french if row.get("forced") in (True, 1, "1")
                  or "forced" in row.get("displayTitle", "").lower()]
        french = [row for row in french if row not in forced]
        expected_forced = int(forced_only or (capped and season == 2))
        if len(english) == 1 and len(french) == expected and len(forced) == expected_forced:
            break
        time.sleep(0.4)
    else:
        raise RuntimeError(f"Plex did not index the expected native caption streams on file {part['id']}: {captions}")
    default = english[0]
    if not capped:
        upstream(f"/library/parts/{part['id']}?" + urlencode({"subtitleStreamID": default["id"], "allParts": "0"}), "PUT")
        verified_rendition, fresh = read_part()
        selected = [row["id"] for row in fresh.get("Stream", []) if row.get("streamType") == 3 and row.get("selected") == 1]
        if fresh["id"] != part["id"] or verified_rendition != rendition or selected != [default["id"]]:
            raise RuntimeError("Plex did not confirm the chosen embedded default on the original fixture rendition and part.")
    if expected == 2 and french[0]["displayTitle"] != french[1]["displayTitle"]:
        raise RuntimeError("The stock ambiguous embedded choices must have the same advertised title.")
    return {"rendition": str(rendition), "embedded": {"defaultCue": EMBEDDED_DEFAULT_CUES[season],
             "chosenCue": EMBEDDED_CHOSEN_CUES[season], "defaultID": default["id"],
             "fullIDs": [row["id"] for row in french], "forcedIDs": [row["id"] for row in forced],
             "fullTitle": french[0]["displayTitle"] if french else None}}


def fixture_captions(upstream, episode, part, season, carry_mode=None):
    def streams(current):
        return [row for row in current.get("Stream", []) if row.get("streamType") == 3
                and re.fullmatch(r"/library/streams/\d+(?:\.srt)?", row.get("key") or "")
                and row.get("codec") == "srt"]

    def read_part():
        detail = json.loads(upstream(f"/library/metadata/{episode}"))["MediaContainer"]["Metadata"][0]
        return detail["Media"][0]["Part"][0]

    def group(captions, language, forced=False):
        return [track for track in captions if track.get("languageCode") in language
                and bool(track.get("forced")) == forced]

    full_count = 2 if season == 2 and carry_mode == "ambiguous" else int(carry_mode is not None)
    forced_count = int(season == 2 and carry_mode is not None)
    for _ in range(18):
        captions = streams(part)
        defaults = group(captions, {"eng", "en"})
        full = group(captions, {"jpn", "ja"})
        forced = group(captions, {"jpn", "ja"}, forced=True)
        if len(defaults) == 1 and len(full) == full_count and len(forced) == forced_count:
            break
        time.sleep(0.4)
        part = read_part()
    else:
        indexed = [(row.get("languageCode"), row.get("forced"), row.get("displayTitle")) for row in captions]
        raise RuntimeError(f"Unexpected stock SRT metadata on fixture file {part['id']}: {indexed}")
    caption = defaults[0]
    query = urlencode({"subtitleStreamID": caption["id"], "allParts": "0"})
    upstream(f"/library/parts/{part['id']}?{query}", "PUT")
    fresh = read_part()
    accepted = [row for row in streams(fresh) if row.get("selected") is True or row.get("selected") == 1]
    if fresh["id"] != part["id"] or len(accepted) != 1 or accepted[0]["id"] != caption["id"]:
        raise RuntimeError("Plex did not confirm the synthetic file's default subtitle.")
    alternates = [{"route": row["key"], "title": row["displayTitle"], "forced": bool(row.get("forced"))}
                  for row in full + forced]
    if len(full) == 1:
        alternates[0]["cue"] = CHOSEN_CUES[season]
    if full_count == 2 and full[0]["displayTitle"] != full[1]["displayTitle"]:
        raise RuntimeError("The stock ambiguous SRT options must have indistinguishable titles.")
    return {"caption": caption["key"], "cue": EPISODE_CUES[season], "alternates": alternates, "savedSubtitleID": caption["id"]}



def split_episode_fixture(upstream, item, season, season_number, caption_replacement=False, sidecars=None):
    def rendition():
        detail = json.loads(upstream(f"/library/metadata/{item}"))["MediaContainer"]["Metadata"][0]
        return detail, detail["Media"][0]
    for _ in range(30):
        detail, media = rendition()
        parts = media["Part"]
        expects_second_embedded = sidecars == "embedded-decoy" or caption_replacement and season_number == 1
        expected_streams = [3, 4 if expects_second_embedded else 3]
        if len(detail["Media"]) == 1 and [len(file.get("Stream", [])) for file in parts] == expected_streams:
            break
        time.sleep(0.5)
    else:
        raise RuntimeError("Stock Plex did not identify one two-part TV rendition with its authored streams.")

    saved = []
    for index, part in enumerate(parts, 1):
        audio, = [row["id"] for row in part["Stream"] if row["streamType"] == 2]
        caption, = [row for row in part["Stream"] if row["streamType"] == 3
                    and row.get("codec") == ("srt" if sidecars else "mov_text")
                    and row.get("languageCode") in ("eng", "en")]
        query = urlencode({"subtitleStreamID": caption["id"], "allParts": "0"})
        upstream(f"/library/parts/{part['id']}?{query}", "PUT")
        embedded_cue = f"Saved caption in season {season_number} file {index}"
        record = {"part": str(part["id"]), "duration": part["duration"], "defaultAudioID": audio,
                  "savedSubtitleID": caption["id"], "cue": embedded_cue}
        if sidecars:
            key = caption.get("key")
            cue = SPLIT_SIDECAR_CUES[index - 1]
            if not re.fullmatch(r"/library/streams/\d+(?:\.srt)?", key or "") or cue not in upstream(key):
                raise RuntimeError("Stock Plex did not serve the exact authored split SRT.")
            record.update(caption=key, cue=cue)
            if sidecars == "embedded-decoy" and index == 2:
                record.update(embeddedCue=embedded_cue)
        if caption_replacement and season_number == 1 and index == 2:
            alternate, = [row for row in part["Stream"] if row["streamType"] == 3
                          and row.get("codec") == "mov_text" and row.get("languageCode") in ("fra", "fre", "fr")]
            record.update(alternateSubtitleID=alternate["id"], alternateSubtitleTitle=alternate["displayTitle"],
                          alternateCue=SPLIT_REPLACEMENT_CUE)
        saved.append(record)
    bookmark = SPLIT_BOOKMARKS[season_number - 1]
    runtime = sum(piece["duration"] for piece in saved)
    timeline_seed(upstream, item, position=bookmark, duration=runtime)
    verified, fresh = rendition()
    if (fresh["id"] != media["id"] or verified.get("viewOffset") != bookmark
            or not saved[0]["duration"] < bookmark < runtime):
        raise RuntimeError("Stock Plex did not retain the requested split bookmark and rendition.")
    for expected, part in zip(saved, fresh["Part"]):
        selected = [(row["streamType"], row["id"]) for row in part["Stream"] if row.get("selected")]
        if str(part["id"]) != expected["part"] or sorted(selected) != [
                (2, expected["defaultAudioID"]), (3, expected["savedSubtitleID"])]:
            raise RuntimeError(f"Stock Plex did not retain the separate file's saved tracks: {selected}")
    return {"id": str(item), "season": str(season), "rendition": str(media["id"]), "part": saved[1]["part"],
            "splitParts": saved, "bookmark": bookmark, "runtime": runtime}


def main():
    def stop(signum, _):
        raise SystemExit(signum)

    signal.signal(signal.SIGTERM, stop)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--image", default=IMAGE, help="Locally available stock Plex Media Server image.")
    tracks = parser.add_mutually_exclusive_group()
    tracks.add_argument("--carry-audio", action="store_true", help="Generate reordered languages and distinct audio tones.")
    tracks.add_argument("--ambiguous-audio", action="store_true", help="Give the destination two indistinguishably named Japanese choices.")
    tracks.add_argument("--subtitle-off", action="store_true", help="Seed an approved SRT default on both stock episodes.")
    tracks.add_argument("--carry-subtitles", choices=("chosen", "ambiguous", "unavailable"),
                        help="Generate explicit Japanese SRT choices alongside the saved English defaults.")
    tracks.add_argument("--carry-embedded", choices=("chosen", "ambiguous"),
                        help="Generate native English defaults and exact local French MOV_TEXT tracks.")
    tracks.add_argument("--next-up", choices=("normal", "held", "rejected"),
                        help="Generate a short opening episode and trace the stock Next Up Stop boundary.")
    parser.add_argument("--next-up-audio", choices=("chosen", "ambiguous"),
                        help="Allow time for native audio selection before Next Up, optionally with two matching target tracks.")
    parser.add_argument("--next-up-subtitle-default", action="store_true",
                        help="Seed a visible selected English SRT on both Next Up episodes.")
    parser.add_argument("--next-up-subtitles", choices=("chosen", "ambiguous", "unavailable"),
                        help="Add named and forced stock SRT choices to Next Up, with optional fallback cases.")
    parser.add_argument("--next-up-embedded", choices=("chosen", "ambiguous", "forced"),
                        help="Generate full and forced stock native text captions for Next Up.")
    parser.add_argument("--next-up-capped", choices=("held", "rejected"),
                        help="Use 4 Mbps capped HLS and hold or reject the old encoder release.")
    parser.add_argument("--capped-audio-switch", choices=("applied", "rejected"),
                        help="Accept or reject one exact audio-only stock preference change on the second capped episode.")
    parser.add_argument("--capped-next-up-audio-carry", choices=("chosen", "ambiguous", "preference-rejected"),
                        help="Verify a newly selected audio track against the exact capped successor.")
    parser.add_argument("--capped-next-up-embedded-carry", choices=("chosen", "ambiguous", "forced", "preference-rejected"),
                        help="Exercise an exact capped full MOV_TEXT choice with saved SRT controls.")
    parser.add_argument("--manual-capped-episode-audio", action="store_true",
                        help="Keep the capped audio fixtures' second episode at its 65-second manual picker bookmark.")
    parser.add_argument("--manual-capped-episode-embedded", action="store_true",
                        help="Verify the second capped MOV_TEXT episode's 65-second manual picker bookmark.")
    parser.add_argument("--manual-capped-split-episodes", action="store_true",
                        help="Generate two stacked TV episodes with exact per-file saved tracks and manual bookmarks.")
    parser.add_argument("--direct-split-episodes", action="store_true",
                        help="Generate two stacked Direct Play episodes and trace their original-file requests.")
    parser.add_argument("--direct-mixed-episodes", choices=("split-first", "single-first"),
                        help="Generate a mixed single-file and split-file Direct Play episode pair.")
    parser.add_argument("--direct-mixed-subtitle-off", choices=("embedded-decoy", "sidecar-only"),
                        help="Save an external SRT on every file, with an optional native legible decoy on file two.")
    parser.add_argument("--capped-mixed-episodes", choices=("split-first", "single-first"),
                        help="Generate a mixed single-file and split-file pair with separate verified capped encoders.")
    parser.add_argument("--stale-capped-mixed-original", action="store_true",
                        help="Confirm an old second file before Stop, then serve fresh stock playback metadata.")
    parser.add_argument("--align-split-caption-end", action="store_true",
                        help="End the split episodes' MOV_TEXT cues within each original's audio and video duration.")
    parser.add_argument("--split-caption-replacement", action="store_true",
                        help="Generate one explicit alternate old second-file burn before the split handoff.")
    parser.add_argument("--capped-artifacts", type=Path, help="Save real negotiated test HLS sample segments.")
    args = parser.parse_args()
    split_episodes = args.manual_capped_split_episodes or args.direct_split_episodes
    mixed_episodes = args.direct_mixed_episodes or args.capped_mixed_episodes

    def has_split_originals(season):
        return split_episodes or (mixed_episodes == "split-first" and season == 1
                                  or mixed_episodes == "single-first" and season == 2)

    if args.next_up_capped and not args.next_up:
        parser.error("--next-up-capped requires --next-up")
    if args.capped_audio_switch and (not args.next_up_capped or not args.next_up_subtitle_default):
        parser.error("--capped-audio-switch requires --next-up-capped and --next-up-subtitle-default")
    if args.capped_next_up_audio_carry and (not args.next_up_capped or not args.next_up_subtitle_default or args.capped_audio_switch):
        parser.error("--capped-next-up-audio-carry requires a capped Next Up fixture with saved captions")
    if args.capped_next_up_embedded_carry and (not args.next_up_capped or args.next_up_embedded
                                                or args.capped_audio_switch or args.capped_next_up_audio_carry):
        parser.error("--capped-next-up-embedded-carry requires its own capped Next Up fixture")
    if args.manual_capped_episode_audio and not args.capped_next_up_audio_carry:
        parser.error("--manual-capped-episode-audio requires the capped audio carry media")
    if args.manual_capped_episode_embedded and not args.capped_next_up_embedded_carry:
        parser.error("--manual-capped-episode-embedded requires the capped embedded caption fixture")
    if (args.manual_capped_split_episodes or args.capped_mixed_episodes) and (
            not args.next_up_capped or args.next_up_subtitle_default or args.next_up_subtitles
            or args.next_up_embedded or args.next_up_audio or args.capped_audio_switch
            or args.capped_next_up_audio_carry or args.capped_next_up_embedded_carry):
        parser.error("Capped split and mixed episodes require their own capped fixtures")
    if (args.direct_split_episodes or args.direct_mixed_episodes) and (not args.next_up or args.next_up_capped
            or args.next_up_subtitle_default or args.next_up_subtitles or args.next_up_embedded or args.next_up_audio):
        parser.error("Direct split and mixed episodes require an uncapped Next Up fixture")
    if args.direct_mixed_subtitle_off and args.direct_mixed_episodes != "single-first":
        parser.error("--direct-mixed-subtitle-off requires the Direct single-first fixture")
    if args.stale_capped_mixed_original and args.capped_mixed_episodes != "single-first":
        parser.error("--stale-capped-mixed-original requires the capped single-first fixture")
    if sum(bool(mode) for mode in (args.manual_capped_split_episodes, args.direct_split_episodes,
                                   args.direct_mixed_episodes, args.capped_mixed_episodes)) > 1:
        parser.error("Choose one split or mixed episode fixture")
    if args.align_split_caption_end and not (split_episodes or mixed_episodes):
        parser.error("--align-split-caption-end requires a split episode fixture")
    if args.split_caption_replacement and not args.manual_capped_split_episodes:
        parser.error("--split-caption-replacement requires --manual-capped-split-episodes")
    if args.capped_artifacts:
        if not args.next_up_capped:
            parser.error("--capped-artifacts requires --next-up-capped")
        args.capped_artifacts.mkdir(parents=True, exist_ok=True)
    if (args.next_up_subtitle_default or args.next_up_subtitles or args.next_up_embedded) and not args.next_up:
        parser.error("Next Up subtitle options require --next-up")
    if args.next_up_audio and not args.next_up:
        parser.error("--next-up-audio requires --next-up")
    capped_embedded = args.capped_next_up_embedded_carry
    embedded_mode = args.carry_embedded or args.next_up_embedded or capped_embedded
    opening_duration = 180 if args.next_up_embedded else 120 if args.capped_next_up_audio_carry or capped_embedded else 96 if args.next_up_audio or args.next_up_subtitles else 86
    subtitle_carry = args.carry_subtitles or args.next_up_subtitles
    selected_srt = args.subtitle_off or args.next_up_subtitle_default or subtitle_carry or capped_embedded
    uses_episode_tracks = args.carry_audio or args.ambiguous_audio or args.subtitle_off or args.carry_subtitles or args.carry_embedded or args.next_up
    with tempfile.TemporaryDirectory(prefix="moonfin-plex-episode-stock-") as temp:
        root = Path(temp)
        config = root / "config"
        support = config / "Library" / "Application Support" / "Plex Media Server"
        support.mkdir(parents=True)
        (support / "Preferences.xml").write_text(
            '<?xml version="1.0" encoding="utf-8"?><Preferences AcceptedEULA="1" FriendlyName="Moonfin Episode Fixtures" '
            'allowedNetworks="127.0.0.0/255.0.0.0,172.16.0.0/255.240.0.0,192.168.0.0/255.255.0.0" />'
        )
        shows = root / "shows"
        for season, color in [(1, "teal"), (2, "navy")]:
            folder = shows / TITLE / f"Season {season:02d}"
            folder.mkdir(parents=True)
            output = folder / f"{TITLE} - s{season:02d}e01.mp4"
            if has_split_originals(season):
                for part, (duration, part_color, frequency) in enumerate(SPLIT_EPISODES[season - 1], 1):
                    split_output = output.with_stem(f"{output.stem} - pt{part}")
                    subtitle = root / f"split-caption-{season}-{part}.srt"
                    cue = f"Saved caption in season {season} file {part}"
                    caption_duration = duration if args.align_split_caption_end else None
                    write_embedded_cue(subtitle, cue, duration=caption_duration)
                    embedded = [("eng", subtitle, False)]
                    if args.direct_mixed_subtitle_off:
                        write_embedded_cue(split_output.with_suffix(".en.srt"), SPLIT_SIDECAR_CUES[part - 1],
                                           duration=duration)
                        if args.direct_mixed_subtitle_off != "embedded-decoy" or part != 2:
                            embedded = []
                    if args.split_caption_replacement and season == 1 and part == 2:
                        alternate = root / "split-caption-alternate.srt"
                        write_embedded_cue(alternate, SPLIT_REPLACEMENT_CUE, duration=caption_duration)
                        embedded.append(("fra", alternate, False))
                    create_episode_audio(split_output, part_color, [("eng", frequency)], embedded, duration=duration,
                                         capped=bool(args.next_up_capped))
                continue
            if mixed_episodes:
                single_color, tone, duration = ("navy", 440, 92) if season == 1 else ("maroon", 520, 120)
                tracks = [("eng", 270), ("jpn", tone)] if args.capped_mixed_episodes else [("eng", tone)]
                create_episode_audio(output, single_color, tracks, duration=duration, capped=bool(args.capped_mixed_episodes))
                if args.capped_mixed_episodes or args.direct_mixed_subtitle_off:
                    output.with_suffix(".en.srt").write_text(f"1\n00:00:00,100 --> 00:01:58,000\n{EPISODE_CUES[season]}\n")
                continue
            if uses_episode_tracks:
                tracks = [("eng", 440), ("jpn", 660)] if season == 1 else [("eng", 490), ("fra", 550), ("jpn", 990)]
                if season == 2 and (args.ambiguous_audio or args.next_up_audio == "ambiguous"
                                    or args.capped_next_up_audio_carry == "ambiguous"):
                    tracks.append(("jpn", 1100))
                embedded = []
                if embedded_mode:
                    forced_only = embedded_mode == "forced" and season == 2
                    captions = [("eng", EMBEDDED_DEFAULT_CUES[season], False),
                                ("fra", "Bonjour Forced" if forced_only else EMBEDDED_CHOSEN_CUES[season], forced_only)]
                    if embedded_mode == "ambiguous" and season == 2:
                        captions.append(("fra", "Bonjour Duplicate", False))
                    if capped_embedded and season == 2 and not forced_only:
                        captions.append(("fra", "Bonjour Forced", True))
                    if season == 2:
                        captions.reverse()
                    for index, (language, cue, forced) in enumerate(captions):
                        subtitle = root / f"embedding-{season}-{index}.srt"
                        write_embedded_cue(subtitle, cue)
                        embedded.append((language, subtitle, forced))
                duration = 180 if embedded_mode and not capped_embedded else opening_duration if args.next_up and season == 1 else 120
                create_episode_audio(output, color, tracks, embedded, duration=duration, capped=bool(args.next_up_capped))
                captions = {}
                if selected_srt:
                    captions["en"] = EPISODE_CUES[season]
                if subtitle_carry:
                    captions["ja"] = CHOSEN_CUES[season]
                    if season == 2:
                        captions["ja.forced"] = "Forced Japanese caption from the picked episode"
                        if subtitle_carry == "ambiguous":
                            captions["jpn"] = "Second full Japanese caption from the picked episode"
                for language, cue in captions.items():
                    output.with_suffix(f".{language}.srt").write_text(f"1\n00:00:00,100 --> 00:01:58,000\n{cue}\n")
            else:
                command("ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", f"color=c={color}:s=320x180:r=12",
                        "-f", "lavfi", "-i", f"sine=frequency={430 + season * 110}:sample_rate=44100",
                        "-t", "120", "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "aac",
                        "-movflags", "+faststart", str(output))
        container = None
        network = command("docker", "network", "create", f"moonfin-plex-episodes-{uuid.uuid4().hex[:8]}")
        try:
            container = command("docker", "run", "--detach", "--rm", "--pull", "never", "--network", network,
                                "--publish", "127.0.0.1::32400",
                                "--mount", f"type=bind,source={config},target=/config",
                                "--mount", f"type=bind,source={shows},target=/shows,readonly", args.image)

            def upstream(path, method="GET"):
                return command("docker", "exec", container, "curl", "-fsS", "--max-time", "15", "-X", method,
                               "-H", "Accept: application/json", "-H", "X-Plex-Client-Identifier: plex-episode-browser",
                               f"http://127.0.0.1:32400{path}")

            for _ in range(50):
                try:
                    upstream("/library/sections")
                    break
                except subprocess.CalledProcessError:
                    time.sleep(1)
            else:
                raise RuntimeError("The disposable Plex Media Server did not become ready.")
            query = urlencode({"name": TITLE, "type": "show", "agent": "tv.plex.agents.series",
                               "scanner": "Plex TV Series", "language": "en-US", "location": "/shows"})
            upstream("/library/sections?" + query, "POST")
            listing = json.loads(upstream("/library/sections"))["MediaContainer"]
            section = next(value["key"] for value in listing["Directory"] if value["title"] == TITLE)
            upstream(f"/library/sections/{section}/refresh")
            for _ in range(70):
                library = json.loads(upstream(f"/library/sections/{section}/all"))["MediaContainer"]
                entries = library.get("Metadata", [])
                if entries:
                    series = entries[0]["ratingKey"]
                    children = json.loads(upstream(f"/library/metadata/{series}/children"))["MediaContainer"].get("Metadata", [])
                    if len(children) == 2:
                        second = next(row["ratingKey"] for row in children if row["index"] == 2)
                        episodes = json.loads(upstream(f"/library/metadata/{second}/children"))["MediaContainer"].get("Metadata", [])
                        if episodes:
                            duration = 180_000 if embedded_mode and not args.manual_capped_episode_embedded else 120_000
                            if not (split_episodes or mixed_episodes):
                                timeline_seed(upstream, episodes[0]["ratingKey"], duration=duration)
                            break
                time.sleep(1)
            else:
                raise RuntimeError("Plex did not index both generated seasons.")
            host = command("docker", "port", container, "32400/tcp")
            if not re.fullmatch(r"127\.0\.0\.1:\d+", host):
                raise RuntimeError("Plex did not publish its disposable port to loopback.")
            episode_tracks = None
            unavailable_caption = None
            if uses_episode_tracks:
                records = []
                for season in sorted(children, key=lambda row: row["index"]):
                    season_id = season["ratingKey"]
                    index = json.loads(upstream(f"/library/metadata/{season_id}/children"))["MediaContainer"]
                    episode = index["Metadata"][0]["ratingKey"]
                    detail = json.loads(upstream(f"/library/metadata/{episode}"))["MediaContainer"]["Metadata"][0]
                    if has_split_originals(season["index"]):
                        records.append(split_episode_fixture(upstream, episode, season_id, season["index"],
                                                             caption_replacement=args.split_caption_replacement,
                                                             sidecars=args.direct_mixed_subtitle_off))
                        continue
                    if mixed_episodes:
                        rendition, = detail["Media"]
                        original, = rendition["Part"]
                        bookmark = SPLIT_BOOKMARKS[season["index"] - 1]
                        runtime = original["duration"]
                        timeline_seed(upstream, episode, position=bookmark, duration=runtime)
                        saved = json.loads(upstream(f"/library/metadata/{episode}"))["MediaContainer"]["Metadata"][0]
                        if saved.get("viewOffset") != bookmark:
                            raise RuntimeError("Stock Plex did not retain the single-file fixture bookmark.")
                        record = {"id": str(episode), "season": str(season_id), "rendition": str(rendition["id"]),
                                  "part": str(original["id"]), "bookmark": bookmark, "runtime": runtime}
                        if args.capped_mixed_episodes:
                            audio, = [row["id"] for row in original["Stream"] if row["streamType"] == 2
                                      and row.get("languageCode") in {"ja", "jpn"}]
                            upstream(f"/library/parts/{original['id']}?audioStreamID={audio}&allParts=0", "PUT")
                            record.update(fixture_captions(upstream, episode, original, season["index"]), defaultAudioID=audio)
                            fresh = json.loads(upstream(f"/library/metadata/{episode}"))["MediaContainer"]["Metadata"][0]
                            selected, = [row["id"] for row in fresh["Media"][0]["Part"][0]["Stream"]
                                         if row["streamType"] == 2 and row.get("selected")]
                            if selected != audio:
                                raise RuntimeError("Plex did not retain the mixed single-file fixture's saved audio.")
                        if args.direct_mixed_subtitle_off:
                            record.update(fixture_captions(upstream, episode, original, season["index"]))
                        records.append(record)
                        continue
                    part = detail["Media"][0]["Part"][0]
                    record = {"id": str(episode), "season": str(season_id), "part": str(part["id"])}
                    if args.next_up_capped:
                        japanese_default = season["index"] == 2 and not args.capped_next_up_audio_carry
                        languages = {"ja", "jpn"} if japanese_default else {"en", "eng"}
                        audio = next(row for row in part["Stream"]
                                     if row["streamType"] == 2 and row.get("languageCode") in languages)
                        upstream(f"/library/parts/{part['id']}?audioStreamID={audio['id']}&allParts=0", "PUT")
                        fresh = json.loads(upstream(f"/library/metadata/{episode}"))["MediaContainer"]["Metadata"][0]["Media"][0]
                        saved = [row["id"] for row in fresh["Part"][0]["Stream"]
                                 if row["streamType"] == 2 and row.get("selected")]
                        if saved != [audio["id"]] or fresh["Part"][0]["id"] != part["id"]:
                            raise RuntimeError("Plex did not retain the fixture's exact saved audio choice.")
                        record.update(rendition=str(fresh["id"]), defaultAudioID=audio["id"])
                        if args.capped_audio_switch and season["index"] == 2:
                            alternate = next(row for row in part["Stream"]
                                             if row["streamType"] == 2 and row.get("languageCode") in {"en", "eng"})
                            record.update(defaultAudioTitle=audio["displayTitle"], alternateAudioID=alternate["id"],
                                          alternateAudioTitle=alternate["displayTitle"])
                        if args.capped_next_up_audio_carry:
                            record["defaultAudioTitle"] = audio["displayTitle"]
                            alternatives = [row for row in part["Stream"]
                                            if row["streamType"] == 2 and row.get("languageCode") in {"ja", "jpn"}]
                            if len(alternatives) == 1:
                                alternate = alternatives[0]
                                record.update(alternateAudioID=alternate["id"], alternateAudioTitle=alternate["displayTitle"])
                    if selected_srt:
                        record.update(fixture_captions(upstream, episode, part, season["index"], subtitle_carry))
                        if season["index"] == 2 and subtitle_carry == "unavailable":
                            unavailable_caption = next(track["route"] for track in record["alternates"] if not track["forced"])
                    if args.next_up and season["index"] == 1:
                        bookmark = 62_000 if args.next_up_embedded or capped_embedded else 70_000
                        timeline_seed(upstream, episode, position=bookmark, duration=opening_duration * 1_000)
                        fresh = json.loads(upstream(f"/library/metadata/{episode}"))["MediaContainer"]["Metadata"][0]
                        if fresh.get("viewOffset") != bookmark:
                            raise RuntimeError(f"Plex returned {fresh.get('viewOffset')} for the {bookmark} ms Next Up bookmark.")
                        record["bookmark"] = bookmark
                    if (args.manual_capped_episode_audio or args.manual_capped_episode_embedded) and season["index"] == 2:
                        verified = json.loads(upstream(f"/library/metadata/{episode}"))["MediaContainer"]["Metadata"][0]
                        if verified.get("viewOffset") != 65_000:
                            raise RuntimeError("Plex did not retain the exact manual episode bookmark.")
                    if embedded_mode:
                        record.update(embedded_fixture_tracks(upstream, episode, part, season["index"], embedded_mode,
                                                             capped=bool(capped_embedded)))
                        if args.carry_embedded:
                            bookmark = 62_000 if season["index"] == 1 else 65_000
                            if season["index"] == 1:
                                timeline_seed(upstream, episode, position=bookmark, duration=180_000)
                            verified = json.loads(upstream(f"/library/metadata/{episode}"))["MediaContainer"]["Metadata"][0]
                            if verified.get("viewOffset") != bookmark:
                                raise RuntimeError(f"Plex did not confirm the configured source bookmark for {episode}.")
                            record["bookmark"] = bookmark
                    records.append(record)
                episode_tracks = {"library": str(section), "series": str(series), "episodes": records}
            with ThreadingHTTPServer(("127.0.0.1", args.port), AuthenticatedLoopback) as proxy:
                proxy.lock = Lock()
                proxy.events = []
                proxy.episode_tracks = episode_tracks
                proxy.next_up = args.next_up is not None
                proxy.holds_stop = args.next_up == "held"
                proxy.rejects_stop = args.next_up == "rejected"
                proxy.releases_stop = Event()
                proxy.capped = args.next_up_capped
                proxy.capped_artifacts = args.capped_artifacts
                proxy.manual_capped_split = args.manual_capped_split_episodes
                proxy.capped_mixed = bool(args.capped_mixed_episodes)
                proxy.stale_capped_mixed_original = args.stale_capped_mixed_original
                proxy.direct_split = args.direct_split_episodes or args.direct_mixed_episodes is not None
                proxy.split_caption_replacement = args.split_caption_replacement
                proxy.capped_audio_switch = args.capped_audio_switch
                proxy.capped_audio_selection = {}
                proxy.capped_audio_denials = set()
                proxy.capped_next_up_audio_carry = args.capped_next_up_audio_carry
                proxy.capped_embedded_carry = capped_embedded
                proxy.capped_embedded_selection = {}
                proxy.denied_embedded = set()
                proxy.capped_audio_samples = set()
                proxy.releases_encoder = Event()
                proxy.encoder_plans = {}
                proxy.unavailable_caption = unavailable_caption
                proxy.upstream = f"http://{host}"
                print(f"MOONFIN_STOCK_PLEX_EPISODE_BROWSER_URL=http://127.0.0.1:{proxy.server_port}", flush=True)
                proxy.serve_forever()
        finally:
            if container:
                command("docker", "stop", container)
            command("docker", "network", "rm", network)


if __name__ == "__main__":
    main()
