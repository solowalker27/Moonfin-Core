#!/usr/bin/env python3
"""Run the signed iPhone game tests with a synthetic Moonbase server and libretro core."""
import argparse
import os
from pathlib import Path
import platform
import plistlib
import subprocess
from tempfile import TemporaryDirectory, mkdtemp


ROOT = Path(__file__).resolve().parents[2]


def build_fixture_core(directory, core="fceumm"):
    name = f"{core}_libretro"
    framework = directory / f"{name}.framework"
    framework.mkdir()
    binary = framework / name
    subprocess.run([
        "xcrun", "--sdk", "iphonesimulator", "clang", "-target", f"{platform.machine()}-apple-ios26.0-simulator",
        "-dynamiclib", "-DMOONFIN_TRACE_TOUCH_INPUT", f"-Wl,-install_name,@rpath/{framework.name}/{name}",
        str(ROOT / "native/libretro_host/test/stub_core.c"), "-o", str(binary),
    ], check=True)
    with (framework / "Info.plist").open("wb") as plist:
        plistlib.dump({
            "CFBundleExecutable": name,
            "CFBundleIdentifier": f"org.moonfin.native.stub-game-core.{core.replace('_', '-')}",
            "CFBundlePackageType": "FMWK",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "CFBundleSupportedPlatforms": ["iPhoneSimulator"],
        }, plist)
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", str(framework)], check=True)
    return binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("simulator_id", help="iPhone simulator UUID from xcrun simctl list devices available")
    args = parser.parse_args()
    results = Path(mkdtemp(prefix="moonfin-games-results-"))
    with TemporaryDirectory(prefix="moonfin-games-fixture-") as work:
        directory = Path(work)
        binary = build_fixture_core(directory)
        build_fixture_core(directory, core="pcsx_rearmed")
        fixture = subprocess.Popen([
            "python3", str(ROOT / "native-apple/Integration/run-moonbase-games-fixture.py"),
        ], stdout=subprocess.PIPE, text=True)
        try:
            name, _, address = fixture.stdout.readline().strip().partition("=")
            if name != "MOONFIN_GAMES_FIXTURE_URL" or not address.startswith("http://127.0.0.1:"):
                raise RuntimeError("The local Moonbase Games fixture failed to start.")
            environment = dict(os.environ, TEST_RUNNER_MOONFIN_GAMES_FIXTURE_URL=address,
                TEST_RUNNER_MOONFIN_GAME_TEST_CORE=str(binary), TEST_RUNNER_MOONFIN_GAME_UI_FIXTURE="1")
            result = results / "Games.xcresult"
            print(f"XCTest results: {result}", flush=True)
            subprocess.run([
                "xcodebuild", "-project", "native-apple/MoonfinNative.xcodeproj", "-scheme", "MoonfinNative",
                "-destination", f"platform=iOS Simulator,id={args.simulator_id}", "-parallel-testing-enabled", "NO",
                "-derivedDataPath", str(directory / "DerivedData"), "-resultBundlePath", str(result),
                "-only-testing:MoonfinNativeTests/NativeGamePlaybackTests",
                "-only-testing:MoonfinNativeTests/NativeGameControllerStartTests",
                "-only-testing:MoonfinNativeTests/NativeGameControllerPresetTests",
                "-only-testing:MoonfinNativeTests/NativeTouchGameLayoutTests",
                "-only-testing:MoonfinNativeTests/NativeTouchGameInputTests",
                "-only-testing:MoonfinNativeTests/NativeGameAnalogTests",
                "-only-testing:MoonfinNativeTests/NativeGameSaveTests",
                "-only-testing:MoonfinNativeTests/NativeGameContentTests",
                "-only-testing:MoonfinNativeTests/NativeGameDiskTests",
                "-only-testing:MoonfinNativeTests/NativeGameResumeTests",
                "-only-testing:MoonfinNativeTests/NativeGameAutosaveTests",
                "-only-testing:MoonfinNativeTests/NativeGameCoreSettingsTests",
                "-only-testing:MoonfinNativeTests/MoonbaseRelatedGamesTests",
                "-only-testing:MoonfinNativeTests/HomeGameShelvesTests",
                "-only-testing:MoonfinNativeTests/NativeGameDownloadsTests",
                "-only-testing:MoonfinNativeTests/NativeLocalizationTests",
                "-only-testing:MoonfinNativeUITests/MoonbaseGamesUITests/testPlaysAndClosesAGameWithTheBundledFixtureCore",
                "-only-testing:MoonfinNativeUITests/MoonbaseGamesUITests/testControllerMappingSheet",
                "-only-testing:MoonfinNativeUITests/MoonbaseGamesUITests/testNativeTouchPadResizesAroundTheGameOnRotation",
                "-only-testing:MoonfinNativeUITests/MoonbaseGamesUITests/testSlidingBetweenNativeTouchButtonsReachesTheCore",
                "-only-testing:MoonfinNativeUITests/MoonbaseGamesUITests/testPlayStationDualShockMovesBothSticksAndReleasesThem",
                "-only-testing:MoonfinNativeUITests/MoonbaseGamesUITests/testGameCoreSettingsPersistAcrossSessions",
                "-only-testing:MoonfinNativeUITests/MoonbaseGamesUITests/testRestartsWithCoreSettingsAndResetsThemToTheirSavedDefaults",
                "-only-testing:MoonfinNativeUITests/MoonbaseGamesUITests/testOpensARelatedGamesFullDetailsAndReturnsToTheOriginalGame",
                "-only-testing:MoonfinNativeUITests/MoonbaseGamesUITests/testPlayingAGamePopulatesDownloadedGamesAndAllowsRemoval",
                "-only-testing:MoonfinNativeUITests/MoonbaseGamesUITests/testSpanishGameActionsUseTranslationsBeforeAndAfterAutosave",
                "-only-testing:MoonfinNativeUITests/HomeGameShelvesUITests",
                f"MOONFIN_GAME_TEST_FRAMEWORKS={directory}", "test",
            ], check=True, cwd=ROOT, env=environment)
        finally:
            fixture.terminate()
            fixture.wait()


if __name__ == "__main__":
    main()
