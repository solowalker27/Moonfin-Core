#!/usr/bin/env python3
"""Verify exact native Series and Season downloads against disposable stock Jellyfin."""

import argparse
from contextlib import ExitStack
from hashlib import sha256
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
from runpy import run_path
import secrets
from struct import unpack_from
import subprocess
import tempfile
from threading import Lock, Thread
from urllib.parse import parse_qs, urlencode, urlsplit, urlunsplit

HERE = Path(__file__).resolve().parent
DOWNLOAD = run_path(str(HERE / "run-download-edition-fixture.py"))
DVR = run_path(str(HERE / "run-live-jellyfin-dvr.py"))
BROWSE = run_path(str(HERE / "run-live-jellyfin-library-browse-search.py"))
WAIT = run_path(str(HERE / "run-live-jellyfin-iphone-syncplay-queue.py"))["wait_for"]
run = DOWNLOAD["run"]
OWNER = "episode-batch-owner"
PEER = "episode-batch-peer"
MAIN = "Pocket Atlas"
NEIGHBOR = "Another Atlas"
CLIPS = (
    (MAIN, 1, 1, "Old Trail", "red", 380),
    (MAIN, 1, 2, "New Trail", "blue", 450),
    (MAIN, 2, 1, "Old Bridge", "purple", 570),
    (MAIN, 2, 2, "Open Bridge", "green", 670),
    (MAIN, 2, 3, "Old Harbor", "yellow", 730),
    (NEIGHBOR, 2, 2, "Other Harbor", "orange", 960),
)
SEED = "MoonfinNativeTests/LiveSmartDownloadsTests/testSeedStockEpisodeBatchViewers"
UI = "MoonfinNativeUITests/DownloadsOverviewUITests/testStockJellyfinDownloadsTheExactSeriesAndSeasonBatch"
PAGE_FIELDS = "MediaSources,MediaStreams"


