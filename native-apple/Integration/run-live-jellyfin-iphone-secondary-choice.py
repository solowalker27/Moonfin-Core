#!/usr/bin/env python3
"""Verify per-episode secondary subtitle restore on stock Jellyfin for iPhone."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
import re
from pathlib import Path
import runpy
import secrets
import shutil
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
from time import sleep
from urllib.parse import parse_qs, urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
DIAGNOSTICS = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-tvos-playback-info.py"))
Jellyfin = DIAGNOSTICS["DVR"]["Jellyfin"]
SERIES = "Secondary Choice Series"
LIBRARY = "Secondary Choice Episodes"
MOVIE_LIBRARY = "Secondary Choice Movies"
MOVIES = (
    ("North Dialogue Feature", "mp4", 5, {"fra": "FRENCH NORTH DIALOGUE", "spa": "SPANISH NORTH DIALOGUE"}),
    ("Harbor Dialogue Feature", "mkv", 11, {"fra": "FRENCH HARBOR DIALOGUE", "spa": "SPANISH HARBOR DIALOGUE"}),
)
VIEWER = "Secondary Choice Viewer"
EPISODES = (
    ("First Conversation", 6, {"eng": "ENGLISH FIRST LINE", "fra": "FRENCH FIRST LINE"}),
    ("Second Conversation", 9, {"eng": "ENGLISH SECOND LINE", "fra": "UNSELECTED FRENCH LINE", "spa": "SPANISH SECOND LINE"}),
)
TESTS = {
    "restore": "testStockJellyfinIPhoneRestoresSecondaryOnlyForItsOwnEpisode",
    "settings": "testStockJellyfinIPhoneSecondarySettingsRankWithoutSelectingAndPreserveChoice",
    "hls-settings": "testStockJellyfinIPhoneSecondaryHLSSettingsAndExactEpisodeChoice",
    "tv-hls-settings": "testStockAppleTVSecondaryHLSEpisodeRestoresOnlyItsOwnChoice",
    "iphone-movie": "testStockIPhoneCanonicalMoviesRestoreTheirOwnSecondarySubtitle",
    "iphone-emphasis": "testStockIPhoneCanonicalJellyfinMovieRendersPortableInlineEmphasis",
    "tv-movie": "testStockAppleTVCanonicalMovieHLSRestoresItsOwnSecondarySubtitle",
}


def write_episodes(root, episodes=EPISODES):
    show = root / "media" / SERIES
    season = show / "Season 01"
    (season / "edl").mkdir(parents=True)
    (show / "tvshow.nfo").write_text(f"<tvshow><title>{SERIES}</title></tvshow>\n")
    for ordinal, (name, cut, captions) in enumerate(episodes, 1):
        stem = season / f"{SERIES} S01E0{ordinal}"
        DIAGNOSTICS["write_movie"](stem.with_suffix(".mp4"), "libx264", "640x360", duration=85,
                                   color="navy", dual_audio=True)
        stem.with_suffix(".nfo").write_text(f"<episodedetails><title>{name}</title><season>1</season>"
                                           f"<episode>{ordinal}</episode></episodedetails>\n")
        (season / "edl" / f"{stem.name}.edl").write_text(f"0 {cut} 0\n")
        for language, cue in captions.items():
            body = f"1\n00:00:{cut - 1:02d},000 --> 00:01:15,000\n{cue}\n"
            if language != "eng":
                Path(f"{stem}.{language}.srt").write_text(body)
                continue
            primary = root / "embedded-primary.srt"
            def timestamp(seconds):
                return f"00:{seconds // 60:02d}:{seconds % 60:02d},000"
            primary.write_text("\n".join(
                f"{number}\n{timestamp(start)} --> {timestamp(start + 2)}\n{cue}\n"
                for number, start in enumerate(range(cut - 1, 75, 2), 1)
            ))
            original = stem.with_suffix(".mp4")
            multiplexed = root / "with-primary.mp4"
            subprocess.run([
                "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-i", str(original),
                "-i", str(primary), "-map", "0:v:0", "-map", "0:a", "-map", "1:s:0", "-c", "copy",
                "-c:s", "mov_text", "-metadata:s:s:0", "language=eng", "-disposition:s:0", "0",
                "-movflags", "+faststart", str(multiplexed),
            ], check=True)
            multiplexed.replace(original)


def prepare_viewer(address, library, content_type):
    admin = Jellyfin(address)
    DIAGNOSTICS["DVR"]["initialize_server"](admin, secrets.token_urlsafe(18))
    assert admin.request("/System/Info/Public")["Version"].startswith("12.4")
    admin.add_library(library, content_type, "/media")
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    viewer = Jellyfin(address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": VIEWER, "Pw": password})
    user = login["User"]["Id"]
    assert not login["User"]["Policy"]["IsAdministrator"]
    viewer.authorization += f', Token="{login["AccessToken"]}"'
    defaults = viewer.request("/Users/Me")["Configuration"]
    defaults["SubtitleMode"] = "None"
    defaults["AudioLanguagePreference"] = "eng"
    viewer.request("/Users/Configuration", "POST", defaults)
    admin.request("/Library/Refresh", "POST")
    return viewer, user, password


def prepare(address, authored_episodes=EPISODES):
    viewer, user, password = prepare_viewer(address, LIBRARY, "tvshows")
    search = urlencode({"Recursive": "true", "IncludeItemTypes": "Series", "SearchTerm": SERIES})
    for _ in range(50):
        series = viewer.request(f"/Users/{user}/Items?{search}")["Items"]
        if len(series) == 1:
            item = series[0]["Id"]
            items = viewer.request(f"/Shows/{item}/Episodes?UserId={user}&Fields=MediaSources")["Items"]
            episodes = sorted(items, key=lambda row: row.get("IndexNumber", 0))
            if [episode.get("IndexNumber") for episode in episodes] == [1, 2] and all(
                    episode.get("MediaSources") and sum(track["Type"] == "Subtitle" for track in
                    episode["MediaSources"][0]["MediaStreams"]) == len(authored[2])
                    for episode, authored in zip(episodes, authored_episodes)):
                break
        sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index both episodes and their sidecars.")
    season, = viewer.request(f"/Shows/{item}/Seasons?UserId={user}")["Items"]
    library, = [row["Id"] for row in viewer.request(f"/Users/{user}/Views")["Items"] if row["Name"] == LIBRARY]
    stock = {"series": item, "season": season["Id"], "library": library, "episodes": []}
    for episode, (name, cut, captions) in zip(episodes, authored_episodes):
        source, = episode["MediaSources"]
        assert episode["Name"] == name and source["Container"] == "mp4" and source["Id"] == episode["Id"]
        media = source["MediaStreams"]
        audio = [track for track in media if track["Type"] == "Audio"]
        assert {track["Language"] for track in audio} == {"eng", "jpn"}
        primary_audio, = [track["Index"] for track in audio if track["Language"] == "eng"]
        tracks = {}
        for language, cue in captions.items():
            row, = [track for track in media if track["Type"] == "Subtitle" and track["Language"] == language]
            if language == "eng":
                assert row["Codec"] == "mov_text" and not row["IsExternal"] and not row["IsForced"]
            else:
                assert row["Codec"] in {"subrip", "srt"} and row["IsExternal"]
                route = f"/Videos/{episode['Id']}/{source['Id']}/Subtitles/{row['Index']}/Stream.js"
                body = viewer.request(route)
                assert cue in (body.decode() if isinstance(body, bytes) else json.dumps(body))
            tracks[language] = {"id": row["Index"], "name": row["DisplayTitle"], "cue": cue}
        edl = f"/Plugins/Edl/ByItem/{episode['Id']}?" + urlencode({"mediaSourceId": source["Id"]})
        assert viewer.request(edl).decode().strip() == f"0 {cut} 0"
        stock["episodes"].append({"item": episode["Id"], "source": source["Id"], "title": name,
                                  "startTicks": cut * 10_000_000, "tracks": tracks, "primaryAudio": primary_audio})
    return stock, user, password


def write_movies(root):
    for title, container, cut, captions in MOVIES:
        folder = root / "media" / title
        (folder / "edl").mkdir(parents=True)
        stem = folder / title
        DIAGNOSTICS["write_movie"](stem.with_suffix(f".{container}"), "libx264", "640x360", duration=80,
                                   color="navy", dual_audio=True)
        stem.with_suffix(".nfo").write_text(f"<movie><title>{title}</title><year>2025</year></movie>\n")
        (folder / "edl" / f"{title}.edl").write_text(f"0 {cut} 0\n")
        for language, cue in captions.items():
            Path(f"{stem}.{language}.srt").write_text(f"1\n00:00:{cut - 1:02d},000 --> 00:01:10,000\n{cue}\n")


def verify_hls_movie(viewer, user, movie, index, primary):
    profile = {
        "Name": "Moonfin Movie secondary fixture", "MaxStreamingBitrate": 120_000_000,
        "DirectPlayProfiles": [{"Container": "mp4,mov,m4v", "Type": "Video", "VideoCodec": "h264,hevc", "AudioCodec": "aac"}],
        "TranscodingProfiles": [{"Container": "ts", "Protocol": "hls", "Type": "Video", "Context": "Streaming",
                                 "VideoCodec": "h264", "AudioCodec": "aac", "MaxAudioChannels": "2",
                                 "MinSegments": 1, "SegmentLength": 3, "BreakOnNonKeyFrames": True}],
        "SubtitleProfiles": [{"Format": codec, "Method": "Encode" if primary else "External"}
                             for codec in ("srt", "subrip", "webvtt", "vtt")],
    }
    body = {
        "UserId": user, "MediaSourceId": movie["source"], "SubtitleStreamIndex": index,
        "EnableDirectPlay": False, "EnableDirectStream": False, "EnableTranscoding": True,
        "AutoOpenLiveStream": False, "DeviceProfile": profile,
    }
    if primary:
        body["AlwaysBurnInSubtitleWhenTranscoding"] = True
    item = movie["item"]
    response = viewer.request(f"/Items/{item}/PlaybackInfo?userId={user}", "POST", body)
    source, = response["MediaSources"]
    session = response["PlaySessionId"]
    manifest = urlsplit(source["TranscodingUrl"])
    fields = manifest.path.lower().split("/")
    assert fields[:2] == ["", "videos"] and len(fields) == 4 and fields[2].replace("-", "") == item.lower()
    assert fields[3] in {"master.m3u8", "main.m3u8"} and not manifest.netloc
    query = {key.lower(): values for key, values in parse_qs(manifest.query).items()}
    assert source["Id"] == movie["source"] and query["mediasourceid"] == [movie["source"]]
    assert query["playsessionid"] == [session]
    returned_index = query.get("subtitlestreamindex", [])
    endpoint = source["TranscodingUrl"]
    if primary:
        assert returned_index == [str(index)]
        assert [value.lower() for value in query["subtitlemethod"]] == ["encode"]
    else:
        assert returned_index in ([], ["-1"])
        if not returned_index:
            # PlaybackServer supplies the exact explicit Off index when stock omits it.
            endpoint += "&SubtitleStreamIndex=-1"
    assert viewer.request(endpoint).startswith(b"#EXTM3U")
    assert viewer.request("/Videos/ActiveEncodings?" + urlencode({
        "deviceId": "moonfin-fixture", "playSessionId": session,
    }), "DELETE") == b""
    return {"item": item, "source": source["Id"], "session": session, "root": manifest.path,
            "subtitleIndex": index, "returnedSubtitleIndex": returned_index,
            "subtitleMethod": query.get("subtitlemethod", []), "encoderReleased": True}


def prepare_movies(address):
    viewer, user, password = prepare_viewer(address, MOVIE_LIBRARY, "movies")
    names = {title for title, *_ in MOVIES}
    lookup = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "Fields": "MediaSources"})
    for _ in range(50):
        indexed = viewer.request(f"/Users/{user}/Items?{lookup}")["Items"]
        movies = {item["Name"]: item for item in indexed if item["Name"] in names}
        if set(movies) == names and all(
                item.get("MediaSources") and sum(track["Type"] == "Subtitle"
                for track in item["MediaSources"][0]["MediaStreams"]) == 2 for item in movies.values()):
            break
        sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index both canonical Movies and their sidecars.")
    library, = [row["Id"] for row in viewer.request(f"/Users/{user}/Views")["Items"] if row["Name"] == MOVIE_LIBRARY]
    stock = {"library": library, "movies": []}
    for title, container, cut, captions in MOVIES:
        item = movies[title]["Id"]
        source, = movies[title]["MediaSources"]
        assert source["Id"] == item and source["Container"] == container
        media = source["MediaStreams"]
        english, = [track["Index"] for track in media if track["Type"] == "Audio" and track["Language"] == "eng"]
        tracks = {}
        for language, cue in captions.items():
            track, = [track for track in media if track["Type"] == "Subtitle" and track["Language"] == language]
            assert track["IsExternal"] is True and track["Codec"] in {"srt", "subrip"}
            subtitle = viewer.request(f"/Videos/{item}/{source['Id']}/Subtitles/{track['Index']}/Stream.js")
            assert cue in (subtitle.decode() if isinstance(subtitle, bytes) else json.dumps(subtitle))
            tracks[language] = {"id": track["Index"], "name": track["DisplayTitle"], "cue": cue}
        edl = viewer.request(f"/Plugins/Edl/ByItem/{item}?mediaSourceId={source['Id']}")
        assert edl.decode().strip() == f"0 {cut} 0"
        stock["movies"].append({"item": item, "source": source["Id"], "title": title, "startTicks": cut * 10_000_000,
                                "tracks": tracks, "primaryAudio": english})
    hls = stock["movies"][1]
    stock["canonicalHLSProbe"] = [
        verify_hls_movie(viewer, user, hls, -1, False),
        verify_hls_movie(viewer, user, hls, hls["tracks"]["fra"]["id"], True),
    ]
    return stock, user, password


EMPHASIS_MOVIE = "Portable Emphasis Original"
EMPHASIS_CUT = 8
EMPHASIS_RESTYLE = 40
EMPHASIS_TRACKS = (("eng", "srt", "PRIMARY VOICE"), ("fra", "vtt", "SECONDARY VOICE"))


def write_emphasis_movie(root):
    folder = root / "media" / f"{EMPHASIS_MOVIE} (2025)"
    (folder / "edl").mkdir(parents=True)
    stem = folder / folder.name
    original = root / "plain.mp4"
    DIAGNOSTICS["write_movie"](original, "libx264", "240x520", duration=88, color="navy")
    chapters = root / "chapters.txt"
    chapters.write_text(
        ";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=40000\ntitle=Plain Speech\n"
        "[CHAPTER]\nTIMEBASE=1/1000\nSTART=40000\nEND=88000\ntitle=Emphasized Speech\n"
    )
    subprocess.run([
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-i", str(original),
        "-f", "ffmetadata", "-i", str(chapters), "-map", "0", "-map_chapters", "1", "-c", "copy",
        "-movflags", "+faststart", str(stem.with_suffix(".mp4")),
    ], check=True)
    stem.with_suffix(".nfo").write_text(f"<movie><title>{EMPHASIS_MOVIE}</title><year>2025</year></movie>\n")
    (folder / "edl" / f"{stem.name}.edl").write_text(f"0 {EMPHASIS_CUT} 0\n")
    for language, extension, cue in EMPHASIS_TRACKS:
        marks = f"<b><i><u>{cue}</u></i></b>"
        if extension == "srt":
            subtitle = f"1\n00:00:06,000 --> 00:00:40,000\n{cue}\n\n2\n00:00:40,000 --> 00:01:25,000\n{marks}\n"
        else:
            subtitle = f"WEBVTT\n\n00:06.000 --> 00:40.000\n{cue}\n\n00:40.000 --> 01:25.000\n{marks}\n"
        Path(f"{stem}.{language}.{extension}").write_text(subtitle)


def prepare_emphasis_movie(address):
    viewer, user, password = prepare_viewer(address, MOVIE_LIBRARY, "movies")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "Fields": "MediaSources,Chapters"})
    for _ in range(50):
        items = viewer.request(f"/Users/{user}/Items?{query}")["Items"]
        matches = [item for item in items if item["Name"] == EMPHASIS_MOVIE and item.get("Chapters")]
        if len(matches) == 1 and matches[0].get("MediaSources") and len([
                track for track in matches[0]["MediaSources"][0]["MediaStreams"]
                if track["Type"] == "Subtitle" and track.get("IsExternal")
        ]) == len(EMPHASIS_TRACKS):
            movie = matches[0]
            break
        sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the source video, two chapters and both text captions.")
    original, = movie["MediaSources"]
    item = original["Id"]
    assert movie["Id"] == item and original["Container"] == "mp4"
    assert [chapter["StartPositionTicks"] for chapter in movie["Chapters"]] == [0, EMPHASIS_RESTYLE * 10_000_000]
    assert viewer.request(f"/Plugins/Edl/ByItem/{item}?mediaSourceId={item}").decode().strip() == f"0 {EMPHASIS_CUT} 0"
    library, = [row["Id"] for row in viewer.request(f"/Users/{user}/Views")["Items"] if row["Name"] == MOVIE_LIBRARY]
    tracks = {}
    for language, extension, cue in EMPHASIS_TRACKS:
        track, = [track for track in original["MediaStreams"]
                  if track["Type"] == "Subtitle" and track["Language"] == language
                  and track.get("IsExternal") and track["Path"].endswith(f".{language}.{extension}")]
        output = viewer.request(f"/Videos/{item}/{item}/Subtitles/{track['Index']}/Stream.js")
        cues = (json.loads(output) if isinstance(output, bytes) else output)["TrackEvents"]
        assert [event["StartPositionTicks"] for event in cues] == [60_000_000, EMPHASIS_RESTYLE * 10_000_000]
        assert cues[0]["Text"] == cue
        assert all(f"<{mark}>" in cues[1]["Text"] and f"</{mark}>" in cues[1]["Text"] for mark in ("b", "i", "u"))
        tracks[language] = {"id": track["Index"], "name": track["DisplayTitle"], "cue": cue}
    assert len({track["id"] for track in tracks.values()}) == 2
    stock = {
        "library": library, "movies": [{"title": EMPHASIS_MOVIE, "item": item, "source": item,
                                       "startTicks": EMPHASIS_CUT * 10_000_000,
                                       "styledTicks": EMPHASIS_RESTYLE * 10_000_000, "tracks": tracks}],
    }
    print("Stock Jellyfin preserved authored bold, italic and underline in exact SubRip and WebVTT cue responses.", flush=True)
    return stock, user, password


class SecondaryChoiceRelay(DIAGNOSTICS["DiagnosticRelay"]):
    def observe_response(self, path, query, body, status):
        super().observe_response(path, query, body, status)
        fields = path.lower().split("/")
        if self.command != "GET" or len(fields) != 4 or fields[1] != "videos" or fields[3] != "master.m3u8":
            return
        token = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        selected = query.get("subtitlestreamindex", "")
        with self.server.lock:
            self.server.receipt["events"].append({
                "event": "secondaryHLSRoot", "item": fields[2].replace("-", ""),
                "source": query.get("mediasourceid"), "session": query.get("playsessionid"),
                "status": status, "authorized": (token[1] if token else query.get("api_key")) in self.server.tokens,
                "hlsSubtitleIndex": int(selected) if selected.lstrip("-").isdigit() else None,
                "hlsAudioIndex": int(query["audiostreamindex"]) if query.get("audiostreamindex", "").isdigit() else None,
                "hlsSubtitleMethod": query.get("subtitlemethod", "").lower(),
            })


def run_suite(args, address, stock, user, password):
    is_tv = args.scenario in {"tv-hls-settings", "tv-movie"}
    scheme = "MoonfinNativeTV" if is_tv else "MoonfinNative"
    target = "MoonfinNativeTVUITests" if is_tv else "MoonfinNativeUITests"
    selectors = [f"{target}/PlaybackInformationUITests/{TESTS[args.scenario]}"]
    if is_tv:
        selectors.insert(0, "MoonfinNativeTVTests/LiveTVChannelPickerTests/testSeedAppleTVJellyfinSecondaryHLSViewer")
    emphasis_case = args.scenario == "iphone-emphasis"
    movie_case = emphasis_case or args.scenario in {"iphone-movie", "tv-movie"}
    if emphasis_case:
        selectors[:0] = [
            f"MoonfinNativeTests/ExternalSubtitleTests/{name}" for name in (
                "testPortableTrackEventsPreserveBoundedEmphasisAndAccessiblePlainText",
                "testPortableTrackEventDepthFallsBackToPlainAndKeepsOtherCuesStyled",
            )
        ]
    fixture_variable = "MOONFIN_TV_SECONDARY_EPISODE_CHOICE" if is_tv else "MOONFIN_IPHONE_SECONDARY_EPISODE_CHOICE"
    if emphasis_case:
        fixture_variable = "MOONFIN_IPHONE_PORTABLE_CAPTION_EMPHASIS"
    elif movie_case:
        fixture_variable = "MOONFIN_SECONDARY_MOVIE_CHOICE"
        for movie in stock["movies"]:
            assert movie["tracks"]["fra"]["id"] < movie["tracks"]["spa"]["id"]

    if args.scenario in {"settings", "hls-settings", "tv-hls-settings"}:
        tracks = stock["episodes"][1]["tracks"]
        assert tracks["fra"]["id"] < tracks["spa"]["id"], "The stock source must list the nonpreferred track first."
    with ThreadingHTTPServer(("127.0.0.1", 0), SecondaryChoiceRelay) as relay:
        relay.upstream = urlsplit(address)
        relay.viewer_id = user
        relay.fixture_item = stock["movies" if movie_case else "episodes"][0]["item"]
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.recognizes_subtitle_reads = True
        relay.quality_stop = relay.inline_capture = relay.inline_scrub = None
        relay.lock, relay.released = Lock(), Event()
        relay.tokens, relay.receipt = set(), {"events": []}
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        env = dict(os.environ, **{
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_URL": f"http://127.0.0.1:{relay.server_port}",
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_USER": VIEWER,
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_PASSWORD": password,
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_KEY": relay.fixture_key,
            "TEST_RUNNER_MOONFIN_BROWSE_SEARCH_OWNED": stock["library"],
            "TEST_RUNNER_" + fixture_variable: json.dumps(stock),
        })
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"),
                "-scheme", scheme, "-destination", f"id={args.device}", "-jobs", "3",
                "-parallel-testing-enabled", "NO", "-derivedDataPath", str(args.derived_data),
                "-resultBundlePath", str(args.result_bundle), "CODE_SIGN_IDENTITY=-",
                "COMPILER_INDEX_STORE_ENABLE=NO", *(f"-only-testing:{selector}" for selector in selectors),
            ], env=env, check=True)
            result = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle),
            ]))
            assert (result["passedTests"], result["failedTests"], result["skippedTests"]) == (len(selectors), 0, 0)
        finally:
            relay.shutdown()
            thread.join()
            print(json.dumps(relay.receipt, sort_keys=True), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", nargs="?")
    parser.add_argument("--scenario", choices=TESTS, default="restore")
    parser.add_argument("--plugin-build", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    args = parser.parse_args()
    if args.device and (args.derived_data is None or args.result_bundle is None or args.result_bundle.exists()):
        parser.error("The simulator requires DerivedData and a fresh result bundle.")
    with TemporaryDirectory(prefix="moonfin-stock-iphone-secondary-choice-") as name:
        root = Path(name)
        authored_episodes = EPISODES
        if args.scenario in {"hls-settings", "tv-hls-settings"}:
            title, cut, captions = EPISODES[0]
            authored_episodes = ((title, cut, dict(captions, spa="UNSELECTED SPANISH FIRST EPISODE")), EPISODES[1])
        emphasis_case = args.scenario == "iphone-emphasis"
        movie_case = args.scenario in {"iphone-movie", "tv-movie"}
        if emphasis_case:
            write_emphasis_movie(root)
        elif movie_case:
            write_movies(root)
        else:
            write_episodes(root, authored_episodes)
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        (root / "cache").mkdir()
        labels = ["--label", "org.moonfin.fixture=iphone-portable-caption-emphasis"] if emphasis_case else []
        container = subprocess.check_output([
            "docker", "run", "--rm", "--detach", "--pull=never", "--publish", "127.0.0.1::8096", *labels,
            *(part for directory in ("media", "cache", "config") for part in
              ("--mount", f"type=bind,source={root / directory},target=/{directory}")),
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            if emphasis_case:
                stock, user, password = prepare_emphasis_movie(address)
            else:
                stock, user, password = prepare_movies(address) if movie_case else prepare(address, authored_episodes)
            print(json.dumps({"stockSecondaryChoice": stock}, sort_keys=True), flush=True)
            if args.device:
                run_suite(args, address, stock, user, password)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
