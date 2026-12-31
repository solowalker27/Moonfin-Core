#!/usr/bin/env python3
"""Verify exact Apple TV Jellyfin album playback while browsing and reopening Now Playing."""

import argparse
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import subprocess
from threading import Event, Lock, Thread
from urllib.parse import urlsplit
from urllib.request import Request, urlopen

NATIVE = Path(__file__).resolve().parents[1]
ACCESSORY = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-album-accessory.py"))
SUITE = "MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/testAppleTVReturnsToTheSamePlayingAlbumFromNowPlaying"
REPEAT_SUITE = "MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/testAppleTVRepeatsTheExactOrdinaryAlbumOccurrences"
MANUAL_SUITE = "MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/testAppleTVManuallyStepsTheExactOrdinaryAlbumOccurrences"
SHUFFLE_TEST = "MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/testAppleTVShufflesAndRestoresTheExactPlayingJellyfinAlbum"
SHUFFLE_QUEUE_TEST = "MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testAlbumShufflePreservesOccurrencesAndRestoresOriginalOrderWithAppendedTracks"
CHAPTER_TEST = "MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/testAppleTVAlbumTransportStepsExactEmbeddedChaptersBeforeOccurrences"
ENCODED_TEST = "MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/testAppleTVEncodedAlbumAwaitsBothRetirementReceipts"
LYRICS_TEST = "MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/testAppleTVKeepsAlbumLyricsOpenAcrossTheExactNaturalTrackChange"
FAVORITE_TEST = "MoonfinNativeTVUITests/TVJellyfinAlbumBrowsingUITests/testAppleTVFavoritesOnlyTheExactPlayingJellyfinAlbumTrack"
LYRIC_LINES = [
    ("An amber clock counts slowly.", "The empty hall answers with light."),
    ("A paper boat passes the gate.", "The garden path is clear."),
]
START = "/Sessions/Playing"
STOP = START + "/Stopped"
ENCODER = "/Videos/ActiveEncodings"
SEED = "MoonfinNativeTVTests/JellyfinTVNextUpFixtureTests/testSeedAppleTVJellyfinSyncPlayGuest"
VIEWER = "sync-guest"


class BrowsingRelay(ACCESSORY["AlbumRelay"]):
    def exchange(self):
        if urlsplit(self.path).path == "/fixture/refuse-manual-stop":
            if (self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key
                    or self.server.receipt.get("manualStopAttempts") != 1):
                return self.reply(404)
            self.server.refuse_manual_stop.set()
            return self.reply(204)
        if urlsplit(self.path).path == "/fixture/release-repeat-stop":
            if (self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key
                    or not self.server.receipt.get("heldRepeatStop")):
                return self.reply(404)
            self.server.release_repeat_stop.set()
            return self.reply(204)
        return super().exchange()

    do_POST = exchange

    def request_rejection(self, path, query, body):
        rejected = super().request_rejection(path, query, body)
        if rejected is not None:
            return rejected
        if (path == "/Sessions/Playing/Stopped" and self.command == "POST" and self.authorized()
                and self.server.manual_stop_item is not None and not self.server.refuse_manual_stop.is_set()):
            payload = json.loads(body or b"{}")
            if payload.get("ItemId") == self.server.manual_stop_item:
                with self.server.lock:
                    self.server.receipt["manualStopAttempts"] += 1
                refused = self.server.refuse_manual_stop.wait(timeout=20)
                self.record(path, payload, 403 if refused else 504)
                return 403 if refused else 504
        if (path == "/Sessions/Playing/Stopped" and self.command == "POST" and self.authorized()
                and self.server.repeat_stop_item is not None):
            payload = json.loads(body or b"{}")
            if payload.get("ItemId") == self.server.repeat_stop_item:
                with self.server.lock:
                    already_released = self.server.release_repeat_stop.is_set()
                    if not already_released:
                        self.server.receipt["heldRepeatStop"] = True
                        if "heldChapterStopAttempts" in self.server.receipt:
                            self.server.receipt["heldChapterStopAttempts"] += 1
                if not already_released and not self.server.release_repeat_stop.wait(timeout=20):
                    self.record(path, payload, 504)
                    return 504
        return None

    def record(self, path, payload, status):
        with self.server.lock:
            self.server.receipt["events"].append(dict(path=path, status=status, authorized=self.authorized(),
                item=payload.get("ItemId"), session=payload.get("PlaySessionId"), ticks=payload.get("PositionTicks"),
                paused=payload.get("IsPaused"), muted=payload.get("IsMuted"), volume=payload.get("VolumeLevel"),
                method=payload.get("PlayMethod")))


