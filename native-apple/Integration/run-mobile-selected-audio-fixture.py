#!/usr/bin/env python3
"""Verify an explicitly selected Jellyfin soundtrack on a saved iPhone Mobile MP4."""

import argparse
from contextlib import ExitStack
from hashlib import sha256
from http.client import HTTPConnection
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
from runpy import run_path
import secrets
import subprocess
import tempfile
from threading import Lock, Thread
from urllib.parse import parse_qs, urlencode, urlsplit

HERE = Path(__file__).resolve().parent
DOWNLOAD = run_path(str(HERE / "run-download-edition-fixture.py"))
DVR = run_path(str(HERE / "run-live-jellyfin-dvr.py"))
BROWSE = run_path(str(HERE / "run-live-jellyfin-library-browse-search.py"))
AUDIO = run_path(str(HERE / "run-series-season-download-fixture.py"))
WAIT = run_path(str(HERE / "run-live-jellyfin-iphone-syncplay-queue.py"))["wait_for"]
run = DOWNLOAD["run"]
USER = "mobile-selected-audio-viewer"
TITLES = ("Cedar Soundtrack", "Harbor Soundtrack")
SEED = "MoonfinNativeTests/LiveSmartDownloadsTests/testSeedStockMobileAudioViewer"
UI = "MoonfinNativeUITests/OfflineDownloadEditionUITests/testStockMobileDownloadKeepsExplicitAudioThroughExactRetry"


def make_media(root):
    media = {}
    for title in TITLES:
        folder = root / "media" / f"{title} (2025)"
        folder.mkdir(parents=True)
        (folder / "movie.nfo").write_text(f"<movie><title>{title}</title><year>2025</year></movie>")
        target = folder / f"{title} (2025).mp4"
        run("ffmpeg", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "color=lime:s=960x540:r=24:d=6",
            "-f", "lavfi", "-i", "color=blue:s=960x540:r=24:d=6",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=12",
            "-f", "lavfi", "-i", "sine=frequency=880:sample_rate=48000:duration=12",
            "-filter_complex", "[0:v][1:v]concat=n=2:v=1:a=0[video]",
            "-map", "[video]", "-map", "2:a", "-map", "3:a", "-c:v", "libx264", "-preset", "ultrafast",
            "-pix_fmt", "yuv420p", "-c:a", "aac", "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=jpn",
            "-disposition:a:0", "default", "-disposition:a:1", "0", "-movflags", "+faststart", str(target))
        media[title] = target
    return media


def pixel(file, at):
    return subprocess.check_output(["ffmpeg", "-v", "error", "-ss", str(at), "-i", str(file), "-frames:v", "1",
                                    "-vf", "scale=1:1:flags=area,format=rgb24", "-f", "rawvideo", "-"])


def converted_metadata(file, requested_hz):
    data = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-show_streams", "-of", "json", str(file)]))
    video, = [row for row in data["streams"] if row["codec_type"] == "video"]
    audio, = [row for row in data["streams"] if row["codec_type"] == "audio"]
    assert (video["width"], video["height"], video["codec_name"], audio["codec_name"]) == (640, 360, "h264", "aac")
    assert float(video["start_time"]) == 0.0 and abs(float(video["duration"]) - 12) <= 0.1
    before, after = pixel(file, 5.5), pixel(file, 6.5)
    assert len(before) == len(after) == 3
    assert before[1] > 160 and before[2] < 50 and after[2] > 160 and after[1] < 50
    actual = AUDIO["audio_frequency"](file)
    assert abs(actual - requested_hz) <= 5, (actual, requested_hz)
    return dict(width=video["width"], height=video["height"], video=video["codec_name"], audio=audio["codec_name"],
                start=float(video["start_time"]), duration=float(video["duration"]), transition=[5.5, 6.5],
                frequency=round(actual, 2), digest=sha256(file.read_bytes()).hexdigest())


