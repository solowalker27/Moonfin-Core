#!/usr/bin/env python3
"""Check signed offline PGS repair and playback on an exact stock Jellyfin MP4 edition."""

import argparse
import hashlib
import json
import os
from pathlib import Path
from runpy import run_path
import tempfile
from urllib.parse import urlencode
from urllib.request import Request, urlopen

HERE = Path(__file__).resolve().parent
EDITION = run_path(HERE / "run-download-edition-fixture.py")
BITMAP = run_path(HERE / "run-silo-bitmap-subtitle-fixture.py")
SAVED = run_path(HERE / "run-saved-show-seasons-fixture.py")
SEED = "MoonfinNativeTests/LiveJellyfinPlaybackTests/testSeedStockAlternateOriginalForOfflinePGS"
PLAY = "MoonfinNativeUITests/OfflineDownloadEditionUITests/testStockAlternatePGSRepairsAndRendersOfflineAtTheSavedClock"
run = EDITION["run"]


def tracks_for(movie, source_id):
    source = next(source for source in movie["MediaSources"] if source["Id"] == source_id)
    available = [stream for stream in source["MediaStreams"] if stream["Type"] == "Subtitle" and stream.get("IsExternal")]
    bitmap = next(track for track in available if track["Codec"].lower() == "pgssub")
    text = next(track for track in available if track["Codec"].lower() == "subrip")
    return bitmap["Index"], text["Index"]