class EncodedAlbumRelay(BrowsingRelay):
    def exchange(self):
        path = urlsplit(self.path).path
        if path.startswith("/fixture/encoder/"):
            phase = path.rsplit("/", 1)[1]
            if (self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key
                    or phase not in {"deny-stop", "hold-alpha", "hold-gamma", "allow", "deny-release"}):
                return self.reply(404)
            with self.server.lock:
                if phase in {"hold-alpha", "hold-gamma"}:
                    self.server.encoder_gate.clear()
                else:
                    self.server.encoder_gate.set()
                self.server.encoder_phase = phase
            return self.reply(204)
        return super().exchange()

    do_GET = do_POST = do_DELETE = exchange

    def report_device(self):
        match = re.search(r'\bDeviceId="([^"]+)"', self.headers.get("Authorization", ""), re.IGNORECASE)
        return match[1] if match else None

    def record(self, path, payload, status):
        super().record(path, payload, status)
        if path == START and status == 204:
            with self.server.lock:
                self.server.encoder_devices[payload["PlaySessionId"]] = self.report_device()

    def encoder_event(self, metadata, status):
        with self.server.lock:
            self.server.receipt["events"].append(dict(metadata, path=ENCODER, status=status))

    def request_rejection(self, path, query, body):
        if self.command == "POST" and path == STOP:
            with self.server.lock:
                deny = self.server.encoder_phase == "deny-stop"
            if deny:
                self.record(path, json.loads(body or b"{}"), 403)
                return 403
        if self.command == "DELETE" and path == ENCODER:
            session = query.get("playsessionid")
            device = query.get("deviceid")
            with self.server.lock:
                phase = self.server.encoder_phase
                stopped = [row for row in self.server.receipt["events"] if row["path"] == STOP
                           and row["session"] == session and row["status"] == 204 and row["authorized"]]
                exact_device = bool(device) and device == self.server.encoder_devices.get(session) == self.report_device()
                item = stopped[0]["item"] if len(stopped) == 1 else None
                attempt = dict(session=session, item=item, exactDevice=exact_device, authorized=self.authorized(), phase=phase)
                self.server.receipt["encoderAttempts"].append(attempt)
            self.encoder_reply = attempt
            if not item or not exact_device or not attempt["authorized"] or phase == "deny-release":
                self.encoder_event(attempt, 403)
                return 403
            if self.server.encoder_hold_items.get(phase) == item and not self.server.encoder_gate.wait(25):
                self.encoder_event(attempt, 504)
                return 504
            return None
        return super().request_rejection(path, query, body)

    def observe_response(self, path, query, body, status):
        if self.command == "DELETE" and path == ENCODER:
            self.encoder_event(self.encoder_reply, status)
        elif self.command == "GET" and path.lower().startswith("/audio/") and path.lower().endswith((".aac", ".ts", ".m4s")):
            if status in {200, 206}:
                with self.server.lock:
                    self.server.receipt["successfulAudioSegments"] += 1
        super().observe_response(path, query, body, status)


class AlbumLyricsRelay(BrowsingRelay):
    def exchange(self):
        if urlsplit(self.path).path == "/fixture/release-lyrics":
            if self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            self.server.release_lyrics.set()
            return self.reply(200, json.dumps(self.server.snapshot()).encode())
        return super().exchange()

    do_POST = exchange

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        path = urlsplit(self.path).path
        if self.command == "GET" and path.startswith("/Audio/") and path.endswith("/Lyrics"):
            item = path.split("/")[2]
            authorized = self.authorized()
            if status == 200 and authorized and item == self.server.lyrics_successor:
                with self.server.lock:
                    self.server.receipt["awaitingSuccessorLyrics"] = True
                if not self.server.release_lyrics.wait(timeout=25):
                    status, body = 503, b""
            with self.server.lock:
                self.server.receipt["lookups"].append(dict(item=item, status=status, authorized=authorized))
        return super().reply(status, body, content_type, headers)


