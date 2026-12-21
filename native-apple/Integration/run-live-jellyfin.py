#!/usr/bin/env python3
"""Run the opt-in iPhone playback tests against a disposable local Jellyfin."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import runpy
import secrets
import shutil
import subprocess
import sys
import tempfile
import time
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import Request, urlopen


NATIVE = Path(__file__).resolve().parents[1]
EDL_SUITE = "MoonfinNativeTests/LiveJellyfinPlaybackTests"
PGS_SUBTITLE_SUITE = "MoonfinNativeUITests/PlaybackResumeRewindUITests/testStockJellyfinSwitchesExactPGSOnTheEDLSourceClock"
RESUME_SUITE = "MoonfinNativeUITests/PlaybackResumeRewindUITests"
PAUSE_DESCRIPTION_SUITE = RESUME_SUITE + "/testStockJellyfinPauseDescriptionPreviewAndSourceClock"
CONTROLS_LOCK_SUITE = RESUME_SUITE + "/testStockJellyfinControlsLockRestoresTrailingTransportOnLongPress"
AETHER_SUITE = "MoonfinNativeTests/AetherCompatibilityTests/testLiveJellyfinNegotiatesAndKeepsMatroskaPlaybackProgress"
SMART_SUITE = "MoonfinNativeTests/LiveSmartDownloadsTests"
AUTOMATION_SUITE = "MoonfinNativeUITests/PlaybackEpisodeBrowserUITests/testStockJellyfinPlaybackAutomationBelongsToEachSignedInProfile"
EPISODE_BROWSER_SUITE = "MoonfinNativeUITests/PlaybackEpisodeBrowserUITests/testStockJellyfinBrowsesItsAuthorizedEpisodesAndPlaysTheSecondEpisode"
LISTS_SUITE = "MoonfinNativeTests/LiveLibraryListsTests"
SYNCPLAY_SUITE = "MoonfinNativeTests/LiveSyncPlayTests"
REMOTE_SUBTITLE_SUITE = "MoonfinNativeTests/LiveRemoteSubtitleDownloadTests"
SMART_SERIES = "Moonfin Smart Fixture"
EDL_TITLE = "Moonfin EDL Fixture"
PLAIN_TITLE = "Moonfin Plain Fixture"
PGS_TITLE = "Moonfin PGS Fixture"
MATROSKA_TITLE = "Moonfin Matroska Fixture"
PROFILE7_TITLE = "Moonfin Profile 7 Fixture"
AAC_SURROUND_TITLE = "Moonfin HEVC AAC 7.1 Fixture"
NATIVE_REMUX_FIXTURES = [
    ("Moonfin HEVC Surround Fixture", ["-c:a", "eac3", "-b:a", "384k"]),
    # A known compressed audio rate lets Jellyfin derive the MKV video bitrate.
    ("Moonfin HEVC Audio Fallback Fixture", ["-c:a", "dca", "-b:a", "768k", "-strict", "-2"]),
    (AAC_SURROUND_TITLE, ["-c:a", "aac", "-b:a", "512k", "-metadata:s:a:0", "title=AAC 7.1"]),
]
EDL = "0 4 0\n4 8 1\n12 14 3\n"


def run(*parts, capture=False, environment=None):
    return subprocess.run(parts, check=True, text=True, stdout=subprocess.PIPE if capture else None, env=environment).stdout


def fixture_media(folder, include_smart, include_aether, native_remux=False, profile7_source=None, pause_description=False, pgs_subtitle=False):
    movies = folder / "movies"
    for title in [EDL_TITLE, PLAIN_TITLE]:
        directory = movies / f"{title} (2025)"
        directory.mkdir(parents=True)
        stem = directory / directory.name
        duration = 50 if pause_description and title == EDL_TITLE else 24
        run(
            "ffmpeg", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", f"testsrc2=duration={duration}:size=640x360:rate=24",
            "-f", "lavfi", "-i", f"sine=frequency=550:duration={duration}",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "fast", "-c:a", "aac",
            "-movflags", "+faststart", str(stem) + ".mp4",
        )
        plot = "<plot>A quiet story from the authorized Jellyfin title.</plot>" if pause_description and title == EDL_TITLE else ""
        Path(str(stem) + ".nfo").write_text(f"<movie><title>{title}</title><year>2025</year>{plot}</movie>\n")
        if title == EDL_TITLE:
            sidecars = directory / "edl"
            sidecars.mkdir()
            (sidecars / f"{directory.name}.edl").write_text(EDL)
            embedded = directory / "native-track-input.srt"
            embedded.write_text("1\n00:00:04,500 --> 00:00:08,000\nNative system cue\n")
            remux = directory / "remux.mp4"
            run(
                "ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(stem) + ".mp4",
                "-i", str(embedded), "-map", "0", "-map", "1:0", "-c", "copy", "-c:s", "mov_text",
                "-metadata:s:s:0", "language=eng", "-movflags", "+faststart", str(remux),
            )
            remux.replace(Path(str(stem) + ".mp4"))
            embedded.unlink()
            for language, title in [("en", "English"), ("fr", "French")]:
                Path(str(stem) + f".{language}.srt").write_text(
                    f"1\n00:00:04,500 --> 00:00:09,000\nEDL {title}\n\n"
                    f"2\n00:00:14,000 --> 00:00:17,000\nEDL {title} after\n"
                )
        if title == PLAIN_TITLE:
            Path(str(stem) + ".en.srt").write_text("1\n00:00:01,500 --> 00:00:09,000\nLive subtitle cue\n")

    if pgs_subtitle:
        folder = movies / f"{PGS_TITLE} (2025)"
        folder.mkdir(parents=True)
        subtitles = folder / "authored-pgs.sup"
        bitmap = runpy.run_path(str(NATIVE / "Integration/run-silo-bitmap-subtitle-fixture.py"))
        # Give each HLS seek segment a complete PGS display set to decode.
        bitmap["write_bitmap"](subtitles, display_times=tuple(0.25 + n / 2 for n in range(117)))
        source = folder / f"{folder.name}.mkv"
        run("ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=navy:s=320x240:r=25",
            "-f", "lavfi", "-i", "sine=frequency=550:sample_rate=48000", "-f", "sup", "-i", str(subtitles),
            "-map", "0:v", "-map", "1:a", "-map", "2:s", "-t", "60", "-c:v", "libx264", "-pix_fmt", "yuv420p",
            "-preset", "ultrafast", "-g", "75", "-c:a", "aac", "-c:s", "copy", "-disposition:s:0", "0",
            "-metadata:s:a:0", "language=eng", "-metadata:s:s:0", "language=eng",
            "-metadata:s:s:0", "title=Exact PGS bitmap", str(source))
        subtitles.unlink()
        source.with_suffix(".nfo").write_text(f"<movie><title>{PGS_TITLE}</title><year>2025</year></movie>\n")
        sidecars = folder / "edl"
        sidecars.mkdir()
        (sidecars / f"{source.stem}.edl").write_text(EDL)

    template = movies / f"{PLAIN_TITLE} (2025)" / f"{PLAIN_TITLE} (2025).mp4"
    if include_aether:
        matroska = movies / f"{MATROSKA_TITLE} (2025)"
        matroska.mkdir()
        stem = matroska / matroska.name
        run("ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(template), "-c", "copy", str(stem) + ".mkv")
        Path(str(stem) + ".nfo").write_text(f"<movie><title>{MATROSKA_TITLE}</title><year>2025</year></movie>\n")

    if native_remux:
        for title, audio_options in NATIVE_REMUX_FIXTURES:
            directory = movies / f"{title} (2025)"
            directory.mkdir()
            stem = directory / directory.name
            if title == AAC_SURROUND_TITLE:
                tones = "|".join(f"0.04*sin(2*PI*{frequency}*t)" for frequency in range(250, 1450, 150))
                audio_input = f"aevalsrc={tones}:s=48000:c=7.1"
            else:
                audio_input = "anullsrc=channel_layout=5.1:sample_rate=48000"
            run("ffmpeg", "-hide_banner", "-loglevel", "error",
                "-f", "lavfi", "-i", "testsrc2=duration=16:size=640x360:rate=24",
                "-f", "lavfi", "-i", audio_input,
                "-t", "16", "-c:v", "libx265", "-preset", "fast",
                "-x265-params", "pools=1:frame-threads=1:log-level=error", "-pix_fmt", "yuv420p",
                *audio_options, str(stem) + ".mkv")
            Path(str(stem) + ".nfo").write_text(f"<movie><title>{title}</title><year>2025</year></movie>\n")

    if profile7_source is not None:
        directory = movies / f"{PROFILE7_TITLE} (2025)"
        sidecars = directory / "edl"
        sidecars.mkdir(parents=True)
        stem = directory / directory.name
        shutil.copyfile(profile7_source, stem.with_suffix(".mkv"))
        stem.with_suffix(".nfo").write_text(f"<movie><title>{PROFILE7_TITLE}</title><year>2025</year></movie>\n")
        (sidecars / f"{directory.name}.edl").write_text(EDL)

    if include_smart:
        series = folder / "television" / f"{SMART_SERIES} (2025)"
        season = series / "Season 01"
        season.mkdir(parents=True)
        (series / "tvshow.nfo").write_text(f"<tvshow><title>{SMART_SERIES}</title><year>2025</year></tvshow>\n")
        higher_resolution = folder / "smart-higher-resolution.mp4"
        run(
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(template), "-vf", "scale=960:540",
            "-c:v", "libx264", "-preset", "fast", "-c:a", "copy", "-movflags", "+faststart",
            str(higher_resolution),
        )
        for episode in (1, 2):
            stem = season / f"{SMART_SERIES} S01E{episode:02d}"
            shutil.copyfile(higher_resolution, stem.with_suffix(".mp4"))
            stem.with_suffix(".nfo").write_text(
                f"<episodedetails><title>Fixture Episode {episode}</title><season>1</season>"
                f"<episode>{episode}</episode><aired>2025-01-0{episode}</aired></episodedetails>\n"
            )
        higher_resolution.unlink()


class Jellyfin:
    def __init__(self, address):
        self.address = address
        self.authorization = 'MediaBrowser Client="Moonfin fixture", Device="Docker host", DeviceId="moonfin-fixture", Version="1"'

    def request(self, route, method="GET", payload=None):
        request = Request(
            self.address + route,
            data=None if payload is None else json.dumps(payload).encode(),
            headers={"Authorization": self.authorization, "Content-Type": "application/json"},
            method=method,
        )
        try:
            with urlopen(request, timeout=15) as response:
                data = response.read()
                return json.loads(data) if data and "json" in response.headers.get("Content-Type", "") else data
        except HTTPError as error:
            raise RuntimeError(f"{method} {route.split('?')[0]} returned HTTP {error.code}") from None

    def setup(self, include_smart, include_aether, resume_rewind=False, episode_browser=False, playback_automation=False,
              native_remux=False, include_profile7=False, pause_description=False, controls_lock=False, pgs_subtitle=False):
        for _ in range(40):
            try:
                self.request("/health")
                self.request("/Startup/Configuration")
                info = self.request("/System/Info/Public")
                break
            except (OSError, RuntimeError):
                time.sleep(1)
        else:
            raise RuntimeError("The disposable Jellyfin server did not start")

        username = "moonfin-test"
        password = secrets.token_urlsafe(24)
        self.request("/Startup/Configuration", "POST", {
            "UICulture": "en-US", "MetadataCountryCode": "US", "PreferredMetadataLanguage": "en"
        })
        self.request("/Startup/FirstUser")
        self.request("/Startup/User", "POST", {"Name": username, "Password": password})
        self.request("/Startup/RemoteAccess", "POST", {"EnableRemoteAccess": True, "EnableAutomaticPortMapping": False})
        self.request("/Startup/Complete", "POST")
        authenticated = self.request("/Users/AuthenticateByName", "POST", {"Username": username, "Pw": password})
        self.authorization += ', Token="' + authenticated["AccessToken"] + '"'
        user = authenticated["User"]["Id"]

        # Stock Jellyfin marks short videos watched instead of retaining a
        # resume position. Keep the fixture small and still verify persistence.
        configuration = self.request("/System/Configuration")
        configuration["MinResumeDurationSeconds"] = 0
        self.request("/System/Configuration", "POST", configuration)

        self.add_library("Moonfin Fixtures", "movies", "/media/movies")
        if include_smart:
            self.add_library("Moonfin Smart TV", "tvshows", "/media/television")
        # The startup scan can already be running when the library is added.
        time.sleep(2)
        self.request("/Library/Refresh", "POST")
        search = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "SearchTerm": "Moonfin", "Fields": "MediaSources"})
        required_movies = {EDL_TITLE, PLAIN_TITLE}
        if pgs_subtitle:
            required_movies.add(PGS_TITLE)
        if include_aether:
            required_movies.add(MATROSKA_TITLE)
        if native_remux:
            required_movies.update(title for title, _ in NATIVE_REMUX_FIXTURES)
        if include_profile7:
            required_movies.add(PROFILE7_TITLE)
        for _ in range(45):
            movies = {
                item["Name"]: item for item in self.request(f"/Users/{user}/Items?{search}")["Items"]
            }
            if required_movies <= movies.keys():
                break
            time.sleep(1)
        else:
            raise RuntimeError("The generated fixture movies did not appear in the Jellyfin library")

        edited = movies[EDL_TITLE]
        self.verify_edl(edited)
        if include_profile7:
            profile7 = movies[PROFILE7_TITLE]
            video = next((stream for stream in profile7["MediaSources"][0]["MediaStreams"]
                          if stream["Type"] == "Video"), {})
            if video.get("DvProfile") != 7 or video.get("VideoRangeType") != "DOVIWithEL":
                raise RuntimeError("The Profile 7 fixture must contain a Dolby Vision enhancement layer with an HDR10 base")
            if (profile7.get("RunTimeTicks") or 0) < 150_000_000:
                raise RuntimeError("The Profile 7 fixture must be at least 15 seconds long")
            self.verify_edl(profile7)
        print(f"Verified Jellyfin {info['Version']} and the plugin export on {self.address}", flush=True)
        environment = {
            "MOONFIN_LIVE_JELLYFIN_URL": self.address,
            "MOONFIN_LIVE_JELLYFIN_USER": username,
            "MOONFIN_LIVE_JELLYFIN_PASSWORD": password,
        }
        if include_aether:
            environment["MOONFIN_LIVE_AETHER_MATROSKA"] = "1"
        if native_remux:
            environment["MOONFIN_LIVE_JELLYFIN_NATIVE_REMUX"] = "1"
        if include_profile7:
            environment["MOONFIN_LIVE_JELLYFIN_PROFILE_SEVEN_TITLE"] = PROFILE7_TITLE
        if include_smart:
            series, episodes = self.wait_for_smart_series(user)
            environment["MOONFIN_LIVE_SMART_SERIES"] = SMART_SERIES
            if episode_browser or playback_automation:
                libraries = self.request(f"/Users/{user}/Views")["Items"]
                library = next(item for item in libraries if item["Name"] == "Moonfin Smart TV")
                environment["MOONFIN_LIVE_EPISODE_BROWSER_LIBRARY"] = library["Id"]
                environment["MOONFIN_LIVE_EPISODE_BROWSER_SERIES"] = series["Id"]
                environment["MOONFIN_LIVE_EPISODE_BROWSER_FIRST"] = episodes[1]["Id"]
                environment["MOONFIN_LIVE_EPISODE_BROWSER_SECOND"] = episodes[2]["Id"]
                environment["MOONFIN_LIVE_EPISODE_BROWSER_SECOND_TITLE"] = episodes[2]["Name"]
            if playback_automation:
                # These passwordless viewers exist only on the disposable loopback server.
                # This exercises actual server authorization without the system password-save sheet.
                for label in ("FIRST", "SECOND"):
                    viewer_name = f"moonfin-automation-{label.lower()}-{secrets.token_hex(3)}"
                    self.request("/Users/New", "POST", {"Name": viewer_name})
                    viewer_client = Jellyfin(self.address)
                    response = viewer_client.request("/Users/AuthenticateByName", "POST", {"Username": viewer_name, "Pw": ""})
                    viewer_client.authorization += ', Token="' + response["AccessToken"] + '"'
                    viewer = response["User"]["Id"]
                    first_episode = episodes[1]["Id"]
                    source = viewer_client.request(f"/Users/{viewer}/Items/{first_episode}?Fields=MediaSources")
                    viewer_client.seed_resume_bookmark(source, viewer)
                    environment[f"MOONFIN_LIVE_AUTOMATION_{label}_USER"] = viewer_name
        if resume_rewind:
            self.seed_resume_bookmark(edited, user)
        if pause_description:
            environment["MOONFIN_LIVE_JELLYFIN_PAUSE_DESCRIPTION"] = "1"
        if controls_lock:
            environment["MOONFIN_LIVE_JELLYFIN_CONTROLS_LOCK"] = "1"
        if pgs_subtitle:
            movie = movies[PGS_TITLE]
            self.verify_edl(movie)
            source_id = movie["MediaSources"][0]["Id"]
            opened = self.request(f"/Items/{movie['Id']}/PlaybackInfo?" + urlencode({"userId": user}), "POST",
                                  {"UserId": user, "MediaSourceId": source_id})
            source = next(row for row in opened["MediaSources"] if row["Id"] == source_id)
            subtitles = [row for row in source["MediaStreams"] if row.get("Type") == "Subtitle"]
            tracks = [row for row in subtitles if str(row.get("Codec", "")).lower() in ("pgs", "pgssub", "hdmv_pgs_subtitle")
                      and row.get("IsExternal") is False]
            if len(tracks) != 1:
                details = [{key: row.get(key) for key in ("Index", "Codec", "IsExternal", "Title")} for row in subtitles]
                raise RuntimeError(f"Stock Jellyfin did not index exactly one authored embedded PGS track: {details}")
            print(f"Stock Jellyfin indexed embedded PGS stream {tracks[0]['Index']}: {tracks[0].get('Codec')}.", flush=True)
            environment["MOONFIN_LIVE_JELLYFIN_PGS_SUBTITLE"] = "1"
            environment["MOONFIN_LIVE_JELLYFIN_PGS_ITEM"] = movie["Id"]
            environment["MOONFIN_LIVE_JELLYFIN_PGS_SOURCE"] = source["Id"]
            environment["MOONFIN_LIVE_JELLYFIN_PGS_TRACK"] = str(tracks[0]["Index"])
            self.verify_pgs_plans(movie["Id"], source["Id"], user, tracks[0]["Index"])
        if resume_rewind or pause_description or controls_lock or pgs_subtitle:
            environment["MOONFIN_LIVE_JELLYFIN_REPORT_AUTHORIZATION"] = self.authorization
        return environment

    def verify_pgs_plans(self, item_id, source_id, user, index):
        for selected in (index, -1):
            payload = {
                "UserId": user, "MediaSourceId": source_id, "SubtitleStreamIndex": selected,
                "EnableTranscoding": True, "EnableDirectPlay": False, "EnableDirectStream": False,
                "AlwaysBurnInSubtitleWhenTranscoding": selected >= 0,
                "DeviceProfile": {
                    "TranscodingProfiles": [{"Type": "Video", "Container": "ts", "Protocol": "hls", "Context": "Streaming",
                                             "VideoCodec": "h264", "AudioCodec": "aac", "MaxAudioChannels": "2"}],
                    "SubtitleProfiles": [{"Format": format, "Method": "Encode"}
                                         for format in ("pgs", "pgssub", "hdmv_pgs_subtitle")]
                },
            }
            info = self.request(f"/Items/{item_id}/PlaybackInfo?" + urlencode({"userId": user}), "POST", payload)
            media = next(row for row in info["MediaSources"] if row["Id"] == source_id)
            route = media["TranscodingUrl"]
            fields = { key.lower(): values for key, values in parse_qs(urlsplit(route).query).items() }
            if not urlsplit(route).path.endswith(".m3u8"):
                raise RuntimeError("The embedded PGS request did not receive HLS.")
            if selected >= 0 and (fields.get("subtitlestreamindex") != [str(selected)]
                                  or fields.get("subtitlemethod", [""])[0].lower() != "encode"):
                raise RuntimeError(f"Stock Jellyfin did not confirm PGS burn-in in its plan: {fields.get('subtitlestreamindex')} {fields.get('subtitlemethod')}")
            if selected < 0 and fields.get("subtitlestreamindex", ["-1"]) != ["-1"]:
                raise RuntimeError("Stock Jellyfin did not return an Off plan.")
        print("Verified distinct stock Jellyfin HLS plans for exact embedded PGS burn-in and Off.", flush=True)

    def verify_edl(self, movie):
        source_query = urlencode({"mediaSourceId": movie["MediaSources"][0]["Id"]})
        exported = self.request(f"/Plugins/Edl/ByItem/{movie['Id']}?{source_query}")
        if exported.decode().splitlines() != EDL.splitlines():
            raise RuntimeError(f"The installed plugin did not return the expected EDL for {movie['Name']}")

    def seed_resume_bookmark(self, movie, user):
        item = movie["Id"]
        ticks = 180_000_000
        payload = {
            "ItemId": item, "MediaSourceId": movie["MediaSources"][0]["Id"],
            "PositionTicks": ticks, "PlayMethod": "DirectPlay", "CanSeek": True,
        }
        self.request("/Sessions/Playing", "POST", payload)
        self.request("/Sessions/Playing/Stopped", "POST", payload)
        stored = self.request(f"/Users/{user}/Items/{item}")["UserData"]["PlaybackPositionTicks"]
        if stored != ticks:
            raise RuntimeError(f"The Resume Rewind fixture retained {stored} ticks instead of {ticks}")

    def add_library(self, name, kind, path):
        query = urlencode({"name": name, "collectionType": kind, "refreshLibrary": "false"})
        self.request("/Library/VirtualFolders?" + query, "POST", {
            "LibraryOptions": {
                "PathInfos": [{"Path": path}],
                "EnableInternetProviders": False,
                "EnableRealtimeMonitor": False,
            },
        })

    def wait_for_smart_series(self, user):
        search = urlencode({"Recursive": "true", "IncludeItemTypes": "Series", "SearchTerm": SMART_SERIES})
        for _ in range(45):
            results = self.request(f"/Users/{user}/Items?{search}")["Items"]
            series = next((item for item in results if item["Name"] == SMART_SERIES), None)
            if series:
                episodes = self.request(f"/Shows/{series['Id']}/Episodes?UserId={user}")["Items"]
                indexed = {item.get("IndexNumber"): item for item in episodes}
                if {1, 2} <= indexed.keys():
                    return series, indexed
            time.sleep(1)
        raise RuntimeError("The generated Smart Downloads episodes did not appear in the Jellyfin library")


def test_run(device, work, result, environment, include_aether, resume_rewind=False, episode_browser=False,
             playback_automation=False, pause_description=False, controls_lock=False, pgs_subtitle=False):
    destination = "id=" + device
    derived_data = work / "DerivedData"
    remote_subtitles = environment.get("MOONFIN_LIVE_JELLYFIN_REMOTE_SUBTITLES") == "1"
    suites = [f"-only-testing:{REMOTE_SUBTITLE_SUITE if remote_subtitles else EDL_SUITE}"]
    project = NATIVE / "MoonfinNative.xcodeproj"
    signing = [] if remote_subtitles else ["CODE_SIGNING_ALLOWED=NO"]
    if environment.get("MOONFIN_LIVE_JELLYFIN_NATIVE_REMUX") == "1":
        signing = []
        suites = [f"-only-testing:{EDL_SUITE}/{test}" for test in (
            "testDirectPlayAppliesLiveJellyfinEDLAndSavesProgress",
            "testForcedLiveJellyfinTranscodeKeepsEDLOnTheSourceTimeline",
            "testLiveJellyfinKeepsHEVCAndDolbyDigitalPlusForSurroundMKV",
            "testLiveJellyfinKeepsAllEightChannelsOfAnAACSurroundTrack",
            "testLiveJellyfinConvertsUnsupportedAudioWhileKeepingTheHEVCVideo",
        )]
    if "MOONFIN_LIVE_JELLYFIN_PROFILE_SEVEN_TITLE" in environment:
        suites.append(f"-only-testing:{EDL_SUITE}/testLiveJellyfinProfile7PlaysTheHEVCHDR10BaseOnTheSourceClock")
    if pause_description or controls_lock or pgs_subtitle:
        suite = PGS_SUBTITLE_SUITE if pgs_subtitle else (CONTROLS_LOCK_SUITE if controls_lock else PAUSE_DESCRIPTION_SUITE)
        suites = [f"-only-testing:{suite}"]
        signing = []
    if resume_rewind:
        # The catalog test uses a seeded bookmark the regular playback cases intentionally reset.
        suites = [f"-only-testing:{RESUME_SUITE}"]
        signing = []
    if include_aether:
        project = NATIVE / "MoonfinNativeAether.xcodeproj"
        signing = []
        suites.append(f"-only-testing:{AETHER_SUITE}")
    if playback_automation:
        suites = [f"-only-testing:{AUTOMATION_SUITE}"]
        signing = []
    elif episode_browser:
        suites = [f"-only-testing:{EPISODE_BROWSER_SUITE}"]
        signing = []
    elif "MOONFIN_LIVE_SMART_SERIES" in environment:
        suites.append(f"-only-testing:{SMART_SUITE}")
    if environment.get("MOONFIN_LIVE_LIBRARY_LISTS") == "1":
        suites.append(f"-only-testing:{LISTS_SUITE}")
    if environment.get("MOONFIN_LIVE_SYNCPLAY") == "1":
        suites.append(f"-only-testing:{SYNCPLAY_SUITE}")
    run(
        "xcodebuild", "build-for-testing", "-project", str(project),
        "-scheme", "MoonfinNative", "-destination", destination, "-derivedDataPath", str(derived_data), "-jobs", "3",
        "COMPILER_INDEX_STORE_ENABLE=NO",
        *suites, *signing,
    )
    products = derived_data / "Build/Products"
    template = next(products.glob("MoonfinNative_*.xctestrun"))
    config = plistlib.loads(template.read_bytes())
    targets = [
        target for group in config.get("TestConfigurations", []) for target in group["TestTargets"]
    ] if "TestConfigurations" in config else [config["MoonfinNativeTests"]]
    for target in targets:
        if target["BlueprintName"] == "MoonfinNativeTests" and not resume_rewind and not episode_browser and not playback_automation:
            target.setdefault("EnvironmentVariables", {}).update(environment)
    test_file = products / "LiveJellyfin.xctestrun"
    with os.fdopen(os.open(test_file, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "wb") as out:
        plistlib.dump(config, out)
    # Xcode forwards TEST_RUNNER_ variables to the UI runner. Scheme environment
    # variables for an application-hosted XCTest target are set in its test plan.
    runner_environment = None
    if resume_rewind or episode_browser or playback_automation or pause_description or controls_lock or pgs_subtitle:
        runner_environment = os.environ.copy()
        runner_environment.update((f"TEST_RUNNER_{key}", value) for key, value in environment.items())
    run(
        "xcodebuild", "test-without-building", "-xctestrun", str(test_file), "-destination", destination,
        "-parallel-testing-enabled", "NO", *suites, "-resultBundlePath", str(result),
        environment=runner_environment,
    )


def main():
    arguments = argparse.ArgumentParser(description=__doc__)
    arguments.add_argument("device", help="iPhone Simulator identifier from xcrun simctl list devices")
    arguments.add_argument("--plugin-source", type=Path, default=NATIVE.parents[1] / "jellyfin-edl")
    arguments.add_argument("--result-bundle", type=Path, help="Destination for the .xcresult test report")
    arguments.add_argument("--smart-downloads", action="store_true", help="Also verify Smart Downloads using synthetic episodes")
    arguments.add_argument("--library-lists", action="store_true", help="Also verify playlist editing against the synthetic movie library")
    arguments.add_argument("--sync-play", action="store_true", help="Also verify shared playback with two Jellyfin sessions")
    arguments.add_argument("--aether-compatibility", action="store_true", help="Also verify Aether playback against a real Jellyfin Matroska title")
    arguments.add_argument("--native-remux", action="store_true", help="Verify AVKit Direct Play and HEVC HLS on synthetic Jellyfin media")
    arguments.add_argument("--profile7-source", type=Path,
                           help="Also run native remux and EDL tests with a synthetic Dolby Vision Profile 7 MKV")
    arguments.add_argument("--remote-subtitles", action="store_true",
                           help="Install a synthetic subtitle provider and verify in-session download and activation")
    arguments.add_argument("--resume-rewind", action="store_true", help="Verify signed catalog Resume against a seeded bookmark and real EDL")
    arguments.add_argument("--episode-browser", action="store_true",
                           help="Verify signed playback and episode switching using the stock Jellyfin series")
    arguments.add_argument("--playback-automation", action="store_true",
                           help="Verify signed Settings and playback for two users on one stock Jellyfin server")
    arguments.add_argument("--pause-description", action="store_true",
                           help="Verify the signed pause description and live Jellyfin EDL source clock")
    arguments.add_argument("--controls-lock", action="store_true",
                           help="Verify the signed iPhone Controls Lock against stock Jellyfin and EDL")
    arguments.add_argument("--pgs-subtitle", action="store_true",
                           help="Verify exact Jellyfin embedded PGS burn-in and Off with signed iPhone playback")
    options = arguments.parse_args()
    if options.pgs_subtitle and any((options.controls_lock, options.pause_description, options.resume_rewind, options.smart_downloads,
                                     options.library_lists, options.episode_browser, options.playback_automation, options.sync_play,
                                     options.aether_compatibility, options.remote_subtitles, options.native_remux, options.profile7_source)):
        arguments.error("--pgs-subtitle runs its own fixture; run the other opt-in suites separately.")
    if options.controls_lock and any((options.pause_description, options.resume_rewind, options.smart_downloads,
                                     options.library_lists, options.episode_browser, options.playback_automation,
                                     options.sync_play, options.aether_compatibility, options.remote_subtitles,
                                     options.native_remux, options.profile7_source)):
        arguments.error("--controls-lock runs its own fixture; run the other opt-in suites separately.")
    if options.pause_description and any((options.resume_rewind, options.smart_downloads, options.library_lists,
                                          options.episode_browser, options.playback_automation, options.sync_play,
                                          options.aether_compatibility, options.remote_subtitles, options.native_remux,
                                          options.profile7_source)):
        arguments.error("--pause-description runs its own fixture; run the other opt-in suites separately.")
    if options.profile7_source is not None:
        if not options.profile7_source.is_file() or options.profile7_source.suffix.lower() != ".mkv":
            arguments.error("--profile7-source must point to an existing synthetic MKV fixture.")
        options.native_remux = True
    if options.native_remux and any((options.smart_downloads, options.library_lists, options.sync_play,
                                   options.aether_compatibility, options.remote_subtitles, options.resume_rewind,
                                   options.episode_browser, options.playback_automation)):
        arguments.error("--native-remux runs its own signed playback suite.")
    if options.resume_rewind and any((options.smart_downloads, options.library_lists, options.sync_play,
                                      options.aether_compatibility, options.remote_subtitles)):
        arguments.error("--resume-rewind runs its own fixture; run the other opt-in suites separately.")
    if options.episode_browser and any((options.resume_rewind, options.smart_downloads, options.library_lists,
                                       options.sync_play, options.aether_compatibility, options.remote_subtitles)):
        arguments.error("--episode-browser runs its own fixture; run the other opt-in suites separately.")
    if options.playback_automation and any((options.resume_rewind, options.episode_browser, options.smart_downloads,
                                            options.library_lists, options.sync_play, options.aether_compatibility,
                                            options.remote_subtitles)):
        arguments.error("--playback-automation runs its own two-user fixture.")
    include_series = options.smart_downloads or options.episode_browser or options.playback_automation
    source = options.plugin_source.resolve()
    if not (source / "src/Jellyfin.Plugin.Edl/Jellyfin.Plugin.Edl.csproj").is_file():
        arguments.error("Pass the path of the Jellyfin EDL plugin checkout with --plugin-source.")
    result = options.result_bundle or Path(tempfile.mkdtemp(prefix="moonfin-live-result-")) / "Jellyfin.xcresult"
    if result.exists():
        arguments.error("--result-bundle must point to a new .xcresult path.")
    if options.aether_compatibility:
        run(sys.executable, str(NATIVE / "Integration/prepare-aether-build.py"))
    with tempfile.TemporaryDirectory(prefix="moonfin-live-jellyfin-") as temp:
        root = Path(temp)
        plugin = root / "config/plugins/Edl"
        plugin.mkdir(parents=True)
        cache = root / "cache"
        cache.mkdir()
        media = root / "media"
        fixture_media(media, include_series, options.aether_compatibility, native_remux=options.native_remux,
                      profile7_source=options.profile7_source,
                      pause_description=options.pause_description or options.controls_lock, pgs_subtitle=options.pgs_subtitle)
        run(
            "docker", "run", "--rm", "--mount", f"type=bind,source={source},target=/source,readonly",
            "--mount", f"type=bind,source={plugin},target=/out",
            "mcr.microsoft.com/dotnet/sdk:10.0", "sh", "-c",
            "mkdir /build && cp -R /source/src /build/ && "
            "dotnet publish /build/src/Jellyfin.Plugin.Edl/Jellyfin.Plugin.Edl.csproj -c Release -o /out",
        )
        if options.remote_subtitles:
            subtitle_source = NATIVE / "Integration/RemoteSubtitleProvider"
            subtitle_plugin = plugin.parent / "SubtitleFixture"
            subtitle_plugin.mkdir()
            run(
                "docker", "run", "--rm", "--mount", f"type=bind,source={subtitle_source},target=/source,readonly",
                "--mount", f"type=bind,source={subtitle_plugin},target=/out",
                "mcr.microsoft.com/dotnet/sdk:10.0", "sh", "-c",
                "cp -R /source /build && dotnet publish /build/TestSubtitles.csproj -c Release -o /out",
            )
        media_target = f"type=bind,source={media},target=/media"
        if not options.remote_subtitles:
            media_target += ",readonly"
        container = run(
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={root / 'config'},target=/config",
            "--mount", f"type=bind,source={cache},target=/cache",
            "--mount", media_target,
            "ghcr.io/jellyfin/jellyfin:12.4", capture=True,
        ).strip()
        try:
            address = run("docker", "port", container, "8096/tcp", capture=True).strip()
            credentials = Jellyfin(f"http://{address}").setup(
                include_series, options.aether_compatibility, options.resume_rewind, options.episode_browser,
                options.playback_automation, native_remux=options.native_remux, include_profile7=options.profile7_source is not None,
                pause_description=options.pause_description, controls_lock=options.controls_lock, pgs_subtitle=options.pgs_subtitle
            )
            if options.library_lists:
                credentials["MOONFIN_LIVE_LIBRARY_LISTS"] = "1"
            if options.sync_play:
                credentials["MOONFIN_LIVE_SYNCPLAY"] = "1"
            if options.remote_subtitles:
                credentials["MOONFIN_LIVE_JELLYFIN_REMOTE_SUBTITLES"] = "1"
            test_run(options.device, root, result.absolute(), credentials, options.aether_compatibility,
                     options.resume_rewind, options.episode_browser, options.playback_automation,
                     options.pause_description, options.controls_lock, options.pgs_subtitle)
        finally:
            run("docker", "stop", container, capture=True)
    print(f"Live Jellyfin test result: {result}")


if __name__ == "__main__":
    main()
