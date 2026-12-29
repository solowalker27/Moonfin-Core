#!/usr/bin/env python3
"""Verify canonical Episode embedded PGS and native Quality on iPhone or Apple TV against stock Jellyfin."""

import argparse
from hashlib import sha256
import json
from pathlib import Path
import runpy
import secrets
import shutil
import subprocess
from struct import unpack_from
from tempfile import TemporaryDirectory
from time import sleep
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import Request, urlopen

NATIVE = Path(__file__).resolve().parents[1]
HANDOFF = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-iphone-secondary-hls-audio.py"))
AUDIO = HANDOFF["AUDIO"]
DVR = AUDIO["DVR"]
VIEWER = HANDOFF["SECONDARY"]["VIEWER"]
SERIES = "Primary Bitmap Quality Series"
TITLE = "Original Bitmap Conversation"
LIBRARY = "Primary Bitmap Quality Library"
EDL = "0 9 0\n24 26 0\n"
FIRST_CUE = 0.0
CUE_DURATION = 0.5


def write_fixture(root):
    show = root / "media" / SERIES
    season = show / "Season 01"
    (season / "edl").mkdir(parents=True)
    (show / "tvshow.nfo").write_text(f"<tvshow><title>{SERIES}</title></tvshow>\n")
    write_bitmap = runpy.run_path(str(NATIVE / "Integration/run-silo-bitmap-subtitle-fixture.py"))["write_bitmap"]
    selected, forced, frame = (root / name for name in ("quality.sup", "forced.sup", "frame.sup"))
    with selected.open("wb") as stream:
        for index in range(130):
            begin = FIRST_CUE + CUE_DURATION * index
            color = (210, 146, 17) if index % 2 == 0 else (145, 34, 54)
            write_bitmap(frame, display_times=(begin,), clear_time=begin + CUE_DURATION - 0.001, color=color)
            stream.write(frame.read_bytes())
    write_bitmap(forced, display_times=(5.1,), clear_time=72, color=(114, 210, 225))
    bitmaps = ((selected, AUDIO["EMBEDDED_PGS"], "0"), (forced, AUDIO["FORCED_PGS"], "forced"))
    AUDIO["write_cut"](season / f"{SERIES} S01E01", (440, 880),
                       f"<episodedetails><title>{TITLE}</title><season>1</season><episode>1</episode></episodedetails>",
                       EDL, None, seconds=80, bitmaps=bitmaps)


