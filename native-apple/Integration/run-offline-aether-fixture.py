#!/usr/bin/env python3
"""Verify optional iPhone Aether playback of exact stock Jellyfin MKV and M2TS Originals."""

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
CAPTIONS = "MoonfinNativeUITests/AetherCompatibilityUITests/testStockDownloadedMatroskaEmbeddedPGSAndOffStayLocal"
SEED_M2TS = "MoonfinNativeTests/AetherCompatibilityTests/testSeedStockDownloadedM2TSOriginal"
PLAY_M2TS = "MoonfinNativeUITests/AetherCompatibilityUITests/testStockDownloadedM2TSResumesSeeksAndShowsExactEmbeddedPGSOffline"
run = EDITION["run"]


def make_original(root, *, embedded_pgs=False, m2ts=False):
    media = EDITION["make_media"](root)
    mp4 = media["Z Alternate"]
    bitmap = root / "authored.sup"
    BITMAP["write_bitmap"](bitmap, display_times=(2.0, 5.0, 10.0), clear_time=15)
    if m2ts:
        original = mp4.with_suffix(".m2ts")
        run("ffmpeg", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "color=c=seagreen:s=320x180:r=24:d=18",
            "-f", "lavfi", "-i", "color=c=royalblue:s=28x32:r=24:d=18",
            "-f", "lavfi", "-i", "sine=frequency=863:sample_rate=48000:duration=18",
            "-f", "lavfi", "-i", "sine=frequency=439:sample_rate=48000:duration=18",
            "-f", "sup", "-i", str(bitmap),
            "-filter_complex", "[0:v][1:v]overlay=x='12+mod(t*65,230)':y=44[v]",
            "-map", "[v]", "-map", "2:a", "-map", "3:a", "-map", "4:s",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-g", "24", "-bf", "0",
            "-c:a", "ac3", "-b:a", "192k", "-metadata:s:a:0", "language=jpn", "-metadata:s:a:1", "language=eng",
            "-c:s", "copy", "-metadata:s:s:0", "language=jpn", "-muxpreload", "0", "-muxdelay", "0",
            "-mpegts_m2ts_mode", "1", str(original))
        mp4.unlink()
        media["Z Alternate"] = original
        return media
    original = mp4.with_suffix(".mkv")
    inputs = ["-i", str(mp4), "-f", "sup", "-i", str(bitmap)]
    mapping = ["-map", "0:v", "-map", "0:a", "-map", "1:s", "-metadata:s:s:0", "language=jpn",
               "-metadata:s:s:0", "title=Selected yellow PGS", "-disposition:s:0", "0"]
    if embedded_pgs:
        default = root / "default.sup"
        BITMAP["write_bitmap"](default, display_times=(2.0, 5.0, 10.0), clear_time=15, color=(114, 210, 225))
        inputs += ["-f", "sup", "-i", str(default)]
        mapping += ["-map", "2:s", "-metadata:s:s:1", "language=deu", "-metadata:s:s:1", "title=Default magenta PGS",
                    "-disposition:s:1", "default"]
    run("ffmpeg", "-hide_banner", "-loglevel", "error", *inputs, *mapping, "-c", "copy", str(original))
    mp4.unlink()
    media["Z Alternate"] = original
    return media


