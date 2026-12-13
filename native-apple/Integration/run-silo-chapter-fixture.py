#!/usr/bin/env python3
"""Serve edition-specific Silo chapters and offset HLS playback on loopback."""

import argparse
from datetime import datetime, timezone
from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock, Thread
from time import sleep, time
from urllib.parse import parse_qs, urlsplit

HERE = Path(__file__).resolve().parent
EMBEDDED = run_path(str(HERE / "run-silo-embedded-subtitle-fixture.py"))
ROOT, SESSION, OFFSET = (EMBEDDED[key] for key in ("ROOT", "SESSION", "OFFSET"))
ALTERNATE = "chapter-alternate"
SPRITES = "/api/v2/artwork/trickplay/"
MANIFEST = "/api/v2/watch/movie-fixture/trickplay"
CHAPTERS = {
    "fixture-file": [
        {"title": "Original chapter", "start_seconds": 105},
        {"title": "Before the stream window", "start_seconds": 70},
    ],
    ALTERNATE: [{"title": "Alternate chapter", "start_seconds": 126.5}],
}


class ChapterFixture(EMBEDDED["EmbeddedFixture"]):
    def has_profile(self):
        if self.server.apple_tv:
            return (self.has_account() and self.headers.get("X-Profile-Id") == "fixture-family"
                    and self.headers.get("X-Profile-Token") is None)
        return super().has_profile()

    def profile_title(self):
        title = super().profile_title()
        return {**title, "versions": [{**version, "chapters": CHAPTERS["fixture-file"]}
                                     for version in title["versions"]]}

    def do_GET(self):
        route = urlsplit(self.path)
        if self.server.apple_tv and route.path == "/api/v2/profiles" and self.has_account():
            return self.json({"items": [{"id": "fixture-family", "name": "Family", "has_pin": False, "is_primary": True}]})
        if self.server.storyboards:
            if self.server.capture_device and route.path == "/fixture/storyboards/captures":
                with self.server.state_lock:
                    return self.json([{"index": index, "fileID": file_id}
                                      for index, (file_id, _) in enumerate(self.server.captures)])
            capture_prefix = "/fixture/storyboards/captures/"
            if self.server.capture_device and route.path.startswith(capture_prefix):
                index, _, sample = route.path.removeprefix(capture_prefix).partition("/")
                with self.server.state_lock:
                    if index.isdecimal() and int(index) < len(self.server.captures) and sample in ("", "later"):
                        frames = self.server.captures[int(index)][1]
                        return self.response(200, frames[1 if sample == "later" else 0], "image/png")
                return self.json({"code": "missing_capture"}, 404)
            if route.path == "/fixture/storyboards":
                with self.server.state_lock:
                    return self.json({"manifests": self.server.storyboard_reads, "sprites": self.server.sprite_reads,
                                      "manifestAttempts": self.server.manifest_attempts, "spriteAttempts": self.server.sprite_attempts,
                                      "rejectedSprites": self.server.rejected_sprites, "progress": self.server.chapter_progress})
            if route.path == MANIFEST:
                return self.storyboard_manifest(parse_qs(route.query))
            if route.path.startswith(SPRITES):
                return self.storyboard_sprite(route)
        if route.path == "/fixture/chapters":
            with self.server.state_lock:
                return self.json({"starts": self.server.opened_files,
                                  "catalogReads": self.server.chapter_reads,
                                  "mediaRevisions": sorted(self.server.media_revisions),
                                  "progress": self.server.chapter_progress})
        if route.path == "/api/v2/catalog/items/movie-fixture" and "file_id" in parse_qs(route.query):
            if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
                return self.json({"code": "profile_required"}, 403)
            if parse_qs(route.query) != {"image_size": ["large"], "file_id": [ALTERNATE]}:
                return self.json({"code": "wrong_file"}, 422)
            with self.server.state_lock:
                self.server.chapter_reads.append(ALTERNATE)
            title = self.profile_title()
            chapters = CHAPTERS[ALTERNATE]
            if self.server.apple_tv:
                chapters = [*chapters, {"title": "Before the stream window", "start_seconds": 70},
                            {"title": "Alternate opening", "start_seconds": OFFSET + 4}]
            return self.json({**title, "versions": [
                {"file_id": ALTERNATE, "resolution": "720p", "chapters": chapters},
                *title["versions"],
            ]})
        return super().do_GET()

    def storyboard_manifest(self, query):
        with self.server.state_lock:
            self.server.manifest_attempts += 1
            file_id = ALTERNATE if self.server.chapter_revision else "fixture-file"
            if (not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family"
                    or query != {"file_id": [file_id]}):
                return self.json({"code": "wrong_file_or_profile"}, 403)
            short = not self.server.filmstrip and not self.server.storyboard_reads
            variant = "short" if short else "fresh"
            expiry = int(time()) + (20 if short else 600)
            self.server.storyboard_reads.append(file_id)
            self.server.storyboard_signatures[(file_id, variant)] = expiry
        sheet_count = len(self.server.storyboard_images[file_id])
        columns = 3 if self.server.filmstrip else 2
        return self.json({"file_id": file_id, "interval_ms": 30_000 if self.server.filmstrip else 100_000,
                          "thumbnail_width": 120, "thumbnail_height": 68, "tile_columns": columns, "tile_rows": 1,
                          "thumbnail_count": columns * sheet_count,
                          "sheets": [{"index": index, "url": f"{SPRITES}{file_id}/hash/{index}.hash.jpg?exp={expiry}&sig={variant}"}
                                     for index in range(sheet_count)],
                          "expires_at": datetime.fromtimestamp(expiry, timezone.utc).isoformat()})

    def storyboard_sprite(self, route):
        query = parse_qs(route.query)
        with self.server.state_lock:
            self.server.sprite_attempts += 1
            file_id = ALTERNATE if self.server.chapter_revision else "fixture-file"
            variant = query.get("sig", [None])[0]
            expiry = self.server.storyboard_signatures.get((file_id, variant))
            sheets = self.server.storyboard_images[file_id]
            index = next((i for i in range(len(sheets)) if route.path == f"{SPRITES}{file_id}/hash/{i}.hash.jpg"), None)
            if (expiry is None or expiry <= time() or index is None
                    or query != {"exp": [str(expiry)], "sig": [variant]}
                    or any(key in self.headers for key in ("Authorization", "Cookie", "X-Profile-Id", "X-Profile-Token"))):
                self.server.rejected_sprites += 1
                return self.json({"code": "invalid_sprite_signature"}, 403)
            label = f"{file_id}/{variant}/{index}" if self.server.filmstrip else f"{file_id}/{variant}"
            self.server.sprite_reads.append(label)
            capture_epoch = self.server.capture_epoch
            captures_ready = not self.server.filmstrip or sum(read.startswith(f"{file_id}/") for read in self.server.sprite_reads) == len(sheets)
        self.response(200, sheets[index], "image/jpeg")
        if self.server.capture_device and captures_ready and not self.server.capture_without_artwork:
            Thread(target=self.capture_storyboard_drag, args=(file_id, capture_epoch), daemon=True).start()

    def capture_storyboard_drag(self, file_id, epoch, initial_delay=0.65):
        frames = []
        with TemporaryDirectory(prefix="moonfin-inline-storyboard-") as directory:
            for index, delay in enumerate((initial_delay, 1.35)):
                sleep(delay)
                frame = Path(directory) / f"held-drag-{index}.png"
                result = subprocess.run(
                    ["xcrun", "simctl", "io", self.server.capture_device, "screenshot", "--type=png", str(frame)],
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False, timeout=4,
                )
                if result.returncode != 0 or not frame.is_file():
                    return
                frames.append(frame.read_bytes())
        with self.server.state_lock:
            if epoch == self.server.capture_epoch and len(self.server.captures) < 8:
                self.server.captures.append((file_id, frames))

    def do_POST(self):
        path = urlsplit(self.path).path
        if path == "/fixture/storyboards/capture-held-drag" and self.server.capture_without_artwork:
            with self.server.state_lock:
                epoch = self.server.capture_epoch
            self.response(202)
            Thread(target=self.capture_storyboard_drag, args=("held-drag", epoch, 2), daemon=True).start()
            return
        paths = ("/api/v2/playback/start", f"/api/v2/playback/{SESSION}/replan", f"/api/v2/playback/{SESSION}/progress")
        if path not in paths:
            return super().do_POST()
        if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
            return self.json({"code": "profile_required"}, 403)
        body = self.body()
        if path.endswith("/progress"):
            position = body.get("position")
            with self.server.state_lock:
                revision = self.server.chapter_revision
                delayed = self.server.capture_device and revision == 0 and 105 <= (position or 0) < 135
                progress = {"revision": revision, "position": position, "paused": body.get("is_paused"),
                            "responsePending": bool(delayed)}
                self.server.chapter_progress.append(progress)
            if delayed:
                sleep(12)
                with self.server.state_lock:
                    progress["responsePending"] = False
            return self.response(204)
        with self.server.state_lock:
            revision = self.server.chapter_revision
            if path.endswith("/start"):
                if body.get("file_id") != "fixture-file" or body.get("protocol_version") != 3:
                    return self.json({"code": "wrong_file"}, 422)
                if self.server.apple_tv:
                    context = body.get("client_playback_context", {})
                    if context.get("form_factor") != "tv" or context.get("device", {}).get("platform") != "tvos":
                        return self.json({"code": "wrong_apple_tv_playback_context"}, 422)
                self.server.opened_files.append(body["file_id"])
                self.server.media_revisions.clear()
                self.server.chapter_reads.clear()
                self.server.chapter_progress.clear()
                self.server.storyboard_reads.clear()
                self.server.sprite_reads.clear()
                self.server.storyboard_signatures.clear()
                self.server.captures.clear()
                self.server.capture_epoch += 1
                self.server.rejected_sprites = 0
                self.server.chapter_revision = 1 if self.server.apple_tv else 0
                return self.send_chapter_plan(self.server.chapter_revision, OFFSET + 4 * self.server.chapter_revision, 201)
            position = body.get("position_seconds", 0)
            if (revision != 0 or body.get("operation") != "quality_change" or not 105 <= position < 135
                    or body.get("failed_plan_id") != "chapter-plan-0" or body.get("plan_attempt_key") != "chapter-key-0"):
                return self.json({"code": "invalid_replan"}, 422)
            self.server.chapter_revision = 1
            return self.send_chapter_plan(1, position, 200)

    def send_chapter_plan(self, revision, position, status):
        file_id = "fixture-file" if revision == 0 else ALTERNATE
        offset = OFFSET + 4 * revision
        self.json({"outcome": "playable", "session_id": SESSION, "playback_plan": {
            "delivery": "server_remux_hls", "plan_id": f"chapter-plan-{revision}",
            "plan_attempt_key": f"chapter-key-{revision}", "requested_media_file_id": "fixture-file",
            "effective_media_file_id": file_id,
            "stream": {"url": f"{ROOT}/{revision}/main.m3u8?st=fixture-{revision}",
                       "container": "mpegts", "protocol": "hls"},
            "timeline": {"player_start_seconds": position - offset, "timeline_offset_seconds": offset},
            **({"source": {"duration_seconds": 180}} if self.server.filmstrip else {}),
        }}, status)


