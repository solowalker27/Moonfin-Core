#!/usr/bin/env python3
"""Verify download dashboard check-ins on disposable stock Jellyfin and Emby."""
import argparse
import importlib.util
import plistlib
from pathlib import Path
import tempfile
import time
from urllib.parse import urlencode
from urllib.request import Request, urlopen
from uuid import uuid4

SPEC = importlib.util.spec_from_file_location(
    "live_jellyfin", Path(__file__).with_name("run-live-jellyfin.py")
)
live = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(live)


def provision(server, kind):
    for _ in range(40):
        try:
            server.request("/Startup/Configuration")
            info = server.request("/System/Info/Public")
            break
        except (OSError, RuntimeError):
            time.sleep(1)
    else:
        raise RuntimeError("The disposable media server did not start")
    print(f"Verifying {kind} {info['Version']}", flush=True)
    password = uuid4().hex
    server.request("/Startup/Configuration", "POST", {
        "UICulture": "en-US", "MetadataCountryCode": "US", "PreferredMetadataLanguage": "en"
    })
    if kind == "jellyfin":
        server.request("/Startup/FirstUser")
    server.request("/Startup/User", "POST", {"Name": "fixture-viewer", "Password": password})
    if kind == "jellyfin":
        server.request("/Startup/RemoteAccess", "POST", {
            "EnableRemoteAccess": True, "EnableAutomaticPortMapping": False
        })
    server.request("/Startup/Complete", "POST")
    sign_in = server.request("/Users/AuthenticateByName", "POST", {"Username": "fixture-viewer", "Pw": password})
    token = sign_in["AccessToken"]
    server.authorization += f', Token="{token}"'
    user = sign_in["User"]["Id"]
    configuration = server.request("/System/Configuration")
    configuration["MinResumeDurationSeconds"] = 0
    server.request("/System/Configuration", "POST", configuration)
    if kind == "emby":
        library = urlencode({"name": "Download Activity Fixtures", "collectionType": "movies",
                             "paths": "/media/movies", "refreshLibrary": "true"})
        server.request("/Library/VirtualFolders?" + library, "POST", {})
    else:
        server.add_library("Download Activity Fixtures", "movies", "/media/movies")
    time.sleep(2)
    server.request("/Library/Refresh", "POST")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "SearchTerm": live.PLAIN_TITLE,
                       "Fields": "MediaSources"})
    for _ in range(45):
        for movie in server.request(f"/Users/{user}/Items?{query}")["Items"]:
            if movie["Name"] == live.PLAIN_TITLE and movie.get("MediaSources"):
                return user, token, movie
        time.sleep(1)
    raise RuntimeError("The fixture movie did not appear in the media server")


def verify(server, user, token, movie, kind):
    item = movie["Id"]
    source = movie["MediaSources"][0]["Id"]
    device = "fixture-download-" + uuid4().hex
    report = live.Jellyfin(server.address)
    scheme = "Emby" if kind == "emby" else "MediaBrowser"
    report.authorization = (
        f'{scheme} Client="Moonfin", Device="Downloads", DeviceId="{device}", Version="0.1", Token="{token}"'
    )
    path = f"/Users/{user}/Items/{item}"
    play = uuid4().hex
    initial = 680_000_001 if kind == "emby" else 80_000_001
    advanced = 1_200_000_003 if kind == "emby" else 120_000_003
    activity = {
        "MediaSourceId": source, "PlaySessionId": play, "PositionTicks": initial,
        "PlayMethod": "Transcode", "Item": {key: movie[key] for key in ("Id", "Name", "Type", "RunTimeTicks")},
    }
    # The genuine viewer establishes a bookmark. Its device can also keep a separate
    # real dashboard row while the reporting device starts and stops its transfer.
    viewer = {
        "ItemId": item, "MediaSourceId": source, "PlaySessionId": uuid4().hex, "PlayMethod": "DirectPlay",
        "PositionTicks": activity["PositionTicks"],
    }
    server.request("/Sessions/Playing", "POST", viewer)
    server.request("/Sessions/Playing/Progress", "POST", viewer)
    original = server.request(path)["UserData"]
    assert original["PlaybackPositionTicks"] == initial and not original["Played"], original
    query = urlencode({"Static": "false", "DeviceId": device, "PlaySessionId": play, "MediaSourceId": source,
                       "VideoCodec": "h264", "AudioCodec": "aac", "Container": "mp4", "VideoBitRate": 450_000,
                       "AudioBitRate": 96_000, "MaxWidth": 320, "EnableAutoStreamCopy": "false"})
    request = Request(f"{server.address}/Videos/{item}/stream.mp4?{query}",
                      headers={"Authorization": report.authorization})
    with urlopen(request, timeout=20) as stream:
        assert b"ftyp" in stream.read(32), "The server did not return a converted MP4"
        verify_active_transfer(report, server, path, device, item, activity, original, viewer, advanced)
    print("Preserved resume ticks, watched state, PlayCount, LastPlayedDate and the real playback dashboard row.", flush=True)


