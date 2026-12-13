#!/usr/bin/env python3
"""Seed the named synthetic PNG onto a disposable simulator's local Files provider."""

from pathlib import Path
import plistlib
import runpy
import subprocess
import sys


def main():
    simulator, fixture = sys.argv[1:]
    container = Path(subprocess.check_output(
        ["xcrun", "simctl", "get_app_container", simulator, "com.apple.DocumentsApp", "data"],
        text=True,
    ).strip())
    if simulator not in container.parts:
        raise SystemExit("Select the disposable simulator by UUID.")
    for metadata in (container.parents[2] / "Shared" / "AppGroup").glob("*/.com.apple.mobile_container_manager.metadata.plist"):
        identifier = plistlib.loads(metadata.read_bytes()).get("MCMMetadataIdentifier")
        if identifier == "group.com.apple.FileProvider.LocalStorage":
            folder = metadata.parent / "File Provider Storage" / "Moonfin Test Attachments"
            folder.mkdir(exist_ok=True)
            break
    else:
        raise SystemExit("Open Files once to initialize local storage on the disposable simulator.")
    sample = runpy.run_path(fixture)
    target = folder / sample["FILE_NAME"]
    data = sample["UPLOAD_PNG"]
    if target.exists():
        if target.read_bytes() != data:
            raise SystemExit("The fixture path already contains different data.")
    else:
        with target.open("xb") as output:
            output.write(data)
    print("On My iPhone / Moonfin Test Attachments / MoonfinSplashFixture.png")


if __name__ == "__main__":
    main()
