#!/usr/bin/env python3
"""Verify Apple TV Cinema Skip with Jellyfin 12.4, Local Intros and an exact Jellyfin EDL edition."""

import argparse
from contextlib import contextmanager
from hashlib import sha256
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
from runpy import run_path
import secrets
import shutil
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
import time
from urllib.parse import parse_qs, urlencode, urlsplit
from zipfile import ZipFile


SCRIPTS = Path(__file__).resolve().parent
SHARED = run_path(SCRIPTS / "run-live-jellyfin.py")
JELLYFIN = SHARED["Jellyfin"]
RUN = SHARED["run"]
IMAGE = "ghcr.io/jellyfin/jellyfin:12.4"
LOCAL_INTROS_GUID = "07d86795-01f2-4d22-b174-cdc6056c3e7c"
LOCAL_INTROS_SHA256 = "2af91b7681baf1605a8bc344714a38f69c5e6993996a8f5e56230fe001657ac1"
TITLE = "Cinema Feature"
VIEWER = "viewer"
PREROLL_TITLE = "Cinema Preview"
EDL = "0 6 0\n"
IDENTIFIER = "JellyfinTVNextUpFixtureTests/testSeedAppleTVCinemaViewer"
SCENARIO = "CinemaModeUITests/testAppleTVCinemaRemoteSkipsIntoTheExactEditedFeatureAfterAcceptedStop"


def media(folder):
    movies = folder / "movies" / (TITLE + " (2025)")
    intros = folder / "prerolls"
    (movies / "edl").mkdir(parents=True)
    intros.mkdir()
    clips = [
        (movies / f"{movies.name} - Default Version.mp4", "red", 330),
        (movies / f"{movies.name} - Selected Version.mp4", "blue", 660),
        (intros / f"{PREROLL_TITLE}.mp4", "green", 440),
    ]
    for path, color, tone in clips:
        RUN("ffmpeg", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", f"color={color}:size=320x180:rate=24:duration=45",
            "-f", "lavfi", "-i", f"sine=frequency={tone}:duration=45", "-c:v", "libx264",
            "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac",
            "-movflags", "+faststart", str(path))
    (movies / "edl" / f"{clips[1][0].stem}.edl").write_text(EDL)
    (movies / "movie.nfo").write_text(f"<movie><title>{TITLE}</title><year>2025</year></movie>\n")


def authenticate(address, username, password):
    client = JELLYFIN(address)
    response = client.request("/Users/AuthenticateByName", "POST", {"Username": username, "Pw": password})
    client.authorization += ', Token="' + response["AccessToken"] + '"'
    return client, response["User"]["Id"]