def verify_active_transfer(report, server, path, device, item, activity, original, viewer, advanced):
    report.request("/Sessions/Playing", "POST", activity)
    after_start = server.request(path)["UserData"]
    assert original == after_start, (original, after_start)
    sessions = server.request("/Sessions")
    download = next(entry for entry in sessions if entry["DeviceId"] == device)
    assert download["NowPlayingItem"]["Id"] == item, download
    assert download["PlayState"]["PlayMethod"] == "Transcode", download
    assert download["PlayState"]["PositionTicks"] == activity["PositionTicks"], download

    viewer["PositionTicks"] = advanced
    server.request("/Sessions/Playing/Progress", "POST", viewer)
    current = server.request(path)["UserData"]
    assert current["PlaybackPositionTicks"] == advanced and not current["Played"], current
    report.request("/Sessions/Playing/Progress", "POST", activity)
    assert server.request(path)["UserData"] == current
    stop = {key: value for key, value in activity.items() if key in ("MediaSourceId", "PlaySessionId", "PositionTicks")}
    report.request("/Sessions/Playing/Stopped", "POST", stop)
    assert server.request(path)["UserData"] == current
    sessions = server.request("/Sessions")
    assert not next(entry for entry in sessions if entry["DeviceId"] == device).get("NowPlayingItem")
    assert next(entry for entry in sessions if entry["DeviceId"] == "moonfin-fixture")["NowPlayingItem"]["Id"] == item
def run_signed(products, device, result, server, user, token, movie, kind):
    template = next(products.glob("MoonfinNative_*.xctestrun"))
    plan = plistlib.loads(template.read_bytes())
    targets = [target for configuration in plan["TestConfigurations"] for target in configuration["TestTargets"]
               if target["BlueprintName"] == "MoonfinNativeTests"] if "TestConfigurations" in plan else [plan["MoonfinNativeTests"]]
    for target in targets:
        target.setdefault("EnvironmentVariables", {}).update({
            "MOONFIN_ACTIVITY_SERVER_URL": server.address,
            "MOONFIN_ACTIVITY_SERVER_USER": user,
            "MOONFIN_ACTIVITY_SERVER_TOKEN": token,
            "MOONFIN_ACTIVITY_SERVER_ITEM": movie["Id"],
            "MOONFIN_ACTIVITY_SERVER_KIND": kind,
        })
    with tempfile.NamedTemporaryFile(dir=products, suffix=".xctestrun") as file:
        plistlib.dump(plan, file)
        file.flush()
        live.run("xcodebuild", "test-without-building", "-xctestrun", file.name,
                 "-destination", "id=" + device, "-parallel-testing-enabled", "NO",
                 "-only-testing:MoonfinNativeTests/LiveDownloadActivityTests", "-resultBundlePath", str(result))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--server", choices=("jellyfin", "emby"), default="jellyfin")
    parser.add_argument("--signed-device", help="Run the signed iPhone or iPad tests on this simulator UUID")
    parser.add_argument("--products", type=Path, help="Existing signed build-for-testing Products folder")
    parser.add_argument("--result-bundle", type=Path, help="Signed test output bundle")
    args = parser.parse_args()
    if args.signed_device and not (args.products and args.result_bundle):
        parser.error("--signed-device requires --products and --result-bundle")
    with tempfile.TemporaryDirectory(prefix=f"moonfin-download-activity-{args.server}-") as folder:
        root = Path(folder)
        config, cache, media = (root / name for name in ("config", "cache", "media"))
        config.mkdir()
        cache.mkdir()
        live.fixture_media(media, include_smart=False, include_aether=False)
        title = next((media / "movies").glob(f"{live.PLAIN_TITLE}*/*.mp4"))
        upscale = title.with_suffix(".upscaled.mp4")
        live.run("ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(title), "-vf", "scale=960:540,fps=3" if args.server == "emby" else "scale=960:540",
                 "-c:v", "libx264", "-preset", "fast", "-c:a", "copy", "-movflags", "+faststart", str(upscale))
        upscale.replace(title)
        if args.server == "emby":
            # Emby keeps its small-video resume cutoff even after a global update.
            extended = title.with_suffix(".extended.mp4")
            live.run("ffmpeg", "-hide_banner", "-loglevel", "error", "-stream_loop", "13", "-i", str(title),
                     "-map", "0", "-c", "copy", "-t", "320", "-movflags", "+faststart", str(extended))
            extended.replace(title)
        image = ("emby/embyserver@sha256:b5c1a00316672f54d91fbc96b8e5376d6a06590ddf728fcb7dd59976bbf8bab5"
                 if args.server == "emby" else "ghcr.io/jellyfin/jellyfin:12.4")
        container = live.run(
            "docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
            "--mount", f"type=bind,source={config},target=/config",
            "--mount", f"type=bind,source={cache},target=/cache",
            "--mount", f"type=bind,source={media},target=/media,readonly",
            image, capture=True,
        ).strip()
        try:
            address = live.run("docker", "port", container, "8096/tcp", capture=True).strip()
            base = f"http://{address}"
            server = live.Jellyfin(base + "/emby" if args.server == "emby" else base)
            if args.server == "emby":
                server.authorization = server.authorization.replace("MediaBrowser ", "Emby ", 1)
            fixture = provision(server, args.server)
            if args.signed_device:
                run_signed(args.products.resolve(), args.signed_device, args.result_bundle.resolve(), server,
                           *fixture, args.server)
            else:
                verify(server, *fixture, args.server)
        finally:
            live.run("docker", "stop", container, capture=True)


if __name__ == "__main__":
    main()