class LocalReanchorFixture(ChapterFixture):
    file_id = "fixture-file"
    subtitle = {"id": "file:fixture-file:subtitle:3", "index": 3}
    audio = {"id": "file:fixture-file:audio:1", "index": 1}
    captions = f"/api/v2/stream/{SESSION}/subtitles/3.vtt"

    def profile_title(self):
        title = super().profile_title()
        versions = [{**version, "chapters": [*version["chapters"], {"title": "Unavailable later window",
                                                                   "start_seconds": 155}]}
                    for version in title["versions"]]
        return {**title, "versions": versions}

    def do_GET(self):
        route = urlsplit(self.path)
        if route.path == "/fixture/local-reanchor":
            with self.server.state_lock:
                return self.json({"starts": self.server.opened_files, "mediaRevisions": sorted(self.server.media_revisions),
                                  "reanchors": self.server.local_reanchors, "progress": self.server.chapter_progress,
                                  "subtitleRevisions": self.server.local_subtitle_reads,
                                  "brokenReads": self.server.local_broken_reads, "stops": self.server.local_stops})
        if route.path == "/api/v2/playback/capabilities" and self.has_profile():
            return self.json({"state": "available", "allowed": True, "protocol_versions": [3],
                              "installation_id": "fixture-install", "features": ["seek_reanchor_v1"]})
        if route.path == self.captions and self.has_profile():
            if parse_qs(route.query) != {"file_id": [self.file_id], "embedded_stream_index": ["10"]}:
                return self.json({"code": "wrong_subtitle"}, 422)
            with self.server.state_lock:
                self.server.local_subtitle_reads.append(self.server.chapter_revision)
            return self.response(200, b"WEBVTT\n\n00:00:00.000 --> 00:02:59.000\nSelected source caption\n", "text/vtt")
        if route.path.startswith(ROOT + "/2/"):
            with self.server.state_lock:
                self.server.local_broken_reads += 1
            return self.json({"code": "missing_replacement_media"}, 404)
        if route.path.startswith(ROOT + "/"):
            query = parse_qs(route.query)
            revision = route.path.removeprefix(ROOT + "/").split("/")[0]
            if self.server.tv_local_reanchor:
                with self.server.state_lock:
                    marker_enabled = self.server.local_hls_markers
                    active_revision = str(self.server.chapter_revision)
                marker = f"local-{revision}" if marker_enabled else None
                if query.pop("silo_transport", None) != ([marker] if marker else None):
                    return self.json({"code": "unscoped_hls"}, 422)
                if marker and revision != active_revision:
                    return self.json({"code": "playback_transport_superseded"}, 404)
                return self.video(route.path, query, transport_marker=marker)
            if route.path.endswith("main.m3u8") and query.pop("silo_transport", None) != [f"local-{revision}"]:
                return self.json({"code": "unscoped_hls"}, 422)
            return self.video(route.path, query)
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        allowed = ("/api/v2/playback/start", f"/api/v2/playback/{SESSION}/replan", f"/api/v2/playback/{SESSION}/progress")
        if path not in allowed:
            return super().do_POST()
        if not self.has_profile() or self.headers.get("X-Profile-Id") != "fixture-family":
            return self.json({"code": "profile_required"}, 403)
        body = self.body()
        with self.server.state_lock:
            current = self.server.chapter_revision
            if path.endswith("/progress"):
                self.server.chapter_progress.append({"revision": current, "position": body.get("position"),
                                                     "paused": body.get("is_paused")})
                return self.response(204)
            if path.endswith("/start"):
                context = body.get("client_playback_context", {})
                features = context.get("deliveries", {}).get("hls", {}).get("features", [])
                marked = features == ["hls_transport_marker_v1"]
                if self.server.tv_local_reanchor:
                    if (context.get("form_factor") != "tv" or context.get("device", {}).get("platform") != "tvos"
                            or (features and not marked)):
                        return self.json({"code": "wrong_apple_tv_playback_context"}, 422)
                    self.server.local_hls_markers = marked
                if body.get("file_id") != self.file_id or (not self.server.tv_local_reanchor and not marked):
                    return self.json({"code": "wrong_file_or_marker"}, 422)
                self.server.opened_files.append(body["file_id"])
                self.server.media_revisions.clear()
                self.server.chapter_progress.clear()
                self.server.local_reanchors.clear()
                self.server.local_subtitle_reads.clear()
                self.server.local_stops.clear()
                self.server.local_broken_reads = 0
                self.server.chapter_revision = 0
                return self.local_plan(0, OFFSET, 0, 201)
            positions = [70, 155]
            sequence = len(self.server.local_reanchors)
            position = body.get("position_seconds")
            if (sequence >= len(positions) or position != positions[sequence]
                    or body.get("operation") != "seek_reanchor"
                    or body.get("failed_plan_id") != f"local-plan-{current}"
                    or body.get("plan_attempt_key") != f"local-key-{current}"
                    or body.get("selected_tracks") != {"audio": self.audio, "subtitle": self.subtitle}):
                return self.json({"code": "wrong_plan_or_tracks"}, 422)
            self.server.local_reanchors.append(position)
            if self.server.tv_local_reanchor and sequence == 1:
                # A rejected replan leaves the current transport and its authorization valid.
                return self.json({"code": "anchor_unavailable"}, 422)
            revision = sequence + 1
            if revision == 1:
                self.server.chapter_revision = 1
            return self.local_plan(revision, position - 2, 2, 200)

    def do_DELETE(self):
        if urlsplit(self.path).path != f"/api/v2/playback/{SESSION}" or not self.has_profile():
            return super().do_DELETE()
        body = self.body()
        if not body.get("stop_id") or not isinstance(body.get("position"), (int, float)):
            return self.json({"code": "wrong_stop"}, 422)
        with self.server.state_lock:
            self.server.local_stops.append(body["position"])
        return self.response(204)

    def local_plan(self, revision, offset, start, status):
        query = f"st=fixture-{revision}"
        if not self.server.tv_local_reanchor or self.server.local_hls_markers:
            query += f"&silo_transport=local-{revision}"
        subtitle = {"track_id": self.subtitle["id"], "combined_index": self.subtitle["index"],
                    "source": "embedded", "codec": "subrip", "label": "Fixture English", "language": "en",
                    "delivery": "sidecar", "url": f"{self.captions}?file_id={self.file_id}&embedded_stream_index=10"}
        return self.json({"outcome": "playable", "session_id": SESSION, "playback_plan": {
            "delivery": "server_remux_hls", "plan_id": f"local-plan-{revision}", "plan_attempt_key": f"local-key-{revision}",
            "effective_media_file_id": self.file_id,
            "selected_tracks": {"audio": self.audio, "subtitle": self.subtitle},
            "subtitle": {"mode": "render", "track_id": self.subtitle["id"], "inventory": [subtitle]},
            "source": {"duration_seconds": 180},
            "stream": {"url": f"{ROOT}/{revision}/main.m3u8?{query}",
                       "container": "mpegts", "protocol": "hls"},
            "timeline": {"player_start_seconds": start, "timeline_offset_seconds": offset, "can_seek_anywhere": False},
        }}, status)


