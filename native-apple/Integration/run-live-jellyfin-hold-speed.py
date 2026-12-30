#!/usr/bin/env python3
"""Check iPhone picture gestures with stock Jellyfin and optical source time."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import shutil
import statistics
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
from time import sleep
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
BROWSE = runpy.run_path(str(NATIVE / "Integration/run-live-jellyfin-library-browse-search.py"))
DVR = BROWSE["DVR"]
TITLE = "Moonfin Hold Speed Fixture"
USER = "hold-speed-viewer"
EDL = "0 4 0"
PHASES = ("visible", "held", "released", "paused")
TEST = ("MoonfinNativeUITests/PlaybackResumeRewindUITests/"
        "testStockJellyfinIPhonePictureHoldTemporarilyDoublesSpeed")
BRIGHTNESS_TESTS = (
    "MoonfinNativeTests/PlaybackResumeRewindTests/testBrightnessSwipeRetainsOnlyItsOwnDisplayChangeAndViewerPreference",
    "MoonfinNativeUITests/PlaybackResumeRewindUITests/testStockJellyfinIPhoneBrightnessSwipePreservesNativePlayerGestures",
)


def write_media(media):
    movie = media / f"{TITLE} (2025)"
    movie.mkdir()
    # The 12 little-endian bits encode the authored 24 fps frame number.
    # Both white end markers distinguish it from chrome or a stalled load.
    column = "floor((X-40)/40)"
    bit = f"mod(floor(N/pow(2,{column}-1)),2)"
    marker = f"if(eq({column},0)+eq({column},13)+{bit},230,20)"
    clock = f"geq=lum='if(between(Y,167,193)*between(X,40,599),{marker},40)':cb=128:cr=128"
    subprocess.run([
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
        "color=black:size=640x360:rate=24:duration=145", "-f", "lavfi", "-i",
        "sine=frequency=550:sample_rate=48000:duration=145", "-vf", clock, "-c:v", "libx264",
        "-pix_fmt", "yuv420p", "-preset", "ultrafast", "-c:a", "aac", "-movflags", "+faststart",
        str(movie / (movie.name + ".mp4")),
    ], check=True)
    (movie / (movie.name + ".nfo")).write_text(f"<movie><title>{TITLE}</title><year>2025</year></movie>\n")
    (movie / "edl").mkdir()
    (movie / "edl" / (movie.name + ".edl")).write_text(EDL + "\n")


def prepare(address):
    admin = DVR["Jellyfin"](address)
    DVR["initialize_server"](admin, secrets.token_urlsafe(18))
    version = admin.request("/System/Info/Public")["Version"]
    assert version.startswith("12.4."), version
    password = secrets.token_urlsafe(18)
    admin.request("/Users/New", "POST", {"Name": USER, "Password": password})
    viewer = DVR["Jellyfin"](address)
    login = viewer.request("/Users/AuthenticateByName", "POST", {"Username": USER, "Pw": password})
    assert not login["User"]["Policy"]["IsAdministrator"]
    viewer_id = login["User"]["Id"]
    viewer.authorization += f', Token="{login["AccessToken"]}"'
    admin.add_library("Hold Speed Fixtures", "movies", "/media")
    admin.request("/Library/Refresh", "POST")
    query = urlencode(dict(Recursive="true", SearchTerm=TITLE, IncludeItemTypes="Movie", Fields="MediaSources"))
    for _ in range(45):
        found = [item for item in viewer.request(f"/Users/{viewer_id}/Items?{query}")["Items"]
                 if item["Name"] == TITLE and item.get("MediaSources")]
        if len(found) == 1:
            movie = found[0]
            break
        sleep(1)
    else:
        raise RuntimeError("Stock Jellyfin did not index the exact iPhone hold fixture.")
    source, = movie["MediaSources"]
    assert movie["Id"] == source["Id"] and source["Container"] in {"mp4", "mov,mp4,m4a,3gp,3g2,mj2"}
    assert viewer.request(f'/Plugins/Edl/ByItem/{movie["Id"]}?mediaSourceId={source["Id"]}').decode().strip() == EDL
    return {"viewer": viewer_id, "item": movie["Id"], "source": source["Id"], "version": version, "edl": EDL}, password, admin.authorization


class HoldSpeedRelay(BROWSE["TVLibraryCardPlaybackRelay"]):
    def catalog_rejection(self, path, query):
        return None

    def exchange(self):
        if self.path.startswith("/fixture/sample/"):
            phase = self.path.rsplit("/", 1)[1]
            server = self.server
            if (self.command != "POST" or self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key
                    or phase not in PHASES or phase in server.samples):
                return self.reply(404)
            server.samples[phase] = []
            thread = Thread(target=capture, args=(server, phase))
            server.capture_threads.append(thread)
            thread.start()
            return self.reply(202)
        return super().exchange()

    do_GET = exchange
    do_HEAD = exchange
    do_POST = exchange

    def observe_response(self, path, query, body, status):
        if path.startswith("/Plugins/Edl/ByItem/"):
            with self.server.lock:
                authorized = any(f'Token="{token}"' in self.headers.get("Authorization", "") for token in self.server.tokens)
                self.server.receipt["transport"].append(dict(event="edl", item=path.rsplit("/", 1)[1],
                    source=query.get("mediasourceid"), authorized=authorized, status=status))
            return
        super().observe_response(path, query, body, status)


def capture(server, phase):
    # Simulator screenshots are independent of the app and keep sampling
    # while the XCTest finger is down in the AVKit surface.
    sleep(1.3 if phase == "held" else 0.5)
    for index in range(4 if phase in ("held", "released") else 3):
        screenshot = server.directory / f"{phase}-{index}.png"
        subprocess.run(["xcrun", "simctl", "io", server.device, "screenshot", str(screenshot)],
                       check=True, capture_output=True, timeout=10)
        server.samples[phase].append(screenshot)
        sleep(0.55)


def sample_image(screenshot):
    width = 256
    rendered = subprocess.check_output([
        "ffmpeg", "-nostdin", "-v", "error", "-i", str(screenshot), "-vf", f"scale={width}:-1,format=gray",
        "-f", "rawvideo", "-pix_fmt", "gray", "-threads", "1", "-",
    ])
    height = len(rendered) // width
    outcomes = []
    # Search only the authored picture area. Presentations can move it
    # slightly without changing the original horizontal frame scale.
    for y in range(int(height * 0.42), int(height * 0.60)):
        columns = [rendered[y * width + int((60 + 40 * slot) * width / 640)] for slot in range(14)]
        if columns[0] > 170 and columns[-1] > 170 and all(level < 80 or level > 170 for level in columns):
            outcomes.append(sum((level > 170) << bit for bit, level in enumerate(columns[1:-1])))
    frame = statistics.mode(outcomes) if outcomes else None
    bright = sum(rendered[y * width + x] > 190 for y in range(int(height * 0.045), int(height * 0.21))
                 for x in range(int(width * 0.40), int(width * 0.60)))
    return frame, bright


def verify(server, evidence_image):
    samples = {}
    rates = {}
    for phase in PHASES:
        shots = server.samples[phase]
        assert len(shots) >= 3, (phase, shots)
        start = shots[0].stat().st_mtime_ns
        values = [((file.stat().st_mtime_ns - start) / 1e9, *sample_image(file)) for file in shots]
        samples[phase] = [dict(elapsed=round(wall, 3), frame=frame, bright=bright) for wall, frame, bright in values]
        # Native paused transport controls can cover the authored barcode.
        # The signed test verifies the paused source clock through Jellyfin.
        if phase == "paused":
            continue
        usable = [(wall, frame) for wall, frame, _ in values if frame is not None]
        assert len(usable) >= 2, (phase, samples[phase])
        (first_wall, first_frame), (last_wall, last_frame) = usable[0], usable[-1]
        rates[phase] = round((last_frame - first_frame) / 24 / (last_wall - first_wall), 3)
    server.receipt.update(samples=samples, rates=rates)
    print(json.dumps({"rates": rates, "samples": samples}, indent=2), flush=True)
    assert 1.05 < rates["visible"] < 1.45, rates
    assert 1.75 < rates["held"] < 2.25, rates
    assert 1.05 < rates["released"] < 1.45, rates
    assert min(sample["bright"] for sample in samples["held"]) > 16, samples["held"]
    assert max(sample["bright"] for sample in samples["released"]) < 12, samples["released"]
    if evidence_image:
        shutil.copyfile(server.samples["held"][1], evidence_image)

    rows = server.receipt["transport"]
    start, = [row for row in rows if row["event"] == "start"]
    stop, = [row for row in rows if row["event"] == "stop"]
    edl, = [row for row in rows if row["event"] == "edl"]
    for record in (start, stop, edl):
        assert record["authorized"] and 200 <= record["status"] < 300
        assert record["item"] == server.receipt["stock"]["item"] == record["source"]
    assert start["method"] == stop["method"] == "DirectPlay", rows
    assert start["session"] and start["session"] == stop["session"], rows
    assert 39_500_000 <= start["position"] <= 41_000_000 and stop["paused"], rows


def verify_brightness_swipe(server, evidence_image):
    held = server.samples["held"]
    start = held[0].stat().st_mtime_ns
    samples = []
    for shot in held:
        frame, bright = sample_image(shot)
        samples.append(dict(elapsed=(shot.stat().st_mtime_ns - start) / 1e9, frame=frame, bright=bright))
    trace = server.receipt
    trace["heldSamples"] = samples
    valid = [sample for sample in samples if sample["frame"] is not None and sample["bright"] > 16]
    assert len(valid) >= 3, samples
    first, last = valid[0], valid[-1]
    actual = (last["frame"] - first["frame"]) / (24 * (last["elapsed"] - first["elapsed"]))
    trace["heldRate"] = round(actual, 3)
    assert 1.75 < actual < 2.25, trace
    if evidence_image:
        shutil.copyfile(held[1], evidence_image)

    rows = trace["transport"]
    sessions = [row for row in rows if row["event"] in {"start", "stop"}]
    assert [row["event"] for row in sessions] == ["start", "stop"] * 3, sessions
    edls = [row for row in rows if row["event"] == "edl"]
    assert edls
    for record in (*sessions, *edls):
        assert record["authorized"] and 200 <= record["status"] < 300, record
        assert record["item"] == trace["stock"]["item"] == record["source"], record
    for index, (start, stop) in enumerate(zip(sessions[::2], sessions[1::2])):
        assert start["method"] == stop["method"] == "DirectPlay", (start, stop)
        assert start["session"] and start["session"] == stop["session"], (start, stop)
        assert 39_500_000 <= start["position"] <= 41_000_000, (start, stop)
        if index < 2:
            assert stop["paused"], stop
        else:
            assert stop["position"] > start["position"] + 5_000_000, (start, stop)
    assert len({row["session"] for row in sessions[::2]}) == 3


def run_test(args, address, stock, password, authorization, folder):
    with ThreadingHTTPServer(("127.0.0.1", 0), HoldSpeedRelay) as server:
        server.upstream, server.viewer_id = urlsplit(address), stock["viewer"]
        server.fixture_key, server.released, server.tokens = secrets.token_urlsafe(24), Event(), set()
        server.lock, server.receipt = Lock(), {"stock": stock, "transport": []}
        server.capture_threads, server.samples, server.device, server.directory = [], {}, args.device, folder
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        variables = dict(URL=f"http://127.0.0.1:{server.server_port}", USER=USER, VIEWER=stock["viewer"],
                         PASSWORD=password, KEY=server.fixture_key, AUTHORIZATION=authorization, ITEM=stock["item"])
        prefix = "BRIGHTNESS_SWIPE" if args.brightness_swipe else "HOLD_SPEED"
        if args.brightness_readback is not None:
            variables["READBACK"] = str(args.brightness_readback)
        environment = dict(os.environ, **{f"TEST_RUNNER_MOONFIN_{prefix}_{name}": value for name, value in variables.items()})
        selectors = BRIGHTNESS_TESTS if args.brightness_swipe else (TEST,)
        try:
            subprocess.run([
                "xcodebuild", "test", "-project", str(NATIVE / "MoonfinNative.xcodeproj"), "-scheme", "MoonfinNative",
                "-destination", "id=" + args.device, "-derivedDataPath", str(args.derived_data), "-jobs", "3",
                "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-", "COMPILER_INDEX_STORE_ENABLE=NO",
                *("-only-testing:" + test for test in selectors), "-resultBundlePath", str(args.result_bundle),
            ], env=environment, check=True)
            summary = json.loads(subprocess.check_output([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(args.result_bundle),
            ]))
            assert (summary["passedTests"], summary["failedTests"], summary["skippedTests"]) == (len(selectors), 0, 0), summary
            for capture_thread in server.capture_threads:
                capture_thread.join()
            verification = verify_brightness_swipe if args.brightness_swipe else verify
            verification(server, args.evidence_image)
        finally:
            server.shutdown()
            thread.join()
            for capture_thread in server.capture_threads:
                capture_thread.join()
            args.receipt.write_text(json.dumps(server.receipt, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    for name in ("plugin-build", "derived-data", "result-bundle", "receipt"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--evidence-image", type=Path)
    parser.add_argument("--brightness-swipe", action="store_true", help="Run the signed brightness swipe workflow.")
    parser.add_argument("--brightness-readback", type=int, help="Expected independent display readback on this simulator.")
    args = parser.parse_args()
    if args.brightness_readback is not None and (not args.brightness_swipe or not 0 <= args.brightness_readback <= 100):
        parser.error("--brightness-readback requires the brightness workflow and a percentage from 0 to 100.")
    if any(path.exists() for path in (args.result_bundle, args.receipt, args.evidence_image) if path):
        parser.error("Use fresh paths for the result bundle, receipt and evidence screenshot.")
    with TemporaryDirectory(prefix="moonfin-stock-iphone-hold-speed-") as temporary:
        root = Path(temporary)
        for name in ("media", "config", "cache"):
            (root / name).mkdir()
        write_media(root / "media")
        shutil.copytree(args.plugin_build, root / "config/plugins/Edl")
        container = subprocess.check_output([
            "docker", "run", "--detach", "--rm", "--pull=never", "--publish", "127.0.0.1::8096",
            *(argument for name in ("media", "config", "cache") for argument in
              ("--mount", f"type=bind,source={root / name},target=/{name}")),
            "ghcr.io/jellyfin/jellyfin:12.4",
        ], text=True).strip()
        try:
            address = "http://" + subprocess.check_output(["docker", "port", container, "8096/tcp"], text=True).strip()
            stock, password, authorization = prepare(address)
            print(json.dumps(stock), flush=True)
            run_test(args, address, stock, password, authorization, root)
        finally:
            subprocess.run(["docker", "stop", container], stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    main()