def prepare(cleanup):
    root = Path(cleanup.enter_context(tempfile.TemporaryDirectory(prefix="moonfin-stock-mobile-selected-audio-")))
    sources = make_media(root)
    for name in ("config", "cache"):
        (root / name).mkdir()
    container = run("docker", "run", "--detach", "--rm", "--label", "org.moonfin.fixture=iphone-mobile-selected-audio",
                    "--publish", "127.0.0.1::8096", "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                    "--mount", f"type=bind,source={root / 'config'},target=/config",
                    "--mount", f"type=bind,source={root / 'cache'},target=/cache", "ghcr.io/jellyfin/jellyfin:12.4", capture=True)
    cleanup.callback(run, "docker", "stop", container, capture=True)
    if ledger := os.environ.get("MOONFIN_TEST_STOCK_RESOURCES"):
        with Path(ledger).open("a") as stream:
            stream.write(json.dumps(dict(container=container, root=str(root))) + "\n")
    endpoint = "http://" + run("docker", "port", container, "8096/tcp", capture=True)
    admin = DOWNLOAD["Jellyfin"](endpoint)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    admin.add_library("Mobile Audio Fixtures", "movies", "/media")
    viewer, owner, password = DOWNLOAD["ordinary_downloader"](admin, USER)
    admin.request("/Library/Refresh", "POST")
    query = urlencode(dict(Recursive="true", IncludeItemTypes="Movie", Fields="MediaSources"))

    def catalogue():
        rows = {row["Name"]: row["Id"] for row in viewer.request(f"/Users/{owner}/Items?{query}")["Items"]
                if row["Name"] in TITLES}
        return rows if set(rows) == set(TITLES) else None

    rows = WAIT(catalogue, "Stock did not index both exact audio-variant Movies.", timeout=50)
    assets = []
    for title in TITLES:
        item = rows[title]
        detail = viewer.request(f"/Users/{owner}/Items/{item}?Fields=MediaSources,MediaStreams")
        source, = detail["MediaSources"]
        assert detail["Type"] == "Movie" and source["Id"] == item and source["Container"] == "mp4"
        audio = {track["Language"]: track for track in source["MediaStreams"] if track["Type"] == "Audio"}
        assert set(audio) == {"eng", "jpn"}
        assert all(track["Codec"] == "aac" and track["Profile"] == "LC" and track["Channels"] == 1 and not track["IsExternal"]
                   for track in audio.values())
        assert audio["eng"]["IsDefault"] and not audio["jpn"]["IsDefault"]
        existing = viewer.request(f"/Items/{item}/Download?MediaSourceId={source['Id']}")
        assert existing == sources[title].read_bytes()
        assets.append(dict(item=item, title=title, source=source["Id"], runtime=detail["RunTimeTicks"],
                           english=audio["eng"]["Index"], japanese=audio["jpn"]["Index"], originalDigest=sha256(existing).hexdigest()))
    chosen = assets[0]
    comparisons = {}
    for mode, index, frequency in (("automatic", None, 440), ("selected", chosen["japanese"], 880)):
        stream = dict(MediaSourceId=chosen["source"], Static="false", VideoCodec="h264", AudioCodec="aac", Container="mp4",
                      VideoBitRate=500000, AudioBitRate=64000, MaxWidth=640, AudioChannels=2, DeviceId="mobile-audio-contract",
                      PlaySessionId=secrets.token_hex(16))
        if index is not None:
            stream["AudioStreamIndex"] = index
        output = root / f"{mode}.mp4"
        output.write_bytes(viewer.request(f"/Videos/{chosen['item']}/stream.mp4?{urlencode(stream)}"))
        comparisons[mode] = converted_metadata(output, frequency) | {"audioIndex": index}
    return endpoint, owner, password, dict(version=admin.request("/System/Info/Public")["Version"], assets=assets,
                                           probe=comparisons)