class AlbumTrackFavoriteRelay(BrowsingRelay):
    def exchange(self):
        path = urlsplit(self.path).path
        if path in {"/fixture/favorite-readback", "/fixture/hold-favorite-read", "/fixture/refuse-favorite-read"}:
            method = "GET" if path.endswith("/favorite-readback") else "POST"
            if self.command != method or self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
                return self.reply(404)
            if path.endswith("/favorite-readback"):
                result = self.server.snapshot()
                result["stockFavorites"] = self.server.stock_favorites()
                return self.reply(200, json.dumps(result).encode())
            with self.server.lock:
                if path.endswith("/hold-favorite-read"):
                    if self.server.favorite_hold_phase != "idle":
                        return self.reply(409)
                    self.server.favorite_hold_release.clear()
                    self.server.favorite_hold_phase = "armed"
                else:
                    if self.server.favorite_hold_phase != "held":
                        return self.reply(409)
                    self.server.favorite_hold_phase = "idle"
                    self.server.favorite_hold_release.set()
            return self.reply(200, json.dumps(self.server.snapshot()).encode())
        return super().exchange()

    def request_rejection(self, path, query, body):
        item = self.server.favorite_track
        if self.command == "GET" and path == f"/Users/{self.server.viewer_id}/Items/{item}" and self.authorized():
            with self.server.lock:
                hold = self.server.favorite_hold_phase in {"armed", "held"}
                if hold:
                    self.server.favorite_hold_phase = "held"
                    self.server.receipt["heldFavoriteRead"] = True
            if hold:
                status = 403 if self.server.favorite_hold_release.wait(timeout=22) else 504
                with self.server.lock:
                    self.server.receipt["preflights"].append(dict(item=item, authorized=True, status=status))
                return status
        if self.command in {"POST", "DELETE"} and path.startswith("/UserFavoriteItems/"):
            if path == f"/UserFavoriteItems/{item}" and self.authorized():
                return None
            with self.server.lock:
                self.server.receipt["unexpectedWrites"].append(path)
            return 403
        return super().request_rejection(path, query, body)

    def observe_response(self, path, query, body, status):
        item = self.server.favorite_track
        if path == f"/Users/{self.server.viewer_id}/Items/{item}" and self.command == "GET":
            with self.server.lock:
                self.server.receipt["preflights"].append(dict(item=item, authorized=self.authorized(), status=status))
        if path == f"/UserFavoriteItems/{item}" and self.command in {"POST", "DELETE"}:
            with self.server.lock:
                self.server.receipt["favoriteWrites"].append(dict(item=item, enabled=self.command == "POST",
                                                                authorized=self.authorized(), status=status))
        super().observe_response(path, query, body, status)

    do_GET = do_POST = do_DELETE = exchange


def stock_album_favorites(viewer, user, peer, peer_user, tracks):
    def flags(client, identity):
        return [client.request(f"/Users/{identity}/Items/{track['Id']}")["UserData"]["IsFavorite"] for track in tracks]

    return dict(viewer=flags(viewer, user), peer=flags(peer, peer_user))


def write_album_lyrics(album_folder):
    first, = album_folder.glob("01 - *.m4a")
    second, = album_folder.glob("02 - *.m4a")
    first.with_suffix(".lrc").write_text(f"[00:00.00]{LYRIC_LINES[0][0]}\n[00:18.00]{LYRIC_LINES[0][1]}\n", encoding="utf-8")
    second.with_suffix(".txt").write_text("\n".join(LYRIC_LINES[1]) + "\n", encoding="utf-8")


def verify_stock_album_lyrics(album_fixture, admin, viewer, tracks):
    def available():
        try:
            first = viewer.request(f"/Audio/{tracks[0]['Id']}/Lyrics")["Lyrics"]
            second = viewer.request(f"/Audio/{tracks[1]['Id']}/Lyrics")["Lyrics"]
        except RuntimeError:
            return False
        return ([line["Text"] for line in first] == list(LYRIC_LINES[0])
                and [line.get("Start") for line in first] == [0, 180_000_000]
                and [line["Text"].strip() for line in second if line["Text"].strip()] == list(LYRIC_LINES[1])
                and all(line.get("Start") is None for line in second))

    if not available():
        admin.request("/Library/Refresh", "POST")
        album_fixture["QUEUE"]["wait_for"](available, "Stock did not index the exact timed and untimed album lyric sidecars.", timeout=45)


def exact_stock_tone(viewer, item):
    request = Request(viewer.address + f"/Audio/{item}/stream.m4a?Static=true",
                      headers={"Authorization": viewer.authorization})
    with urlopen(request, timeout=12) as response:
        assert response.status == 200
        media = response.read()
    measure = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-hls-audio.py"))["frequency"]
    tone = measure(media)
    assert abs(tone - 433) <= 2
    return tone