def make_media(folder):
    files = {}
    for show, season, episode, title, color, frequency in CLIPS:
        directory = folder / "media" / f"{show} (2025)"
        season_folder = directory / f"Season {season:02d}"
        season_folder.mkdir(parents=True, exist_ok=True)
        (directory / "tvshow.nfo").write_text(f"<tvshow><title>{show}</title><year>2025</year></tvshow>")
        stem = season_folder / f"{show} S{season:02d}E{episode:02d}"
        stem.with_suffix(".nfo").write_text(
            f"<episodedetails><title>{title}</title><season>{season}</season><episode>{episode}</episode></episodedetails>"
        )
        asset = stem.with_suffix(".mp4")
        run("ffmpeg", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", f"color={color}:s=960x540:r=24:d=8",
            "-f", "lavfi", "-i", f"sine=frequency={frequency}:sample_rate=48000:duration=8",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-movflags", "+faststart", str(asset))
        files[title] = asset
    return files


def episodes(viewer, owner, series, season=None, start=0, limit=2):
    query = dict(UserId=owner, StartIndex=start, Limit=limit, EnableTotalRecordCount="true",
                 EnableUserData="true", Fields=PAGE_FIELDS)
    if season is not None:
        query["SeasonId"] = season
    return viewer.request(f"/Shows/{series}/Episodes?{urlencode(query)}")


def verify_pages(viewer, owner, series, season, expected):
    position = 0
    items = []
    trace = []
    while position < len(expected):
        page = episodes(viewer, owner, series, season, position)
        rows = page["Items"]
        assert page["TotalRecordCount"] == len(expected) and 0 < len(rows) <= 2, (position, len(rows), page["TotalRecordCount"])
        if page.get("StartIndex") is not None:
            assert page["StartIndex"] == position
        trace.append(dict(start=position, count=len(rows), total=page["TotalRecordCount"]))
        for row in rows:
            assert row["Type"] == "Episode" and row["SeriesId"] == series
            assert season is None or row["SeasonId"] == season
            assert row["LocationType"] == "FileSystem", row["LocationType"]
            assert row["RunTimeTicks"] > 0 and type(row["UserData"]["Played"]) is bool
            source, = row["MediaSources"]
            assert source["Id"] == row["Id"] and source["Container"] == "mp4"
            assert source["Size"] > 0
            assert any(stream["Type"] == "Video" and stream["Width"] == 960 for stream in source["MediaStreams"])
            items.append(row["Id"])
        position += len(rows)
    assert len(set(items)) == len(items) and items == expected, (items, expected)
    return trace


def prepare(cleanup):
    template = tempfile.TemporaryDirectory(prefix="moonfin-stock-episode-batch-")
    root = Path(cleanup.enter_context(template))
    files = make_media(root)
    for folder in ("config", "cache"):
        (root / folder).mkdir()
    container = run("docker", "run", "--detach", "--rm", "--label", "org.moonfin.fixture=iphone-episode-batch",
                    "--publish", "127.0.0.1::8096",
                    "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                    "--mount", f"type=bind,source={root / 'config'},target=/config",
                    "--mount", f"type=bind,source={root / 'cache'},target=/cache",
                    "ghcr.io/jellyfin/jellyfin:12.4", capture=True)
    cleanup.callback(run, "docker", "stop", container, capture=True)
    if ledger := os.environ.get("MOONFIN_TEST_STOCK_RESOURCES"):
        with Path(ledger).open("a") as output:
            output.write(json.dumps(dict(container=container, root=str(root))) + "\n")
    address = "http://" + run("docker", "port", container, "8096/tcp", capture=True)
    admin = DOWNLOAD["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    admin.add_library("Episode Batch Fixtures", "tvshows", "/media")
    owner, owner_id, owner_password = DOWNLOAD["ordinary_downloader"](admin, OWNER)
    peer, peer_id, peer_password = DOWNLOAD["ordinary_downloader"](admin, PEER)
    admin.request("/Library/Refresh", "POST")

    def catalogue():
        result = owner.request(f"/Users/{owner_id}/Items?Recursive=true&IncludeItemTypes=Series")["Items"]
        shows = {item["Name"]: item["Id"] for item in result if item["Name"] in {MAIN, NEIGHBOR}}
        if len(shows) != 2:
            return None
        rows = {}
        for name, identity in shows.items():
            show_episodes = episodes(owner, owner_id, identity, limit=len(CLIPS))["Items"]
            rows.update({row["Name"]: row for row in show_episodes})
        if len(rows) == len(CLIPS) and set(rows) == set(files):
            return shows, rows
        return None

    shows, indexed = WAIT(catalogue, "Stock Jellyfin did not index the two complete fixture series.", timeout=50)
    main = shows[MAIN]
    expected = [indexed[title]["Id"] for show, _, _, title, _, _ in CLIPS if show == MAIN]
    selected_season = indexed["Open Bridge"]["SeasonId"]
    season_ids = [indexed[title]["Id"] for show, season, _, title, _, _ in CLIPS if show == MAIN and season == 2]
    converted = indexed["Open Bridge"]["Id"]
    for name in ("Old Trail", "Old Bridge", "Old Harbor"):
        owner.request("/UserPlayedItems/" + indexed[name]["Id"], "POST")
    peer.request("/UserPlayedItems/" + converted, "POST")
    owner_policy = owner.request("/Users/Me")
    peer_policy = peer.request("/Users/Me")
    assert owner_policy["Id"] == owner_id and peer_policy["Id"] == peer_id
    assert all(not user["Policy"]["IsAdministrator"] and user["Policy"]["EnableContentDownloading"]
               for user in (owner_policy, peer_policy))
    season_row = owner.request(f"/Users/{owner_id}/Items/{selected_season}")
    assert season_row["Type"] == "Season" and season_row["Id"] == selected_season and season_row["SeriesId"] == main
    traces = dict(series=verify_pages(owner, owner_id, main, None, expected),
                  season=verify_pages(owner, owner_id, main, selected_season, season_ids))
    source_files = {row["Id"]: files[title] for title, row in indexed.items()}
    digests = {item: sha256(asset.read_bytes()).hexdigest() for item, asset in source_files.items()}
    for item, digest in digests.items():
        content = owner.request(f"/Items/{item}/Download?MediaSourceId={item}")
        assert sha256(content).hexdigest() == digest
    original_query = dict(Static="false", MediaSourceId=converted, VideoCodec="h264", AudioCodec="aac", Container="mp4",
                          VideoBitRate=800000, AudioBitRate=96000, AudioChannels=2, MaxWidth=640,
                          PlaySessionId=secrets.token_hex(16), DeviceId="episode-batch-stock-probe")
    converted_file = root / "conversion-probe.mp4"
    converted_file.write_bytes(owner.request(f"/Videos/{converted}/stream.mp4?{urlencode(original_query)}"))
    validate_conversion(converted_file, source_files[converted])
    contract = dict(version=admin.request("/System/Info/Public")["Version"], series=main, title=MAIN,
                    season=selected_season, all=expected, seasonItems=season_ids, mobile=converted,
                    unwatched=[indexed[n]["Id"] for n in ("New Trail", "Open Bridge")], excluded=indexed["Other Harbor"]["Id"],
                    traces=traces, sourceDigests=digests)
    initial_watched = watch_map(owner, owner_id, peer, peer_id, source_files)
    assert initial_watched["owner"][converted] is False and initial_watched["peer"][converted] is True
    assert {item for item in expected if not initial_watched["owner"][item]} == set(contract["unwatched"])
    return address, (owner, owner_id, owner_password), (peer, peer_id, peer_password), contract, source_files, initial_watched


def watch_map(owner, owner_id, peer, peer_id, files):
    return {role: {item: viewer.request(f"/Users/{identifier}/Items/{item}?EnableUserData=true")["UserData"]["Played"]
                   for item in files}
            for role, (viewer, identifier) in {"owner": (owner, owner_id), "peer": (peer, peer_id)}.items()}


def audio_frequency(asset):
    command = ["ffmpeg", "-v", "error", "-ss", "1", "-i", str(asset), "-t", "0.35",
               "-map", "0:a:0", "-ac", "1", "-ar", "48000", "-f", "s16le", "-"]
    data = subprocess.check_output(command)
    samples = [unpack_from("<h", data, offset)[0] for offset in range(0, len(data), 2)]
    return sum(a < 0 <= b for a, b in zip(samples, samples[1:])) * 48000 / len(samples)


def validate_conversion(asset, original):
    details = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-show_streams", "-of", "json", str(asset)]))
    video, = [track for track in details["streams"] if track["codec_type"] == "video"]
    audio, = [track for track in details["streams"] if track["codec_type"] == "audio"]
    assert (video["codec_name"], video["width"], video["height"], audio["codec_name"]) == ("h264", 640, 360, "aac")
    actual = audio_frequency(asset)
    assert abs(actual - audio_frequency(original)) <= 5
    return dict(width=video["width"], height=video["height"], audioHz=round(actual, 2))


class Relay(BROWSE["LibraryRelay"]):
    def end_headers(self):
        if urlsplit(self.path).path.endswith("/Download"):
            self.send_header("Content-Disposition", 'attachment; filename="canonical-episode.mp4"')
        super().end_headers()

    def authorized(self):
        value = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return value is not None and value[1] in self.server.tokens

    def exchange(self):
        path = urlsplit(self.path)
        relay = self.server
        if path.path in {"/fixture/episode-batch", "/fixture/episode-batch/deny", "/fixture/episode-batch/allow"}:
            if self.headers.get("X-Moonfin-Fixture-Key") != relay.fixture_key:
                return self.reply(404)
            if path.path != "/fixture/episode-batch":
                if self.command != "POST":
                    return self.reply(404)
                relay.deny = path.path.endswith("/deny")
            elif self.command != "GET":
                return self.reply(404)
            with relay.lock:
                return self.reply(200, json.dumps(relay.receipt | {"saved": self.saved_records()}).encode())

        query = parse_qs(path.query, keep_blank_values=True)
        fields = query.get("Fields", [""])[0].split(",")
        if self.command == "GET" and path.path.endswith("/Episodes") and "MediaSources" in fields and "StartIndex" in query:
            query["Limit"] = [str(min(int(query.get("Limit", ["2"])[0]), 2))]
            self.path = urlunsplit(("", "", path.path, urlencode(query, doseq=True), ""))
        return super().exchange()

    def saved_records(self):
        try:
            folder = DOWNLOAD["local_download_folder"](self.server.device)
        except subprocess.CalledProcessError:
            return []
        index = folder / "index.json"
        if not index.exists():
            return []
        records = json.loads(index.read_text())
        owner = self.server.owner_account
        return [dict(item=row.get("itemID"), source=row.get("mediaSourceID"), quality=row.get("quality") or "original") for row in records
                if row.get("accountID") == owner and row.get("itemID") in self.server.files]

    def request_rejection(self, path, query, body):
        if self.server.deny and self.command == "GET" and path == "/Users/Me" and self.authorized():
            with self.server.lock:
                self.server.receipt["deniedPolicyReads"] += 1
            return 403
        return None

    def catalog_rejection(self, path, query):
        return None

    def observe_response(self, path, query, body, status):
        parts = path.strip("/").split("/")
        relay = self.server
        with relay.lock:
            if len(parts) == 3 and parts[0] in {"Items", "Videos"} and parts[2] in {"Download", "stream.mp4"}:
                relay.receipt["transfers"].append(dict(item=parts[1], source=query.get("mediasourceid"), route=parts[2],
                    status=status, authorized=self.authorized(), width=query.get("maxwidth")))
            elif path.startswith("/Shows/") and path.endswith("/Episodes") and "startindex" in query:
                relay.receipt["pages"].append(dict(series=parts[1], start=int(query["startindex"]),
                    season=query.get("seasonid"), status=status, authorized=self.authorized(), owner=query.get("userid") == relay.viewer_id))
            elif path.startswith(("/Sessions/Playing", "/UserPlayedItems")) or path.endswith("/PlaybackInfo"):
                relay.receipt["unrelatedRequests"].append(dict(path=path, method=self.command))

    do_GET = do_POST = do_HEAD = exchange


def verify_files(device, endpoint, owner_id, contract, source_files):
    folder = DOWNLOAD["local_download_folder"](device)
    records = json.loads((folder / "index.json").read_text())
    own = f"jellyfin|{endpoint}|{owner_id}"
    assert all(row.get("accountID") == own for row in records)
    assert {row["itemID"] for row in records} == set(contract["all"]) and len(records) == len(contract["all"])
    verified = []
    for row in records:
        identity = row["itemID"]
        assert row["mediaSourceID"] == identity
        local = folder / row["fileName"]
        quality = row.get("quality") or "original"
        if identity == contract["mobile"]:
            assert quality == "mobile360p"
            result = validate_conversion(local, source_files[identity])
        else:
            assert quality == "original"
            assert sha256(local.read_bytes()).hexdigest() == contract["sourceDigests"][identity]
            result = dict(digest=contract["sourceDigests"][identity])
        verified.append(dict(item=identity, source=row["mediaSourceID"], quality=quality, **result))
    return verified


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--probe", action="store_true")
    parser.add_argument("--device")
    parser.add_argument("--xctestrun", type=Path)
    parser.add_argument("--result", type=Path)
    parser.add_argument("--seed-result", type=Path)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    if not args.probe and not all((args.device, args.xctestrun, args.result, args.seed_result)):
        parser.error("A signed workflow requires --device, --xctestrun, --result and --seed-result.")
    with ExitStack() as cleanup:
        upstream, owner, peer, contract, files, watched = prepare(cleanup)
        receipt = dict(contract=contract, watched=watched, pages=[], transfers=[], deniedPolicyReads=0,
                       unrelatedRequests=[], verified=[])
        if args.probe:
            args.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
            return
        relay = cleanup.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), Relay))
        endpoint = f"http://127.0.0.1:{relay.server_port}"
        relay.upstream, relay.viewer_id = urlsplit(upstream), owner[1]
        relay.fixture_key, relay.tokens, relay.lock, relay.deny = secrets.token_urlsafe(24), set(), Lock(), False
        relay.device, relay.owner_account, relay.files = args.device, f"jellyfin|{endpoint}|{owner[1]}", files
        relay.receipt = receipt
        worker = Thread(target=relay.serve_forever, daemon=True)
        worker.start()
        cleanup.callback(worker.join)
        cleanup.callback(relay.shutdown)
        values = dict(URL=endpoint, OWNER=owner[1], OWNER_NAME=OWNER, OWNER_PASSWORD=owner[2],
                      PEER=peer[1], PEER_NAME=PEER, PEER_PASSWORD=peer[2])
        seeded = {f"MOONFIN_EPISODE_BATCH_{name}": value for name, value in values.items()}
        try:
            plan = args.xctestrun.resolve()
            DOWNLOAD["run_hosted_test"](args.device, plan, args.seed_result.resolve(), seeded, SEED)
            env = os.environ | dict(TEST_RUNNER_MOONFIN_EPISODE_BATCH_URL=endpoint,
                                    TEST_RUNNER_MOONFIN_EPISODE_BATCH_OWNER_NAME=OWNER,
                                    TEST_RUNNER_MOONFIN_EPISODE_BATCH_KEY=relay.fixture_key)
            run("xcodebuild", "test-without-building", "-xctestrun", str(plan), "-destination", f"id={args.device}",
                "-parallel-testing-enabled", "NO", f"-only-testing:{UI}",
                "-resultBundlePath", str(args.result.resolve()), environment=env)
            receipt["verified"] = verify_files(args.device, endpoint, owner[1], contract, files)
            assert watch_map(*owner[:2], *peer[:2], files) == watched
            assert not receipt["unrelatedRequests"]
            assert receipt["deniedPolicyReads"] > 0
        finally:
            args.receipt.write_text(json.dumps(receipt, indent=2) + "\n")


if __name__ == "__main__":
    main()