def prove_quality(viewer, user, address, item, source, audio, subtitles, *, external_codecs=()):
    cap_trials = (None, 2_000_000, None)
    common = {
        "UserId": user, "MediaSourceId": source, "SubtitleStreamIndex": -1, "AudioStreamIndex": audio["Index"],
        "EnableDirectPlay": False, "EnableDirectStream": False, "EnableTranscoding": True,
        "AutoOpenLiveStream": False, "StartTimeTicks": 130_000_000,
    }
    plans = []
    stock_descriptors = None
    for cap in cap_trials:
        profile = {
            "Name": "Moonfin Native", "MaxStreamingBitrate": cap or 120_000_000,
            "DirectPlayProfiles": [{"Container": "mp4,mov,m4v", "Type": "Video", "VideoCodec": "h264,hevc", "AudioCodec": "aac"}],
            "TranscodingProfiles": [{"Container": "ts", "Protocol": "hls", "Type": "Video", "Context": "Streaming",
                                    "VideoCodec": "h264", "AudioCodec": "aac", "MaxAudioChannels": "2",
                                    "SegmentLength": 3, "MinSegments": 1, "BreakOnNonKeyFrames": True}],
        }
        if external_codecs:
            profile["SubtitleProfiles"] = [{"Format": codec, "Method": "External"} for codec in external_codecs]
        body = dict(common, DeviceProfile=profile)
        query = {"userId": user, "mediaSourceId": source, "startTimeTicks": common["StartTimeTicks"]}
        if cap:
            body.update(MaxStreamingBitrate=cap, AllowVideoStreamCopy=False)
            query["maxStreamingBitrate"] = cap
        result = viewer.request(f"/Items/{item}/PlaybackInfo?" + urlencode(query), "POST", body)
        edition, = result["MediaSources"]
        session = result["PlaySessionId"]
        assert edition["Id"] == source and session
        identity = ("Index", "Type", "Codec", "Title", "Language", "Profile", "Channels", "IsExternal", "IsDefault", "IsForced")
        advertised = []
        for descriptor in (audio, *subtitles):
            track, = [row for row in edition["MediaStreams"] if row.get("Index") == descriptor["Index"]]
            assert all(track.get(key) == descriptor.get(key) for key in identity), identity
            advertised.append(track)
        if stock_descriptors is None:
            stock_descriptors = advertised
        else:
            assert stock_descriptors == advertised
        uri = edition["TranscodingUrl"]
        parts = urlsplit(uri)
        route = parts.path.lower().split("/")
        assert not parts.netloc and route[:2] == ["", "videos"] and len(route) == 4
        assert route[2].replace("-", "") == item.lower() and route[3] in {"master.m3u8", "main.m3u8"}
        fields = {name.lower(): values for name, values in parse_qs(parts.query).items()}
        assert fields["mediasourceid"] == [source] and fields["playsessionid"] == [session]
        assert fields["audiostreamindex"] == [str(audio["Index"])]
        assert fields.get("subtitlestreamindex", []) in ([], ["-1"])
        assert fields.get("subtitlemethod", []) in ([], ["Encode"], ["encode"])
        if cap:
            assert 0 < int(fields["videobitrate"][0]) <= cap and fields["allowvideostreamcopy"] == ["false"]
        if "subtitlestreamindex" not in fields:
            uri += "&SubtitleStreamIndex=-1"
        assert viewer.request(uri).startswith(b"#EXTM3U")
        report = dict(ItemId=item, MediaSourceId=source, PlaySessionId=session, PositionTicks=common["StartTimeTicks"],
                      AudioStreamIndex=audio["Index"], SubtitleStreamIndex=-1, PlayMethod="Transcode", IsPaused=True)
        for verb, resource, payload in (
            ("POST", "/Sessions/Playing", report), ("POST", "/Sessions/Playing/Stopped", report),
            ("DELETE", "/Videos/ActiveEncodings?" + urlencode({"deviceId": "moonfin-fixture", "playSessionId": session}), None),
        ):
            request = Request(address + resource, method=verb,
                              headers={"Authorization": viewer.authorization, "Content-Type": "application/json"},
                              data=json.dumps(payload).encode() if payload is not None else None)
            with urlopen(request, timeout=15) as response:
                assert response.status == 204
        plans.append({"session": session, "cap": cap, "root": parts.path, "videoBitrate": int(fields["videobitrate"][0])})
    assert len({plan["root"] for plan in plans}) == 1
    assert len({plan["session"] for plan in plans}) == len(cap_trials)
    return plans


def pgs_display_ticks(data):
    position = 0
    times = []
    while position + 13 <= len(data):
        magic, pts, _, kind, length = unpack_from(">2sIIBH", data, position)
        assert magic == b"PG"
        if kind == 0x16 and length > 11:
            times.append(round(pts * 10_000_000 / 90_000))
        position += 13 + length
    assert position == len(data)
    return times