class Relay(BROWSE["LibraryRelay"]):
    def authorized(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return token is not None and token[1] in self.server.tokens

    def exchange(self):
        relay = self.server
        route = urlsplit(self.path)
        if route.path in {"/fixture/mobile-audio", "/fixture/mobile-audio/stale", "/fixture/mobile-audio/fail", "/fixture/mobile-audio/allow"}:
            if self.headers.get("X-Moonfin-Fixture-Key") != relay.fixture_key:
                return self.reply(404)
            is_state = route.path == "/fixture/mobile-audio"
            if self.command != ("GET" if is_state else "POST"):
                return self.reply(404)
            with relay.lock:
                if not is_state:
                    relay.mode = route.path.rsplit("/", 1)[-1]
                return self.reply(200, json.dumps(relay.receipt | {"saved": self.saved_records()}).encode())
        target = relay.chosen
        if (relay.mode == "stale" and self.command == "GET" and self.authorized()
                and route.path == f"/Users/{relay.viewer_id}/Items/{target['item']}"
                and "MediaSources" in parse_qs(route.query).get("Fields", [""])[0].split(",")):
            connection = HTTPConnection(relay.upstream.hostname, relay.upstream.port, timeout=10)
            try:
                connection.request("GET", self.path, headers={"Authorization": self.headers["Authorization"]})
                response = connection.getresponse()
                body = response.read()
                if response.status != 200:
                    return self.reply(response.status, body)
                row = json.loads(body)
                source, = row["MediaSources"]
                assert source["Id"] == target["source"]
                for tracks in [source["MediaStreams"], row.get("MediaStreams") or []]:
                    for track in tracks:
                        if track["Index"] == target["japanese"]:
                            track.update(Language="kor", Title="Changed soundtrack identity")
                with relay.lock:
                    relay.receipt["changedDescriptors"].append(dict(item=target["item"], source=target["source"], index=target["japanese"]))
                return self.reply(200, json.dumps(row).encode())
            finally:
                connection.close()
        return super().exchange()

    def saved_records(self):
        try:
            folder = DOWNLOAD["local_download_folder"](self.server.device)
        except subprocess.CalledProcessError:
            return []
        index = folder / "index.json"
        if not index.exists():
            return []
        return [dict(item=record.get("itemID"), source=record.get("mediaSourceID"), quality=record.get("quality"))
                for record in json.loads(index.read_text()) if record.get("accountID") == self.server.owner_account]

    def catalog_rejection(self, path, query):
        return None

    def request_rejection(self, path, query, body):
        relay = self.server
        with relay.lock:
            if relay.mode == "fail" and self.command == "GET" and path == f"/Videos/{relay.chosen['item']}/stream.mp4":
                self.transfer(path, query, 403)
                return 403
        return None

    def transfer(self, path, query, status):
        self.server.receipt["transfers"].append(dict(item=path.split("/")[2], source=query.get("mediasourceid"),
            audio=query.get("audiostreamindex"), width=query.get("maxwidth"), status=status, authorized=self.authorized()))

    def observe_response(self, path, query, body, status):
        with self.server.lock:
            if path.endswith("/stream.mp4") and self.command == "GET":
                self.transfer(path, query, status)
            elif path.startswith(("/Sessions/Playing", "/UserPlayedItems")) or path.endswith(("/PlaybackInfo", "/Download")):
                self.server.receipt["unrelated"].append(dict(path=path, method=self.command))

    do_GET = do_POST = do_HEAD = exchange


def validate_files(device, endpoint, owner, assets):
    folder = DOWNLOAD["local_download_folder"](device)
    records = json.loads((folder / "index.json").read_text())
    account = f"jellyfin|{endpoint}|{owner}"
    assert len(records) == len(assets) and all(row["accountID"] == account for row in records)
    verified = []
    for asset, frequency in zip(assets, (880, 440)):
        record, = [row for row in records if row["itemID"] == asset["item"]]
        source = record.get("mediaSourceID")
        assert (source == asset["source"] if frequency == 880 else source in (None, asset["source"]))
        assert record["quality"] == "mobile360p"
        verified.append(dict(item=asset["item"], source=source, canonicalSource=asset["source"],
                             **converted_metadata(folder / record["fileName"], frequency)))
    return verified


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--probe", action="store_true")
    parser.add_argument("--device")
    parser.add_argument("--xctestrun", type=Path)
    parser.add_argument("--result", type=Path)
    parser.add_argument("--seed-result", type=Path)
    parser.add_argument("--receipt", required=True, type=Path)
    args = parser.parse_args()
    if not args.probe and not all((args.device, args.xctestrun, args.result, args.seed_result)):
        parser.error("A signed case requires the dedicated device, test plan, and both result bundles.")
    with ExitStack() as cleanup:
        address, owner, password, contract = prepare(cleanup)
        receipt = dict(contract=contract, transfers=[], changedDescriptors=[], unrelated=[], verified=[])
        if args.probe:
            args.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
            return
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), Relay))
        endpoint = f"http://127.0.0.1:{relay.server_port}"
        relay.upstream, relay.viewer_id = urlsplit(address), owner
        relay.tokens, relay.fixture_key, relay.lock = set(), secrets.token_urlsafe(24), Lock()
        relay.device, relay.owner_account = args.device, f"jellyfin|{endpoint}|{owner}"
        relay.receipt, relay.mode, relay.chosen = receipt, "allow", contract["assets"][0]
        worker = Thread(target=relay.serve_forever, daemon=True)
        worker.start()
        cleanup.callback(worker.join)
        cleanup.callback(relay.shutdown)
        try:
            plan = args.xctestrun.resolve()
            values = dict(MOONFIN_MOBILE_AUDIO_URL=endpoint, MOONFIN_MOBILE_AUDIO_OWNER=owner,
                          MOONFIN_MOBILE_AUDIO_USER=USER, MOONFIN_MOBILE_AUDIO_PASSWORD=password)
            DOWNLOAD["run_hosted_test"](args.device, plan, args.seed_result.resolve(), values, SEED)
            env = os.environ | dict(TEST_RUNNER_MOONFIN_MOBILE_AUDIO_URL=endpoint, TEST_RUNNER_MOONFIN_MOBILE_AUDIO_USER=USER,
                                    TEST_RUNNER_MOONFIN_MOBILE_AUDIO_KEY=relay.fixture_key)
            run("xcodebuild", "test-without-building", "-xctestrun", str(plan), "-destination", f"id={args.device}",
                "-parallel-testing-enabled", "NO", f"-only-testing:{UI}",
                "-resultBundlePath", str(args.result.resolve()), environment=env)
            receipt["verified"] = validate_files(args.device, endpoint, owner, contract["assets"])
            assert not receipt["unrelated"]
        finally:
            args.receipt.write_text(json.dumps(receipt, indent=2) + "\n")


if __name__ == "__main__":
    main()