def stock_album_chapters(viewer, viewer_id, track):
    item = viewer.request(f"/Users/{viewer_id}/Items/{track}?Fields=Chapters,MediaSources")
    assert item["Id"] == track and item["Type"] == "Audio"
    source, = item["MediaSources"]
    assert source["Id"] == track and source["Container"] == "m4a"
    assert item["Chapters"] == []
    ancestors = viewer.request(f"/Items/{track}/Ancestors?userId={viewer_id}")
    assert {row["CollectionType"] for row in ancestors if row.get("CollectionType")} == {"music"}
    request = Request(viewer.address + f"/Audio/{track}/stream?Static=true",
                      headers={"Authorization": viewer.authorization})
    with urlopen(request, timeout=12) as response:
        assert response.status == 200
        media = response.read(4 * 1024 * 1024 + 1)
        assert 0 < len(media) <= 4 * 1024 * 1024
    probe = subprocess.run(["ffprobe", "-v", "error", "-show_chapters", "-of", "json", "-i", "pipe:0"],
                           input=media, stdout=subprocess.PIPE, check=True)
    chapters = [{"title": row.get("tags", {}).get("title"), "start": float(row["start_time"])}
                for row in json.loads(probe.stdout)["chapters"]]
    assert chapters == [{"title": "Opening Signal", "start": 0}, {"title": "Middle Signal", "start": 17},
                        {"title": "Final Signal", "start": 39}]
    return chapters


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--result-bundle", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    scenario = parser.add_mutually_exclusive_group()
    scenario.add_argument("--repeat", action="store_true")
    scenario.add_argument("--manual", action="store_true")
    scenario.add_argument("--shuffle", action="store_true")
    scenario.add_argument("--chapters", action="store_true")
    scenario.add_argument("--encoded", action="store_true")
    scenario.add_argument("--lyrics", action="store_true")
    scenario.add_argument("--favorite", action="store_true")
    args = parser.parse_args()

    with ExitStack() as cleanup:
        album_fixture = ACCESSORY["ALBUM"]
        durations = dict(first_track_duration=60, remaining_track_duration=7) if args.repeat else {}
        if args.encoded:
            durations = dict(first_track_duration=75, remaining_track_duration=19)
        resources = {} if args.lyrics or args.favorite or args.shuffle else None
        if args.lyrics:
            durations = dict(first_track_duration=48, remaining_track_duration=100)
        admin, address, viewer, viewer_id, _, peer, _, library, album, tracks = album_fixture["stock"](
            cleanup, VIEWER, chaptered_first_track=args.chapters, encoded_album=args.encoded,
            prepare_media=write_album_lyrics if args.lyrics else None, resources=resources, **durations)
        if args.lyrics:
            verify_stock_album_lyrics(album_fixture, admin, viewer, tracks)
        if args.favorite:
            peer_user = peer.request("/Users/Me")["Id"]
            for client, track in [(viewer, tracks[1]), (peer, tracks[0]), (peer, tracks[2])]:
                assert 200 <= album_fixture["json_post"](client, f"/UserFavoriteItems/{track['Id']}") < 300
            assert stock_album_favorites(viewer, viewer_id, peer, peer_user, tracks) == {
                "viewer": [False, True, False], "peer": [True, False, True],
            }
        tone = exact_stock_tone(viewer, tracks[0]["Id"]) if not args.encoded else None
        token = re.search(r'\bToken="([^"]+)"', viewer.authorization)[1]
        handler = EncodedAlbumRelay if args.encoded else BrowsingRelay
        if args.lyrics:
            handler = AlbumLyricsRelay
        elif args.favorite:
            handler = AlbumTrackFavoriteRelay
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), handler))
        relay.upstream = urlsplit(address)
        relay.viewer_id = viewer_id
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.tokens = {token}
        relay.lock = Lock()
        relay.repeat_stop_item = tracks[0]["Id"] if args.chapters or args.lyrics else tracks[-1]["Id"] if args.repeat else None
        if args.shuffle:
            relay.repeat_stop_item = tracks[1]["Id"]
        relay.release_repeat_stop = Event()
        relay.manual_stop_item = tracks[0]["Id"] if args.manual else None
        relay.refuse_manual_stop = Event()
        relay.receipt = dict(version=admin.request("/System/Info/Public")["Version"], viewer=VIEWER, album=album,
                             albumTitle=album_fixture["ALBUM"], library=library, stockToneHz=tone,
                             tracks=[dict(id=row["Id"], title=row["Name"]) for row in tracks],
                             signedIn=[], events=[], unexpectedWrites=[])
        if args.repeat or args.chapters:
            relay.receipt["heldRepeatStop"] = False
        if args.chapters:
            relay.receipt["stockChapters"] = stock_album_chapters(viewer, viewer_id, tracks[0]["Id"])
            relay.receipt["heldChapterStopAttempts"] = 0
        if args.manual:
            relay.receipt["manualStopAttempts"] = 0
        suite = CHAPTER_TEST if args.chapters else MANUAL_SUITE if args.manual else REPEAT_SUITE if args.repeat else SUITE
        if args.shuffle:
            suite = SHUFFLE_TEST
            resources["relayPort"] = relay.server_port
            print("Owned active Album Shuffle resources: " + json.dumps(resources), flush=True)
            relay.receipt.update(resources=resources, heldRepeatStop=False)
        if args.lyrics:
            suite = LYRICS_TEST
            relay.lyrics_successor = tracks[1]["Id"]
            relay.release_lyrics = Event()
            resources["relayPort"] = relay.server_port
            print("Owned album Lyrics resources: " + json.dumps(resources), flush=True)
            relay.receipt.update(resources=resources, heldRepeatStop=False, awaitingSuccessorLyrics=False, lookups=[])
            for track, lines in zip(relay.receipt["tracks"], [*LYRIC_LINES, ()]):
                track["lines"] = lines
        if args.favorite:
            suite = FAVORITE_TEST
            relay.favorite_track = tracks[0]["Id"]
            relay.favorite_hold_release = Event()
            relay.favorite_hold_phase = "idle"
            relay.stock_favorites = lambda: stock_album_favorites(viewer, viewer_id, peer, peer_user, tracks)
            resources["relayPort"] = relay.server_port
            print("Owned album Favorite resources: " + json.dumps(resources), flush=True)
            relay.receipt.update(resources=resources, heldFavoriteRead=False, preflights=[], favoriteWrites=[])
        if args.encoded:
            suite = ENCODED_TEST
            relay.encoder_phase = "allow"
            relay.encoder_gate = Event()
            relay.encoder_devices = {}
            relay.encoder_hold_items = {"hold-alpha": tracks[0]["Id"], "hold-gamma": tracks[-1]["Id"]}
            relay.receipt.update(encoderAttempts=[], successfulAudioSegments=0)
            cleanup.callback(relay.encoder_gate.set)

        def snapshot():
            with relay.lock:
                return json.loads(json.dumps(relay.receipt))

        relay.snapshot = snapshot
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        cleanup.callback(thread.join)
        cleanup.callback(relay.shutdown)
        if args.lyrics:
            cleanup.callback(relay.release_lyrics.set)
            cleanup.callback(relay.release_repeat_stop.set)
        if args.favorite:
            cleanup.callback(relay.favorite_hold_release.set)
        if args.shuffle:
            cleanup.callback(relay.release_repeat_stop.set)
        relay_url = f"http://127.0.0.1:{relay.server_port}"
        env = dict(os.environ, TEST_RUNNER_MOONFIN_TV_ALBUM_BROWSING_URL=relay_url,
                   TEST_RUNNER_MOONFIN_TV_ALBUM_BROWSING_USER=viewer_id, TEST_RUNNER_MOONFIN_TV_ALBUM_BROWSING_KEY=relay.fixture_key,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_URL=relay_url, TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_USER=viewer_id,
                   TEST_RUNNER_MOONFIN_SYNCPLAY_LEAVE_TOKEN=token)
        tests = (SEED, SHUFFLE_QUEUE_TEST, suite) if args.shuffle else (SEED, suite)
        try:
            status = subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV", "-destination", "id=" + args.device,
                "-derivedDataPath", str(args.derived_data.resolve()), "-resultBundlePath", str(args.result_bundle.resolve()),
                "-parallel-testing-enabled", "NO", "-jobs", "3", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *("-only-testing:" + test for test in tests),
            ], env=env).returncode
        finally:
            args.receipt.write_text(json.dumps(snapshot(), indent=2) + "\n")
        if status == 0:
            summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                         "--path", str(args.result_bundle.resolve())]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(tests), 0, 0)
            assert not relay.receipt["unexpectedWrites"]
        return status


if __name__ == "__main__":
    raise SystemExit(main())
