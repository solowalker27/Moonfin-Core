#!/usr/bin/env python3
"""Verify exact iPhone or Apple TV Jellyfin HLS Quality with one or two selected external SubRip captions."""

import argparse
from hashlib import sha256
import json
from pathlib import Path
import runpy
import shutil
import subprocess
from tempfile import TemporaryDirectory

NATIVE = Path(__file__).resolve().parents[1]
QUALITY = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-primary-pgs-hls-quality.py"))
HANDOFF = QUALITY["HANDOFF"]
SECONDARY = HANDOFF["SECONDARY"]
PERIOD_MILLISECONDS = 250


def write_fixture(root):
    SECONDARY["write_episodes"](root)
    show = SECONDARY["SERIES"]
    season = root / "media" / show / "Season 01"
    _, cut, captions = SECONDARY["EPISODES"][1]

    def timestamp(milliseconds):
        seconds, fraction = divmod(milliseconds, 1_000)
        minutes, seconds = divmod(seconds, 60)
        return f"00:{minutes:02d}:{seconds:02d},{fraction:03d}"

    for language in ("fra", "spa"):
        start = (cut - 1) * 1_000
        label = captions[language]
        path = season / f"{show} S01E02.{language}.srt"
        path.write_text("\n".join(
            f"{number + 1}\n{timestamp(ticks)} --> {timestamp(ticks + PERIOD_MILLISECONDS)}\n{label} {number:03d}\n"
            for number, ticks in enumerate(range(start, 75_000, PERIOD_MILLISECONDS))
        ))


def prepare(address):
    stock, user, password = SECONDARY["prepare"](address)
    episode = stock["episodes"][1]
    sibling = stock["episodes"][0]
    endpoint = SECONDARY["Jellyfin"](address)
    login = endpoint.request("/Users/AuthenticateByName", "POST", {"Username": SECONDARY["VIEWER"], "Pw": password})
    assert login["User"]["Id"] == user and not login["User"]["Policy"]["IsAdministrator"]
    endpoint.authorization += f', Token="{login["AccessToken"]}"'
    item, source = episode["item"], episode["source"]
    assert item == source
    details = endpoint.request(f"/Users/{user}/Items/{item}?Fields=MediaSources")
    edition, = details["MediaSources"]
    assert edition["Id"] == source
    streams = edition["MediaStreams"]
    audio = []
    for language in ("eng", "jpn"):
        track, = [row for row in streams if row.get("Type") == "Audio" and row.get("Language") == language]
        assert track["Codec"] == "aac"
        audio.append(track)
    captions = []
    sidecar_checksums = []
    for language in ("fra", "spa"):
        track, = [row for row in streams if row.get("Type") == "Subtitle" and row.get("Language") == language]
        assert track["IsExternal"] and track["Codec"] in ("subrip", "srt")
        assert track["Index"] == episode["tracks"][language]["id"]
        exact = endpoint.request(f"/Videos/{item}/{source}/Subtitles/{track['Index']}/Stream.js")
        payload = exact if isinstance(exact, bytes) else json.dumps(exact, sort_keys=True).encode()
        cue = episode["tracks"][language]["cue"]
        assert f"{cue} 000".encode() in payload and f"{cue} 002".encode() in payload
        sidecar_checksums.append(sha256(payload).hexdigest())
        captions.append(track)
    assert len(set(sidecar_checksums)) == 2

    sibling_details = endpoint.request(f"/Users/{user}/Items/{sibling['item']}?Fields=MediaSources")
    sibling_edition, = sibling_details["MediaSources"]
    wrong_path, = [row["Path"] for row in sibling_edition["MediaStreams"]
                   if row.get("Type") == "Subtitle" and row.get("Language") == "fra"]
    assert all(track["Path"] != wrong_path for track in captions)

    plans = QUALITY["prove_quality"](endpoint, user, address, item, source, audio[1], captions,
                                      external_codecs=("srt", "subrip", "vtt", "webvtt"))
    primary, secondary = [dict(episode["tracks"][language], index=track["Index"])
                          for language, track in zip(("fra", "spa"), captions)]
    return {
        "owner": user, "item": item, "source": source, "series": stock["series"], "season": stock["season"],
        "library": stock["library"], "title": episode["title"], "startTicks": episode["startTicks"],
        "audio": [track["Index"] for track in audio], "audioName": audio[1]["DisplayTitle"],
        "caption": primary, "secondary": secondary, "bitmap": None, "decoyCaptionPath": wrong_path,
        "captionStartTicks": episode["startTicks"] - 10_000_000,
        "captionPeriodTicks": PERIOD_MILLISECONDS * 10_000,
        "probe": {"item": item, "source": source, "audioIndex": audio[1]["Index"],
                  "primarySubRipIndex": primary["index"], "secondarySubRipIndex": secondary["index"],
                  "subtitleStreamIndex": -1, "sameExactDescriptors": True, "sidecarSHA256s": sidecar_checksums,
                  "startTicks": episode["startTicks"], "acceptedStopsAndEncoderReleases": len(plans), "plans": plans},
    }, password


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", nargs="?")
    parser.add_argument("--apple-tv", action="store_true")
    parser.add_argument("--plugin-build", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    args = parser.parse_args()
    if args.device and (args.derived_data is None or args.result_bundle is None or args.result_bundle.exists()):
        parser.error("The simulator requires DerivedData and a fresh result bundle.")
    with TemporaryDirectory(prefix="moonfin-stock-primary-subrip-hls-quality-") as temporary:
        root = Path(temporary)
        write_fixture(root)
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        (root / "cache").mkdir()
        container = subprocess.check_output([
            "docker", "run", "--rm", "--detach", "--pull=never", "--publish", "127.0.0.1::8096",
            *(part for directory in ("media", "cache", "config") for part in
              ("--mount", f"type=bind,source={root / directory},target=/{directory}")),
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password = prepare(address)
            print(json.dumps({"stockPrimarySubRipQuality": stock["probe"]}, sort_keys=True), flush=True)
            if args.device:
                args.apple_tv_quality = args.apple_tv
                args.apple_tv = args.iphone_quality = False
                HANDOFF["verify"](args, address, stock, password, primary_subrip_quality=True)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