def sheet(*colors):
    row = b"".join(bytes(color) * 120 for color in colors)
    return subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "rawvideo", "-pixel_format", "rgb24",
        "-video_size", f"{120 * len(colors)}x68", "-i", "pipe:0", "-frames:v", "1", "-c:v", "mjpeg", "-f", "image2pipe", "pipe:1",
    ], input=row * 68, stdout=subprocess.PIPE, check=True).stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--storyboards", action="store_true")
    mode.add_argument("--local-reanchor", action="store_true")
    mode.add_argument("--apple-tv", action="store_true")
    mode.add_argument("--tv-local-reanchor", action="store_true")
    parser.add_argument("--filmstrip", action="store_true", help="Use distinct adjacent tiles across two sheets per edition")
    parser.add_argument("--capture-device", help="Simulator to capture during a held inline storyboard drag")
    parser.add_argument("--capture-without-artwork", action="store_true", help="Capture on an explicit test cue without a sprite request")
    parser.add_argument("--media", type=Path)
    arguments = parser.parse_args()
    if arguments.capture_device and not arguments.storyboards:
        parser.error("--capture-device requires --storyboards")
    if arguments.filmstrip and not arguments.storyboards:
        parser.error("--filmstrip requires --storyboards")
    if arguments.capture_without_artwork and (not arguments.capture_device or arguments.filmstrip):
        parser.error("--capture-without-artwork requires --capture-device without --filmstrip")
    with TemporaryDirectory(prefix="silo-chapters-") as directory:
        hls = Path(directory)
        media = arguments.media or HERE.parent / "Resources" / "Demo.mp4"
        source = ["-stream_loop", "-1", "-i", str(media.resolve())]
        if arguments.capture_device and arguments.media is None:
            # Distinct brightness samples expose whether real video frames advance during a drag.
            source = ["-f", "lavfi", "-i", "nullsrc=s=320x180:r=24,geq=lum='40+mod(2*N,135)':cb=108:cr=153"]
        subprocess.run([
            "ffmpeg", "-hide_banner", "-loglevel", "error", *source,
            "-f", "lavfi", "-i", "sine=frequency=600:sample_rate=48000", "-t", "60", "-map", "0:v:0", "-map", "1:a:0",
            "-c:v", "libx264", "-preset", "ultrafast", "-vf", "scale=320:-2", "-force_key_frames", "expr:gte(t,n_forced*4)",
            "-c:a", "aac", "-f", "hls", "-hls_time", "4", "-hls_playlist_type", "vod",
            "-hls_segment_filename", str(hls / "segment%03d.ts"), str(hls / "main.m3u8"),
        ], check=True)
        handler = LocalReanchorFixture if arguments.local_reanchor or arguments.tv_local_reanchor else ChapterFixture
        with ThreadingHTTPServer(("127.0.0.1", arguments.port), handler) as fixture:
            fixture.hls = hls
            fixture.state_lock = Lock()
            fixture.enable_subtitles = False
            fixture.enable_remote_subtitles = False
            fixture.library_navigation = False
            fixture.opened_files = []
            fixture.media_revisions = set()
            fixture.chapter_reads = []
            fixture.chapter_progress = []
            fixture.chapter_revision = 0
            fixture.local_reanchors = []
            fixture.local_subtitle_reads = []
            fixture.local_stops = []
            fixture.local_broken_reads = 0
            fixture.tv_local_reanchor = arguments.tv_local_reanchor
            fixture.local_hls_markers = False
            fixture.apple_tv = arguments.apple_tv or arguments.tv_local_reanchor
            fixture.storyboards = arguments.storyboards
            fixture.filmstrip = arguments.filmstrip
            fixture.storyboard_reads = []
            fixture.sprite_reads = []
            fixture.manifest_attempts = 0
            fixture.sprite_attempts = 0
            fixture.capture_device = arguments.capture_device
            fixture.capture_without_artwork = arguments.capture_without_artwork
            fixture.capture_epoch = 0
            fixture.captures = []
            fixture.storyboard_signatures = {}
            fixture.rejected_sprites = 0
            fixture.storyboard_images = {}
            if arguments.filmstrip:
                fixture.storyboard_images = {
                    "fixture-file": (sheet((180, 100, 20), (130, 80, 20), (245, 235, 10)),
                                     sheet((245, 10, 10), (10, 235, 10), (210, 100, 20))),
                    ALTERNATE: (sheet((80, 10, 160), (20, 90, 130), (10, 235, 235)),
                                sheet((10, 10, 240), (235, 10, 235), (120, 70, 205))),
                }
            elif arguments.storyboards:
                fixture.storyboard_images = {
                    "fixture-file": (sheet((245, 10, 10), (10, 235, 10)),),
                    ALTERNATE: (sheet((10, 10, 240), (10, 10, 240)),),
                }
            variable = "MOONFIN_SILO_CHAPTERS_FIXTURE_URL"
            if arguments.apple_tv:
                variable = "MOONFIN_SILO_TV_CHAPTER_FIXTURE_URL"
            elif arguments.capture_without_artwork:
                variable = "MOONFIN_SILO_STORYBOARD_DISABLED_FIXTURE_URL"
            elif arguments.capture_device and arguments.filmstrip:
                variable = "MOONFIN_SILO_STORYBOARD_STRIP_FIXTURE_URL"
            elif arguments.capture_device:
                variable = "MOONFIN_SILO_INLINE_STORYBOARD_FIXTURE_URL"
            elif arguments.storyboards:
                variable = "MOONFIN_SILO_STORYBOARD_FIXTURE_URL"
            if arguments.local_reanchor:
                variable = "MOONFIN_SILO_LOCAL_REANCHOR_FIXTURE_URL"
            if arguments.tv_local_reanchor:
                variable = "MOONFIN_SILO_TV_REANCHOR_FIXTURE_URL"
            print(f"{variable}=http://127.0.0.1:{fixture.server_port}", flush=True)
            fixture.serve_forever()


if __name__ == "__main__":
    main()
