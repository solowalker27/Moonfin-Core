#!/usr/bin/env python3
"""Verify optional iPhone Aether playback of an exact stock Jellyfin Matroska Original."""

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
SAVED = run_path(HERE / "run-saved-show-seasons-fixture.py")
BITMAP = run_path(HERE / "run-silo-bitmap-subtitle-fixture.py")
SEED = "MoonfinNativeTests/AetherCompatibilityTests/testSeedStockDownloadedMatroskaOriginal"
PLAY = "MoonfinNativeUITests/AetherCompatibilityUITests/testStockDownloadedMatroskaResumesAndSeeksThroughLocalCompatibility"
run = EDITION["run"]


def make_original(root):
    media = EDITION["make_media"](root)
    mp4 = media["Z Alternate"]
    bitmap = root / "authored.sup"
    BITMAP["write_bitmap"](bitmap, display_times=(2.0, 5.0, 10.0), clear_time=15)
    original = mp4.with_suffix(".mkv")
    run("ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(mp4), "-f", "sup", "-i", str(bitmap),
        "-map", "0:v", "-map", "0:a", "-map", "1:s", "-c", "copy", "-metadata:s:s:0", "language=eng",
        "-disposition:s:0", "0", str(original))
    mp4.unlink()
    media["Z Alternate"] = original
    return media


def verify_local(device, account, item, selected, original):
    app = Path(run("xcrun", "simctl", "get_app_container", device, "org.moonfin.native", "data", capture=True))
    folder = app / "Library/Application Support/MoonfinDownloads"
    records = json.loads((folder / "index.json").read_text())
    if len(records) != 1:
        raise RuntimeError("Expected one saved record from the private ordinary viewer")
    record = records[0]
    if (record["accountID"], record["itemID"], record["mediaSourceID"]) != (account, item, selected):
        raise RuntimeError("The saved account, title and selected Matroska source must remain exact")
    local = folder / Path(record["fileName"]).name
    if local.suffix != ".mkv" or hashlib.sha256(local.read_bytes()).digest() != hashlib.sha256(original).digest():
        raise RuntimeError("The local playback route did not preserve the actual stock Matroska Original")
    if not 90_000_000 <= record.get("positionTicks", 0) <= 130_000_000 or record.get("bookmarkCompleted"):
        raise RuntimeError("Close must persist the unfinished local bookmark near the explicit seek")
    print("The exact Matroska Original and selected source were preserved, with the seek written to the owned unfinished bookmark.", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    parser.add_argument("--xctestrun", required=True, type=Path)
    parser.add_argument("--seed-result", required=True, type=Path)
    parser.add_argument("--result", required=True, type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="moonfin-offline-aether-stock-") as work:
        root = Path(work)
        media = make_original(root)
        for name in ("config", "cache"):
            (root / name).mkdir()
        container = run("docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
                        "--mount", f"type=bind,source={root / 'config'},target=/config",
                        "--mount", f"type=bind,source={root / 'cache'},target=/cache",
                        "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                        "ghcr.io/jellyfin/jellyfin:12.4", capture=True)
        try:
            address = "http://" + run("docker", "port", container, "8096/tcp", capture=True)
            admin, _, _, _, title, editions = EDITION["initialize"](address)
            original = EDITION["selection"](admin, title, editions, media)
            configuration = admin.request("/System/Configuration")
            configuration["MinResumeDurationSeconds"] = 0
            admin.request("/System/Configuration", "POST", configuration)
            username = "offline-matroska-viewer"
            viewer, owner, password = EDITION["ordinary_downloader"](admin, username)
            item, source = title["Id"], original["Id"]
            download = Request(address + f"/Items/{source}/Download?" + urlencode({"MediaSourceId": source}),
                               headers={"Authorization": viewer.authorization})
            with urlopen(download, timeout=15) as response:
                filename = response.headers.get_filename()
                authorized = response.read()
            if Path(filename or "").suffix.lower() != ".mkv":
                raise RuntimeError("The stock Jellyfin Original must advertise its Matroska filename")
            if authorized != media["Z Alternate"].read_bytes():
                raise RuntimeError("The ordinary stock viewer did not receive the real alternate Matroska Original")
            movie = viewer.request(f"/Users/{owner}/Items/{item}?Fields=MediaSources")
            selected = next(row for row in movie["MediaSources"] if row["Id"] == source)
            embedded = next(row for row in selected["MediaStreams"] if row["Type"] == "Subtitle" and not row.get("IsExternal")
                            and row["Codec"].lower() == "pgssub")
            sidecar = viewer.request(f"/Videos/{item}/{source}/Subtitles/{embedded['Index']}/0/Stream.pgssub")
            if not sidecar.startswith(b"PG"):
                raise RuntimeError("The selected Matroska embedded track did not extract as genuine SUP bytes")
            version = viewer.request("/System/Info/Public")["Version"]
            print(f"Stock Jellyfin {version} served the exact alternate Matroska Original and extracted {len(sidecar)} embedded SUP bytes.", flush=True)
            with SAVED["blocked_details_provider"](address, owner, [item, source],
                                                   download_filename=filename) as (endpoint, key):
                fixture = {"MOONFIN_LOCAL_AETHER_URL": endpoint, "MOONFIN_LOCAL_AETHER_USER": username,
                           "MOONFIN_LOCAL_AETHER_PASSWORD": password, "MOONFIN_LOCAL_AETHER_OWNER": owner,
                           "MOONFIN_LOCAL_AETHER_ITEM": item, "MOONFIN_LOCAL_AETHER_SOURCE": source,
                           "MOONFIN_LOCAL_AETHER_GATE": key}
                EDITION["run_hosted_test"](args.device, args.xctestrun.resolve(), args.seed_result.resolve(), fixture, SEED)
                environment = os.environ | {"TEST_RUNNER_" + key: value for key, value in fixture.items()}
                run("xcodebuild", "test-without-building", "-xctestrun", str(args.xctestrun.resolve()),
                    "-destination", f"id={args.device}", "-parallel-testing-enabled", "NO", f"-only-testing:{PLAY}",
                    "-resultBundlePath", str(args.result.resolve()), environment=environment)
                verify_local(args.device, f"jellyfin|{endpoint}|{owner}", item, source, authorized)
        finally:
            run("docker", "stop", container, capture=True)


if __name__ == "__main__":
    main()
