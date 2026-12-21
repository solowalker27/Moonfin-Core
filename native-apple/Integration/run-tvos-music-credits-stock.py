#!/usr/bin/env python3
"""Real Jellyfin Music metadata and redacted Apple TV playback observations."""
import argparse
from contextlib import ExitStack
from http.server import ThreadingHTTPServer
from pathlib import Path
import runpy
import secrets
import signal
import tempfile
from threading import Lock
import time
from urllib.parse import urlencode
from uuid import uuid4


shared = runpy.run_path(str(Path(__file__).with_name("run-tvos-audiobook-siblings-stock.py")))
live = shared["live"]
Observer = shared["Observer"]
MUSIC = (
    ("Music", "Aster Signal", "River Ensemble", "River Lights"),
    ("Music", "Bright Harbor", "Harbor Quartet", "Harbor Sessions"),
    ("Restricted", "Private Melody", "Private Ensemble", "Private Record"),
)
LYRICS = {
    "Aster Signal": ["River wakes in blue", "Lamplight follows the tide"],
    "Bright Harbor": ["Harbor lanterns glow", "Salt wind carries us home"],
    "Private Melody": ["Private recording remains offstage", "No borrowed words"],
}


def make_media(root, with_lyrics):
    for index, (library, title, artist, album) in enumerate(MUSIC):
        album_path = root / library / artist / album
        album_path.mkdir(parents=True)
        live.run("ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
                 f"sine=frequency={440 + index * 60}:duration=90", "-metadata", f"title={title}",
                 "-metadata", f"artist={artist}", "-metadata", f"album_artist={artist}",
                 "-metadata", f"album={album}", "-metadata", "track=1", "-c:a", "aac", "-b:a", "96k",
                 "-movflags", "+faststart", str(album_path / f"01 - {title}.m4a"))
        if with_lyrics:
            lines = LYRICS[title]
            (album_path / f"01 - {title}.lrc").write_text(
                f"[00:00.00]{lines[0]}\n[00:26.00]{lines[1]}\n", encoding="utf-8"
            )


def sign_in(client, username, password):
    result = client.request("/Users/AuthenticateByName", "POST", {"Username": username, "Pw": password})
    client.authorization += f', Token="{result["AccessToken"]}"'
    return result