def prepare(address):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    assert admin.request("/System/Info/Public")["Version"].startswith("12.4")
    admin.add_library(LIBRARY, "tvshows", "/media")
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    assert not login["User"]["Policy"]["IsAdministrator"]
    user = login["User"]["Id"]
    viewer.authorization += f', Token="{login["AccessToken"]}"'
    admin.request("/Library/Refresh", "POST")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Series", "SearchTerm": SERIES})
    for _ in range(50):
        series = viewer.request(f"/Users/{user}/Items?{query}")["Items"]
        if len(series) == 1:
            show, = series
            episodes = viewer.request(f"/Shows/{show['Id']}/Episodes?UserId={user}&Fields=MediaSources")["Items"]
            if len(episodes) == 1 and episodes[0].get("MediaSources"):
                episode, = episodes
                source, = episode["MediaSources"]
                if sum((row.get("Codec") or "").lower() == "pgssub" for row in source["MediaStreams"]) == 2:
                    break
        sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the canonical Episode and both embedded PGS descriptors.")
    assert episode["Name"] == TITLE and episode["Type"] == "Episode" and episode["Id"] == source["Id"]
    assert source["Container"] == "mkv"
    item = episode["Id"]
    streams = source["MediaStreams"]
    audio = [next(row for row in streams if row.get("Type") == "Audio" and row.get("Language") == language)
             for language in ("eng", "jpn")]
    bitmap, = [row for row in streams if row.get("Title") == AUDIO["EMBEDDED_PGS"]]
    forced, = [row for row in streams if row.get("Title") == AUDIO["FORCED_PGS"]]
    assert bitmap["IsForced"] is False and forced["IsForced"] is True
    assert all(row["IsExternal"] is False and row["Language"] == "spa" for row in (bitmap, forced))
    exact = viewer.request(f"/Videos/{item}/{item}/Subtitles/{bitmap['Index']}/0/Stream.pgssub")
    decoy = viewer.request(f"/Videos/{item}/{item}/Subtitles/{forced['Index']}/0/Stream.pgssub")
    assert exact.startswith(b"PG") and decoy.startswith(b"PG") and exact != decoy
    cue_ticks = pgs_display_ticks(exact)
    assert len(cue_ticks) == 130, (len(cue_ticks), cue_ticks[:3], cue_ticks[-3:])
    assert abs(cue_ticks[0] - round(FIRST_CUE * 10_000_000)) <= 500_000, cue_ticks[:3]
    assert all(later - earlier == round(CUE_DURATION * 10_000_000)
               for earlier, later in zip(cue_ticks, cue_ticks[1:])), (cue_ticks[:6], cue_ticks[-6:])
    assert viewer.request(f"/Plugins/Edl/ByItem/{item}?mediaSourceId={item}").decode().splitlines() == EDL.splitlines()
    plans = prove_quality(viewer, user, address, item, item, audio[1], (bitmap, forced))
    library, = [row["Id"] for row in viewer.request(f"/Users/{user}/Views")["Items"] if row["Name"] == LIBRARY]
    return {
        "owner": user, "item": item, "source": item, "series": show["Id"], "seriesTitle": SERIES,
        "season": episode["SeasonId"], "library": library, "title": TITLE, "startTicks": 90_000_000,
        "audio": [row["Index"] for row in audio], "audioName": audio[1]["DisplayTitle"], "caption": None,
        "bitmap": {"index": bitmap["Index"], "name": bitmap["Title"], "decoyName": forced["Title"],
                   "firstCueTicks": cue_ticks[0], "durationTicks": cue_ticks[1] - cue_ticks[0]},
        "probe": {"item": item, "source": item, "primaryIndex": -1, "bitmapIndex": bitmap["Index"],
                  "forcedIndex": forced["Index"], "audioIndex": audio[1]["Index"], "sameExactDescriptors": True,
                  "exactSupSHA256": sha256(exact).hexdigest(), "forcedSupSHA256": sha256(decoy).hexdigest(),
                  "edl": EDL.splitlines(), "acceptedStopsAndEncoderReleases": len(plans), "plans": plans,
                  "firstBitmapDisplayTicks": cue_ticks[0], "bitmapDisplayCount": len(cue_ticks),
                  "bitmapDisplayIntervalTicks": cue_ticks[1] - cue_ticks[0]},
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
    with TemporaryDirectory(prefix="moonfin-stock-primary-pgs-hls-quality-") as temporary:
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
            print(json.dumps({"stockPrimaryPGSQuality": stock["probe"]}, sort_keys=True), flush=True)
            if args.device:
                args.apple_tv_quality = args.iphone_quality = False
                HANDOFF["verify"](args, address, stock, password, primary_pgs_quality=True)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