def verify_local(device, account, item, selected, original, embedded_bytes, extension):
    app = Path(run("xcrun", "simctl", "get_app_container", device, "org.moonfin.native", "data", capture=True))
    folder = app / "Library/Application Support/MoonfinDownloads"
    records = json.loads((folder / "index.json").read_text())
    if len(records) != 1:
        raise RuntimeError("Expected one saved record from the private ordinary viewer")
    record = records[0]
    if (record["accountID"], record["itemID"], record["mediaSourceID"]) != (account, item, selected):
        raise RuntimeError("The saved account, title and selected Original source must remain exact")
    local = folder / Path(record["fileName"]).name
    if local.suffix != "." + extension or hashlib.sha256(local.read_bytes()).digest() != hashlib.sha256(original).digest():
        raise RuntimeError("The local playback route did not preserve the actual stock Original and filename extension")
    for track_id, extracted in embedded_bytes.items():
        caption = local.with_name(f"{local.name}.caption-{track_id}.pgssub")
        if caption.read_bytes() != extracted:
            raise RuntimeError("The offline bitmap must be byte-identical to the exact embedded stock extraction")
    if embedded_bytes:
        print(f"All {len(embedded_bytes)} repaired local PGS files match the exact embedded Jellyfin extracts byte for byte.", flush=True)
    if not 90_000_000 <= record.get("positionTicks", 0) <= 130_000_000 or record.get("bookmarkCompleted"):
        raise RuntimeError("Close must persist the unfinished local bookmark near the explicit seek")
    print(f"The exact {extension.upper()} Original SHA-256 {hashlib.sha256(original).hexdigest()} and selected source were preserved. "
          f"Close saved the owned unfinished bookmark at {record['positionTicks'] / 10_000_000:.7f}s.", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    parser.add_argument("--xctestrun", required=True, type=Path)
    parser.add_argument("--seed-result", required=True, type=Path)
    parser.add_argument("--result", required=True, type=Path)
    variants = parser.add_mutually_exclusive_group()
    variants.add_argument("--embedded-pgs", action="store_true", help="Verify Matroska default and repaired sidecar switching")
    variants.add_argument("--m2ts", action="store_true", help="Verify the exact Blu-ray M2TS alternate, embedded PGS and local video")
    args = parser.parse_args()
    extension = "m2ts" if args.m2ts else "mkv"
    with tempfile.TemporaryDirectory(prefix="moonfin-offline-aether-stock-") as work:
        root = Path(work)
        media = make_original(root, embedded_pgs=args.embedded_pgs, m2ts=args.m2ts)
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
            if Path(filename or "").suffix.lower() != "." + extension:
                raise RuntimeError("The stock Jellyfin Original must advertise the exact saved file extension")
            if authorized != media["Z Alternate"].read_bytes():
                raise RuntimeError("The ordinary stock viewer did not receive the real alternate Original")
            if args.m2ts and (len(authorized) < 192 * 40 or len(authorized) % 192 != 0
                              or any(authorized[offset + 4] != 0x47 for offset in range(0, 192 * 40, 192))):
                raise RuntimeError("The exact Original must contain Blu-ray 192-byte transport packets.")
            movie = viewer.request(f"/Users/{owner}/Items/{item}?Fields=MediaSources")
            selected = next(row for row in movie["MediaSources"] if row["Id"] == source)
            embedded = next(row for row in selected["MediaStreams"] if row["Type"] == "Subtitle" and not row.get("IsExternal")
                            and row["Codec"].lower() == "pgssub")
            sidecar = viewer.request(f"/Videos/{item}/{source}/Subtitles/{embedded['Index']}/0/Stream.pgssub")
            if not sidecar.startswith(b"PG"):
                raise RuntimeError("The selected embedded track did not extract as genuine SUP bytes")
            version = viewer.request("/System/Info/Public")["Version"]
            print(f"Stock Jellyfin {version} served the exact alternate {extension.upper()} Original and extracted {len(sidecar)} embedded SUP bytes.", flush=True)
            with SAVED["blocked_details_provider"](address, owner, [item, source],
                                                   download_filename=filename) as (endpoint, key):
                fixture = {"MOONFIN_LOCAL_AETHER_URL": endpoint, "MOONFIN_LOCAL_AETHER_USER": username,
                           "MOONFIN_LOCAL_AETHER_PASSWORD": password, "MOONFIN_LOCAL_AETHER_OWNER": owner,
                           "MOONFIN_LOCAL_AETHER_ITEM": item, "MOONFIN_LOCAL_AETHER_SOURCE": source,
                           "MOONFIN_LOCAL_AETHER_GATE": key}
                embedded_bytes = {}
                if args.m2ts:
                    audio = [track.get("Language") for track in selected["MediaStreams"] if track["Type"] == "Audio"]
                    if audio != ["jpn", "eng"]:
                        raise RuntimeError(f"The exact M2TS must expose Japanese and English audio, observed {audio!r}")
                    embedded_bytes = {embedded["Index"]: sidecar}
                    pgs_title = embedded.get("DisplayTitle") or embedded.get("Title") or "Japanese"
                    fixture |= {"MOONFIN_LOCAL_AETHER_M2TS_PGS": str(embedded["Index"]),
                                "MOONFIN_LOCAL_AETHER_M2TS_PGS_TITLE": pgs_title,
                                "MOONFIN_LOCAL_AETHER_M2TS_SHA": hashlib.sha256(authorized).hexdigest()}
                    print("Stock advertised distinct Japanese and English AC-3 in the authorized M2TS Original.", flush=True)
                if args.embedded_pgs:
                    default = next(row for row in selected["MediaStreams"] if row["Type"] == "Subtitle" and row["IsDefault"])
                    if default["Index"] == embedded["Index"] or default["Codec"].lower() != "pgssub":
                        raise RuntimeError("Stock must see a distinct default embedded PGS")
                    default_sup = viewer.request(f"/Videos/{item}/{source}/Subtitles/{default['Index']}/0/Stream.pgssub")
                    if not default_sup.startswith(b"PG") or default_sup == sidecar:
                        raise RuntimeError("The default and explicitly selectable embedded PGS must be distinct")
                    external = next(row for row in selected["MediaStreams"] if row["Type"] == "Subtitle" and row.get("IsExternal"))
                    text = viewer.request(f"/Videos/{item}/{source}/Subtitles/{external['Index']}/Stream.js")
                    if "Z Alternate caption" not in json.dumps(text):
                        raise RuntimeError("The stock repaired text must belong to the selected Matroska")
                    embedded_bytes = {embedded["Index"]: sidecar, default["Index"]: default_sup}
                    fixture |= {"MOONFIN_LOCAL_AETHER_PGS": str(embedded["Index"]),
                                "MOONFIN_LOCAL_AETHER_PGS_DEFAULT": str(default["Index"]),
                                "MOONFIN_LOCAL_AETHER_TEXT": str(external["Index"])}
                    print(f"Stock distinguishes authored default and selected SUP plus the exact saved text rendition.", flush=True)
                EDITION["run_hosted_test"](args.device, args.xctestrun.resolve(), args.seed_result.resolve(), fixture,
                                           SEED_M2TS if args.m2ts else SEED)
                environment = os.environ | {"TEST_RUNNER_" + key: value for key, value in fixture.items()}
                run("xcodebuild", "test-without-building", "-xctestrun", str(args.xctestrun.resolve()),
                    "-destination", f"id={args.device}", "-parallel-testing-enabled", "NO",
                    f"-only-testing:{PLAY_M2TS if args.m2ts else CAPTIONS if args.embedded_pgs else PLAY}",
                    "-resultBundlePath", str(args.result.resolve()), environment=environment)
                verify_local(args.device, f"jellyfin|{endpoint}|{owner}", item, source, authorized, embedded_bytes, extension)
        finally:
            run("docker", "stop", container, capture=True)


if __name__ == "__main__":
    main()