def seed(upstream, with_lyrics):
    admin = live.Jellyfin(upstream)
    for _ in range(45):
        try:
            admin.request("/Startup/Configuration")
            version = admin.request("/System/Info/Public")["Version"]
            break
        except (OSError, RuntimeError):
            time.sleep(1)
    else:
        raise RuntimeError("The disposable Jellyfin server did not start")
    password = secrets.token_urlsafe(20)
    admin.request("/Startup/Configuration", "POST", {
        "UICulture": "en-US", "MetadataCountryCode": "US", "PreferredMetadataLanguage": "en"
    })
    admin.request("/Startup/FirstUser")
    admin.request("/Startup/User", "POST", {"Name": "fixture-bootstrap", "Password": password})
    admin.request("/Startup/RemoteAccess", "POST", {"EnableRemoteAccess": True, "EnableAutomaticPortMapping": False})
    admin.request("/Startup/Complete", "POST")
    admin_id = sign_in(admin, "fixture-bootstrap", password)["User"]["Id"]
    admin.add_library("Fixture Music", "music", "/media/Music")
    admin.add_library("Restricted Music", "music", "/media/Restricted")
    admin.request("/Library/Refresh", "POST")
    library = next(entry["Id"] for entry in admin.request(f"/Users/{admin_id}/Views")["Items"]
                   if entry["Name"] == "Fixture Music")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Audio", "Fields": "MediaSources"})
    for _ in range(50):
        found = admin.request(f"/Users/{admin_id}/Items?{query}")["Items"]
        tracks = {entry["Name"]: entry for entry in found}
        if all(title in tracks for _, title, _, _ in MUSIC):
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index all fixture music tracks")

    viewer_password = secrets.token_urlsafe(20)
    user = admin.request("/Users/New", "POST", {"Name": "fixture-music-viewer", "Password": viewer_password})
    policy = user["Policy"]
    policy["EnableAllFolders"] = False
    policy["EnabledFolders"] = [library]
    admin.request(f'/Users/{user["Id"]}/Policy', "POST", policy)
    viewer = live.Jellyfin(upstream)
    signed = sign_in(viewer, "fixture-music-viewer", viewer_password)
    profile = {"userID": signed["User"]["Id"], "name": signed["User"]["Name"], "token": signed["AccessToken"]}
    assert signed["User"]["Policy"]["IsAdministrator"] is False
    viewer_id = profile["userID"]
    assert {entry["Name"] for entry in viewer.request(f"/Users/{viewer_id}/Views")["Items"]} == {"Fixture Music"}
    visible = viewer.request(f"/Users/{viewer_id}/Items?{query}")["Items"]
    assert len(visible) == 2
    credit_tracks = []
    for library_name, title, artist, album in MUSIC:
        item_id = tracks[title]["Id"]
        if library_name == "Restricted":
            try:
                viewer.request(f"/Users/{viewer_id}/Items/{item_id}")
            except RuntimeError as error:
                if not str(error).endswith(("HTTP 403", "HTTP 404")):
                    raise
            else:
                raise RuntimeError("The ordinary music fixture viewer can access a restricted track")
            continue
        detail = viewer.request(f"/Users/{viewer_id}/Items/{item_id}?Fields=MediaSources")
        assert detail["Name"] == title and detail["Type"] == "Audio" and detail["MediaType"] == "Audio"
        assert detail["Artists"] == [artist] and detail["Album"] == album
        track = {"id": item_id, "title": title, "artist": artist, "album": album}
        if with_lyrics:
            response = viewer.request(f"/Audio/{item_id}/Lyrics")
            assert [line["Text"] for line in response["Lyrics"]] == LYRICS[title]
            assert [line["Start"] for line in response["Lyrics"]] == [0, 260_000_000]
            track["lines"] = LYRICS[title]
        credit_tracks.append(track)
    return {"selected": profile}, {"version": version, "viewer": viewer_id, "tracks": credit_tracks}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", default="ghcr.io/jellyfin/jellyfin:12.4")
    parser.add_argument("--lyrics", action="store_true")
    args = parser.parse_args()
    name = f"moonfin-music-credits-{uuid4().hex[:10]}"
    with tempfile.TemporaryDirectory(prefix="moonfin-music-stock-") as directory, ExitStack() as cleanup:
        media = Path(directory) / "media"
        make_media(media, args.lyrics)
        live.run("docker", "run", "--rm", "--pull", "never", "-d", "--name", name, "-p", "127.0.0.1::8096",
                 "-v", f"{media}:/media:ro", args.image, capture=True)
        cleanup.callback(live.run, "docker", "stop", name, capture=True)
        published = live.run("docker", "port", name, "8096/tcp", capture=True).strip()
        assert published.startswith("127.0.0.1:")
        upstream = "http://" + published
        profiles, music = seed(upstream, args.lyrics)
        with ThreadingHTTPServer(("127.0.0.1", 0), Observer) as observer:
            observer.upstream = upstream
            observer.profiles = profiles
            observer.reject_stop = False
            observer.records_progress = True
            observer.records_lyrics = args.lyrics
            observer.lock = Lock()
            observer.receipt = {"music": music, "lookups": [], "transport": [], "lyricLookups": []}
            print(f"http://127.0.0.1:{observer.server_port}", flush=True)
            print(f"Disposable stock Jellyfin {music['version']} in {name}", flush=True)
            observer.serve_forever()


def stop(*_):
    raise KeyboardInterrupt


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, stop)
    try:
        main()
    except KeyboardInterrupt:
        pass
