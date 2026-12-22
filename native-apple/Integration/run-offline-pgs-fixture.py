#!/usr/bin/env python3
"""Check signed offline PGS repair and playback on an exact stock Jellyfin MP4 edition."""

import argparse
import hashlib
import json
import os
from pathlib import Path
from runpy import run_path
import tempfile
from struct import pack
from urllib.parse import urlencode
from urllib.request import Request, urlopen

HERE = Path(__file__).resolve().parent
EDITION = run_path(HERE / "run-download-edition-fixture.py")
BITMAP = run_path(HERE / "run-silo-bitmap-subtitle-fixture.py")
SAVED = run_path(HERE / "run-saved-show-seasons-fixture.py")
SEED = "MoonfinNativeTests/LiveJellyfinPlaybackTests/testSeedStockAlternateOriginalForOfflinePGS"
PLAY = "MoonfinNativeUITests/OfflineDownloadEditionUITests/testStockAlternatePGSRepairsAndRendersOfflineAtTheSavedClock"
WORKLOAD = "MoonfinNativeTests/LiveJellyfinPlaybackTests/testStockOffline4KBitmapRenderDoesNotBlockPlaybackActor"
CONTAINERS = "MoonfinNativeTests/LiveJellyfinPlaybackTests/testReportsAVKitEligibilityForStockEmbeddedPGSOriginalContainers"
run = EDITION["run"]


def write_workload(path):
    """Write a 4K SUP object with a transparent canvas and a colored block in the middle."""
    width, height = 3840, 2160

    def segment(seconds, kind, data=b""):
        pts = round(seconds * 90_000)
        return pack(">2sIIBH", b"PG", pts, pts, kind, len(data)) + data

    composition = pack(">HHBHBBBB", width, height, 0x10, 0, 0x80, 0, 0, 1) + pack(">HBBHH", 0, 0, 0, 0, 0)
    window = pack(">BBHHHH", 1, 0, 0, 0, width, height)
    palette = bytes((0, 0, 0, 16, 128, 128, 0, 1, 210, 146, 17, 255))
    transparent = bytes((0, 0x40 | (width >> 8), width & 0xFF, 0, 0))
    center = bytes((0, 0x45, 220, 0, 0xC3, 72, 1, 0, 0x45, 220, 0, 0))
    bitmap = transparent * 1000 + center * 180 + transparent * 980
    picture = pack(">HBB", 0, 0, 0xC0) + (len(bitmap) + 4).to_bytes(3, "big") + pack(">HH", width, height) + bitmap
    clear = pack(">HHBHBBBB", width, height, 0x10, 1, 0, 0, 0, 0)
    path.write_bytes(b"".join((segment(1.5, 0x16, composition), segment(1.5, 0x17, window), segment(1.5, 0x14, palette),
                               segment(1.5, 0x15, picture), segment(1.5, 0x80), segment(12, 0x16, clear), segment(12, 0x80))))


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


def add_embedded_originals(root, video, bitmap):
    files = {}
    for extension in ("mkv", "ts", "m2ts"):
        title = f"Offline embedded PGS {extension.upper()}"
        directory = root / "media/movies" / f"{title} (2025)"
        directory.mkdir()
        (directory / "movie.nfo").write_text(f"<movie><title>{title}</title><year>2025</year></movie>")
        movie = directory / f"{title}.{extension}"
        options = ["-mpegts_m2ts_mode", "1"] if extension == "m2ts" else []
        run("ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(video), "-f", "sup", "-i", str(bitmap),
            "-map", "0:v", "-map", "0:a", "-map", "1:s", "-c", "copy", "-metadata:s:s:0", "language=eng", *options, str(movie))
        files[extension] = (title, movie)
    return files