def prepare(address):
    bootstrap = JELLYFIN(address)
    for _ in range(40):
        try:
            bootstrap.request("/health")
            bootstrap.request("/Startup/Configuration")
            break
        except (OSError, RuntimeError):
            time.sleep(1)
    else:
        raise RuntimeError("The stock Jellyfin server did not start.")
    admin_password = secrets.token_urlsafe(24)
    bootstrap.request("/Startup/Configuration", "POST", {
        "UICulture": "en-US", "MetadataCountryCode": "US", "PreferredMetadataLanguage": "en",
    })
    bootstrap.request("/Startup/FirstUser")
    bootstrap.request("/Startup/User", "POST", {"Name": "cinema-admin", "Password": admin_password})
    bootstrap.request("/Startup/RemoteAccess", "POST", {"EnableRemoteAccess": True, "EnableAutomaticPortMapping": False})
    bootstrap.request("/Startup/Complete", "POST")
    admin, _ = authenticate(address, "cinema-admin", admin_password)
    information = admin.request("/System/Info")
    version = information.get("Version", information.get("version", ""))
    if not version.startswith("12.4"):
        raise RuntimeError(f"Expected stock Jellyfin 12.4, found {version}.")
    admin.add_library("Cinema Fixtures", "movies", "/media/movies")
    admin.request("/Library/Refresh", "POST")

    plugin_route = f"/Plugins/{LOCAL_INTROS_GUID}/Configuration"
    intros_configuration = admin.request(plugin_route)
    intros_configuration["Local"] = "/media/prerolls"
    admin.request(plugin_route, "POST", intros_configuration)
    admin.request("/LocalIntros/LoadIntros", "POST")
    populated = admin.request(plugin_route)
    detected = populated["DetectedLocalVideos"]
    if len(detected) != 1 or detected[0]["Name"] != PREROLL_TITLE:
        raise RuntimeError("Official Local Intros failed to index one synthetic preroll.")
    configured_id = detected[0]["ItemId"].replace("-", "").lower()
    populated["DefaultLocalVideos"] = [detected[0]["ItemId"]]
    admin.request(plugin_route, "POST", populated)

    password = secrets.token_urlsafe(18)
    user = admin.request("/Users/New", "POST", {"Name": VIEWER, "Password": password})
    viewer, viewer_id = authenticate(address, VIEWER, password)
    if viewer_id != user["Id"] or viewer.request("/Users/Me")["Policy"]["IsAdministrator"]:
        raise RuntimeError("The synthetic playback account must be an ordinary viewer.")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "SearchTerm": TITLE, "Fields": "MediaSources"})
    for _ in range(45):
        items = viewer.request(f"/Users/{viewer_id}/Items?{query}")["Items"]
        feature = next((item for item in items if len(item.get("MediaSources", [])) == 2), None)
        if feature is not None:
            break
        time.sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the two exact feature editions together.")
    feature_id = feature["Id"]
    selected = next(source["Id"] for source in feature["MediaSources"] if "Selected Version" in source["Name"])
    default = next(source["Id"] for source in feature["MediaSources"] if "Default Version" in source["Name"])
    selected_edl = viewer.request(f"/Plugins/Edl/ByItem/{feature_id}?" + urlencode({"mediaSourceId": selected}))
    if selected_edl.decode().splitlines() != EDL.splitlines():
        raise RuntimeError("Real Jellyfin EDL plugin did not return the selected edition's six-second opening cut.")
    try:
        viewer.request(f"/Plugins/Edl/ByItem/{feature_id}?" + urlencode({"mediaSourceId": default}))
    except RuntimeError as error:
        if "HTTP 404" not in str(error):
            raise
    else:
        raise RuntimeError("The default edition unexpectedly got the selected edition's EDL.")
    canonical_route = f"/Items/{feature_id}/Intros?" + urlencode({"userId": viewer_id})
    legacy_route = f"/Users/{viewer_id}/Items/{feature_id}/Intros"
    routes = {}
    verified_intro = None
    for key, route in [("legacy", legacy_route), ("canonical", canonical_route)]:
        try:
            response = viewer.request(route)
        except RuntimeError as error:
            routes[key] = {"status": int(str(error).rsplit(" ", 1)[-1]), "items": []}
            continue
        clips = response["Items"]
        routes[key] = {"status": 200, "items": [clip["Id"] for clip in clips]}
        if len(clips) == 1 and clips[0]["Id"] == configured_id:
            verified_intro = clips[0]
    if not verified_intro:
        raise RuntimeError(f"Neither authenticated stock intros endpoint returned the configured intro: {routes}")
    if verified_intro.get("MediaType") != "Video":
        raise RuntimeError("The official plugin did not expose an authorized video preroll.")
    plan = viewer.request(f"/Items/{configured_id}/PlaybackInfo?" + urlencode({"UserId": viewer_id}))
    sources = plan["MediaSources"]
    if len(sources) != 1:
        raise RuntimeError("Stock Jellyfin must resolve a single exact synthetic preroll source.")
    return {
        "version": version, "feature": feature_id, "default": default, "selected": selected,
        "preroll": configured_id, "prerollSource": sources[0]["Id"], "introType": verified_intro["Type"],
        "introRuntimeTicks": verified_intro.get("RunTimeTicks"), "routes": routes,
    }, password