def verify_files(device, account, item_id, source_id, original, bitmap_id, bitmap, text_id, text):
    container = Path(run("xcrun", "simctl", "get_app_container", device, "org.moonfin.native", "data", capture=True))
    folder = container / "Library/Application Support/MoonfinDownloads"
    records = json.loads((folder / "index.json").read_text())
    matching = [item for item in records if (item.get("accountID"), item.get("itemID"), item.get("mediaSourceID"))
                == (account, item_id, source_id)]
    if len(records) != 1 or len(matching) != 1:
        raise RuntimeError("Expected the exact ordinary viewer's one canonical download and alternate source")
    record = matching[0]
    basename = Path(record["fileName"]).name
    expected_files = {basename: original, f"{basename}.caption-{bitmap_id}.pgssub": bitmap,
                      f"{basename}.caption-{text_id}.js": text}
    if {track["id"] for track in record["offlineCaptions"]} != {bitmap_id, text_id}:
        raise RuntimeError("The repaired records must contain the two exact alternate tracks")
    for name, expected in expected_files.items():
        if hashlib.sha256((folder / name).read_bytes()).digest() != hashlib.sha256(expected).digest():
            raise RuntimeError("Original MP4, repaired PGS or preserved text bytes differed from the stock alternate")
    if not 30_000_000 <= record.get("positionTicks", 0) < 120_000_000 or record.get("bookmarkCompleted"):
        raise RuntimeError("The saved movie must retain its unfinished source-time bookmark after offline playback")
    print("The exact alternate Original, repaired PGS bytes, kept text bytes, and unfinished local bookmark survived playback.", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    parser.add_argument("--xctestrun", required=True, type=Path)
    parser.add_argument("--seed-result", required=True, type=Path)
    parser.add_argument("--result", required=True, type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="moonfin-offline-pgs-stock-") as work:
        root = Path(work)
        media = EDITION["make_media"](root)
        primary, alternate = media["A Primary"], media["Z Alternate"]
        exact = alternate.with_suffix(".eng.sup")
        decoy = primary.with_suffix(".deu.sup")
        BITMAP["write_bitmap"](exact, display_times=(1.5, 7.0, 10.0), clear_time=12)
        BITMAP["write_bitmap"](decoy, display_times=(12.0,), clear_time=16)
        for name in ("config", "cache"):
            (root / name).mkdir()
        container = run("docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
                        "--mount", f"type=bind,source={root / 'config'},target=/config",
                        "--mount", f"type=bind,source={root / 'cache'},target=/cache",
                        "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                        "ghcr.io/jellyfin/jellyfin:12.4", capture=True)
        try:
            address = "http://" + run("docker", "port", container, "8096/tcp", capture=True)
            admin, _, _, _, item, editions = EDITION["initialize"](address)
            selected = EDITION["selection"](admin, item, editions, media)
            configuration = admin.request("/System/Configuration")
            configuration["MinResumeDurationSeconds"] = 0
            admin.request("/System/Configuration", "POST", configuration)
            username = "offline-pgs-viewer"
            viewer, account, password = EDITION["ordinary_downloader"](admin, username)
            item_id, source_id = item["Id"], selected["Id"]
            movie = viewer.request(f"/Users/{account}/Items/{item_id}?Fields=MediaSources")
            bitmap_id, text_id = tracks_for(movie, source_id)
            primary_bitmap, _ = tracks_for(movie, item_id)
            selected_route = f"/Videos/{item_id}/{source_id}/Subtitles/{bitmap_id}/0/Stream.pgssub"
            primary_route = f"/Videos/{item_id}/{item_id}/Subtitles/{primary_bitmap}/0/Stream.pgssub"
            text_route = f"/Videos/{item_id}/{source_id}/Subtitles/{text_id}/Stream.js"
            original = viewer.request(f"/Items/{source_id}/Download?" + urlencode({"MediaSourceId": source_id}))
            bitmap = viewer.request(selected_route)
            if original != alternate.read_bytes() or not bitmap.startswith(b"PG") or bitmap != exact.read_bytes():
                raise RuntimeError("Stock Jellyfin did not serve the exact alternate's playable MP4 and PGS SUP bytes")
            if viewer.request(primary_route) != decoy.read_bytes() or bitmap == decoy.read_bytes():
                raise RuntimeError("The stock primary must have its own distinct PGS bytes")
            response = viewer.request(text_route)
            text = json.dumps(response).encode() if isinstance(response, dict) else response
            if b"Z Alternate caption" not in text:
                raise RuntimeError("The ordinary viewer's preserved text must also come from the exact alternate")
            version = viewer.request("/System/Info/Public")["Version"]
            print(f"Stock Jellyfin {version} serves {len(bitmap)} byte-identical authored PGS bytes from the selected alternate route.", flush=True)
            with SAVED["blocked_details_provider"](address, account, [item_id, source_id]) as (endpoint, key):
                # Save the relay's exact JSON bytes, including any stock formatting.
                request = Request(endpoint + text_route, headers={"Authorization": viewer.authorization})
                with urlopen(request, timeout=10) as response:
                    text = response.read()
                environment = {"MOONFIN_EDITION_URL": endpoint, "MOONFIN_EDITION_USER": username,
                               "MOONFIN_EDITION_PASSWORD": password, "MOONFIN_EDITION_TITLE": movie["Name"],
                               "MOONFIN_EDITION_ITEM": item_id, "MOONFIN_EDITION_PGS_OWNER": account,
                               "MOONFIN_EDITION_PGS_SOURCE": source_id, "MOONFIN_EDITION_PGS_TRACK": str(bitmap_id),
                               "MOONFIN_EDITION_PGS_TEXT": str(text_id), "MOONFIN_EDITION_PGS_GATE": key}
                EDITION["run_hosted_test"](args.device, args.xctestrun.resolve(), args.seed_result.resolve(), environment, SEED)
                runner = os.environ | {"TEST_RUNNER_" + key: value for key, value in environment.items()}
                run("xcodebuild", "test-without-building", "-xctestrun", str(args.xctestrun.resolve()),
                    "-destination", f"id={args.device}", "-parallel-testing-enabled", "NO", f"-only-testing:{PLAY}",
                    "-resultBundlePath", str(args.result.resolve()), environment=runner)
                verify_files(args.device, f"jellyfin|{endpoint}|{account}", item_id, source_id, original, bitmap_id, bitmap, text_id, text)
        finally:
            run("docker", "stop", container, capture=True)


if __name__ == "__main__":
    main()