def audit_embedded_originals(viewer, user, movies):
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "Fields": "MediaSources"})
    catalog = viewer.request(f"/Users/{user}/Items?{query}")["Items"]
    results = {}
    for extension, (title, local) in movies.items():
        item = next((movie for movie in catalog if movie["Name"] == title), None)
        if item is None:
            print(f"Stock Jellyfin did not index the {extension} embedded PGS probe.", flush=True)
            continue
        movie = viewer.request(f"/Users/{user}/Items/{item['Id']}?Fields=MediaSources")
        source = movie["MediaSources"][0]
        original = viewer.request(f"/Items/{item['Id']}/Download?" + urlencode({"MediaSourceId": source["Id"]}))
        if original != local.read_bytes():
            raise RuntimeError(f"Stock Jellyfin {extension} Original bytes differ from the authored container")
        track = next((row for row in source["MediaStreams"] if row["Type"] == "Subtitle"
                      and row.get("Codec", "").lower() == "pgssub" and not row.get("IsExternal")), None)
        if track is None:
            print(f"Stock Jellyfin exposed the exact {extension} Original but did not advertise its embedded packets as PGS.", flush=True)
        else:
            route = f"/Videos/{item['Id']}/{source['Id']}/Subtitles/{track['Index']}/0/Stream.pgssub"
            try:
                extracted = viewer.request(route)
            except RuntimeError as failure:
                print(f"Stock Jellyfin {extension} embedded PGS extraction: {str(failure).rsplit(' returned ', 1)[-1]}", flush=True)
            else:
                print(f"Stock Jellyfin {extension} exact Original and embedded PGS extraction: {len(extracted)} bytes, SUP {extracted.startswith(b'PG')}.", flush=True)
        results[extension] = {"item": item["Id"], "source": source["Id"], "size": len(original)}
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    parser.add_argument("--xctestrun", required=True, type=Path)
    parser.add_argument("--seed-result", required=True, type=Path)
    parser.add_argument("--result", required=True, type=Path)
    parser.add_argument("--large-frame", action="store_true", help="Use a 3840×2160 stock PGS bitmap and include the signed render workload check")
    parser.add_argument("--workload-result", type=Path, help="Separate signed result bundle for the large render workload")
    parser.add_argument("--embedded-audit-result", type=Path, help="Run the signed AVKit probe on exact stock embedded PGS Originals")
    parser.add_argument("--skip-ui", action="store_true", help="Run only the signed seed and large-frame workload")
    args = parser.parse_args()
    if args.large_frame and args.workload_result is None:
        parser.error("--large-frame requires --workload-result")
    if args.skip_ui and not args.large_frame:
        parser.error("--skip-ui requires --large-frame")
    with tempfile.TemporaryDirectory(prefix="moonfin-offline-pgs-stock-") as work:
        root = Path(work)
        media = EDITION["make_media"](root)
        primary, alternate = media["A Primary"], media["Z Alternate"]
        exact = alternate.with_suffix(".eng.sup")
        decoy = primary.with_suffix(".deu.sup")
        if args.large_frame:
            write_workload(exact)
        else:
            BITMAP["write_bitmap"](exact, display_times=(1.5, 7.0, 10.0), clear_time=12)
        BITMAP["write_bitmap"](decoy, display_times=(12.0,), clear_time=16)
        embedded = add_embedded_originals(root, alternate, decoy) if args.embedded_audit_result else {}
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
            if embedded:
                probe = audit_embedded_originals(viewer, account, embedded)
                audit = {"MOONFIN_EDITION_URL": address, "MOONFIN_EDITION_USER": username,
                         "MOONFIN_EDITION_PASSWORD": password, "MOONFIN_EDITION_EMBEDDED_ORIGINALS": json.dumps(probe)}
                EDITION["run_hosted_test"](args.device, args.xctestrun.resolve(), args.embedded_audit_result.resolve(), audit, CONTAINERS)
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
                if args.large_frame:
                    environment["MOONFIN_EDITION_PGS_LARGE"] = "1"
                EDITION["run_hosted_test"](args.device, args.xctestrun.resolve(), args.seed_result.resolve(), environment, SEED)
                if args.skip_ui:
                    EDITION["run_hosted_test"](args.device, args.xctestrun.resolve(), args.workload_result.resolve(), environment, WORKLOAD)
                    return
                runner = os.environ | {"TEST_RUNNER_" + key: value for key, value in environment.items()}
                run("xcodebuild", "test-without-building", "-xctestrun", str(args.xctestrun.resolve()),
                    "-destination", f"id={args.device}", "-parallel-testing-enabled", "NO", f"-only-testing:{PLAY}",
                    "-resultBundlePath", str(args.result.resolve()), environment=runner)
                verify_files(args.device, f"jellyfin|{endpoint}|{account}", item_id, source_id, original, bitmap_id, bitmap, text_id, text)
                if args.large_frame:
                    EDITION["run_hosted_test"](args.device, args.xctestrun.resolve(), args.workload_result.resolve(), environment, WORKLOAD)
        finally:
            run("docker", "stop", container, capture=True)


if __name__ == "__main__":
    main()