class Relay(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def status(self, code, body=b""):
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.dispatch()

    do_POST = do_HEAD = do_GET

    def dispatch(self):
        original = urlsplit(self.path)
        if self.command == "GET" and original.path == "/fixture/cinema-stock":
            return self.status(200, json.dumps(self.server.stock).encode())
        if self.command == "GET" and original.path == "/fixture/cinema-transport":
            with self.server.lock:
                return self.status(200, json.dumps(self.server.receipt).encode())
        if self.command == "POST" and original.path == "/fixture/release-preroll-stop":
            self.server.release_stop.set()
            return self.status(204)

        body = self.rfile.read(int(self.headers.get("Content-Length", "0"))) or None
        details = json.loads(body) if body and self.headers.get("Content-Type", "").startswith("application/json") else {}
        event = self.event(original, details)
        if event and event["kind"] == "stop" and event["item"] == self.stop_hold_item():
            with self.server.lock:
                self.server.receipt["transport"].append({**event, "kind": "stop-request", "status": None})
            if not self.server.release_stop.wait(30):
                return self.status(503)

        upstream = HTTPConnection("127.0.0.1", self.server.stock_port, timeout=20)
        try:
            omitted = {"connection", "host"}
            if event and event["kind"] == "negotiate":
                omitted.add("accept-encoding")
            headers = {name: value for name, value in self.headers.items() if name.lower() not in omitted}
            if "accept-encoding" in omitted:
                headers["Accept-Encoding"] = "identity"
            upstream.request(self.command, self.path, body=body, headers=headers)
            result = upstream.getresponse()
            payload = result.read()
            if event:
                with self.server.lock:
                    if event["kind"] == "intros":
                        self.server.receipt["intros"].append(event["item"])
                    if event["kind"] == "negotiate" and result.status == 200:
                        plan = json.loads(payload)
                        event["session"] = plan.get("PlaySessionId")
                        event["sources"] = [source["Id"] for source in plan.get("MediaSources", [])]
                        if not event["source"] and len(event["sources"]) == 1:
                            event["source"] = event["sources"][0]
                    self.server.receipt["transport"].append({**event, "status": result.status})
            self.send_response(result.status)
            for name, value in result.getheaders():
                if name.lower() not in {"connection", "date", "server", "content-length", "transfer-encoding"}:
                    self.send_header(name, value)
            self.send_header("Content-Length", result.getheader("Content-Length", "0") if self.command == "HEAD" else str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            upstream.close()

    def stop_hold_item(self):
        return self.server.stock["preroll"]

    def event(self, original, details):
        route = original.path.strip("/").split("/")
        query = {key.lower(): values[0] for key, values in parse_qs(original.query).items()}
        phase = {
            "/Sessions/Playing": "start",
            "/Sessions/Playing/Progress": "progress",
            "/Sessions/Playing/Stopped": "stop",
        }.get(original.path)
        if phase:
            return {
                "kind": phase, "item": details.get("ItemId", ""), "source": details.get("MediaSourceId", ""),
                "session": details.get("PlaySessionId"), "ticks": details.get("PositionTicks"), "paused": details.get("IsPaused"),
                "method": details.get("PlayMethod"),
            }
        kind = None
        if route[-1] == "Intros":
            kind = "intros"
        elif route[-1] == "PlaybackInfo":
            kind = "negotiate"
        elif route[:1] == ["Videos"] and len(route) == 3 and route[-1].lower().startswith("stream"):
            kind = "media"
        elif route[:3] == ["Plugins", "Edl", "ByItem"] and len(route) == 4:
            return {"kind": "edl", "item": route[-1], "source": query.get("mediasourceid", "")}
        if kind:
            return {
                "kind": kind, "item": route[-2],
                "source": details.get("MediaSourceId") or query.get("mediasourceid", ""),
                "session": query.get("playsessionid"),
            }
        return None


@contextmanager
def stock_server(options):
    if sha256(options.local_intros.read_bytes()).hexdigest() != LOCAL_INTROS_SHA256:
        raise RuntimeError("Use the official ABI 12 Local Intros 5.0.0.0 archive.")
    with TemporaryDirectory(prefix="moonfin-stock-cinema-") as temporary:
        root = Path(temporary)
        config, cache, library = (root / name for name in ("config", "cache", "media"))
        for folder in (config, cache, library):
            folder.mkdir()
        edl_dir, intros_dir = (config / "plugins" / name for name in ("edl", "local-intros"))
        edl_dir.mkdir(parents=True)
        intros_dir.mkdir()
        shutil.copyfile(options.edl_plugin, edl_dir / "Jellyfin.Plugin.Edl.dll")
        with ZipFile(options.local_intros) as archive:
            for name in ("Jellyfin.Plugin.LocalIntros.dll", "meta.json"):
                (intros_dir / name).write_bytes(archive.read(name))
        media(library)
        container = RUN("docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
                        "--label", "org.moonfin.fixture=stock-tvos-cinema",
                        "--mount", f"type=bind,source={config},target=/config",
                        "--mount", f"type=bind,source={cache},target=/cache",
                        "--mount", f"type=bind,source={library},target=/media,readonly", IMAGE, capture=True).strip()
        try:
            stock_port = int(RUN("docker", "port", container, "8096/tcp", capture=True).strip().rsplit(":", 1)[-1])
            stock, password = prepare(f"http://127.0.0.1:{stock_port}")
            with ThreadingHTTPServer(("127.0.0.1", 0), Relay) as relay:
                relay.stock_port = stock_port
                relay.stock = stock
                relay.lock = Lock()
                relay.release_stop = Event()
                relay.receipt = {"intros": [], "transport": []}
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                try:
                    yield relay, password
                finally:
                    relay.release_stop.set()
                    relay.shutdown()
                    thread.join()
        finally:
            RUN("docker", "stop", container, capture=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--edl-plugin", type=Path, required=True)
    parser.add_argument("--local-intros", type=Path, required=True)
    parser.add_argument("--simulator")
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--result-bundle", type=Path)
    parser.add_argument("--receipt", type=Path, required=True)
    options = parser.parse_args()
    if options.simulator and (options.result_bundle is None or options.derived_data is None):
        parser.error("--simulator requires --result-bundle and --derived-data")
    with stock_server(options) as (relay, password):
        print(json.dumps(relay.stock), flush=True)
        result = 0
        if options.simulator:
            env = {
                **os.environ,
                "TEST_RUNNER_MOONFIN_TV_CINEMA_SEED": "1",
                "TEST_RUNNER_MOONFIN_TV_CINEMA_CASE": "accepted",
                "TEST_RUNNER_MOONFIN_TV_CINEMA_URL": f"http://127.0.0.1:{relay.server_port}",
                "TEST_RUNNER_MOONFIN_TV_CINEMA_PASSWORD": password,
                "TEST_RUNNER_MOONFIN_TV_CINEMA_STOCK": "1",
            }
            result = subprocess.run([
                "xcodebuild", "test", "-project", str(SCRIPTS.parent / "MoonfinNative.xcodeproj"),
                "-scheme", "MoonfinNativeTV", "-destination", f"platform=tvOS Simulator,id={options.simulator}",
                "-derivedDataPath", str(options.derived_data), "-resultBundlePath", str(options.result_bundle),
                "-parallel-testing-enabled", "NO", "-jobs", "4", "-only-testing:MoonfinNativeTVTests/" + IDENTIFIER,
                "-only-testing:MoonfinNativeTVUITests/" + SCENARIO,
            ], env=env).returncode
        options.receipt.write_text(json.dumps({"stock": relay.stock, **relay.receipt}, indent=2) + "\n")
        return result


if __name__ == "__main__":
    raise SystemExit(main())
