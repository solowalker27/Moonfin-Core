#!/usr/bin/env python3
"""Install the existing synthetic chat PNG in a disposable simulator's Files provider."""
from pathlib import Path
import plistlib
import runpy
import subprocess
import sys


def main():
    simulator, fixture = sys.argv[1:]
    raw_container = subprocess.check_output(
        ["xcrun", "simctl", "get_app_container", simulator, "com.apple.DocumentsApp", "data"],
        text=True,
    ).strip()
    container = Path(raw_container)
    if simulator not in container.parts:
        raise SystemExit("Select the disposable simulator by UUID.")
    folders = container.parents[2] / "Shared" / "AppGroup"
    for metadata in folders.glob("*/.com.apple.mobile_container_manager.metadata.plist"):
        if plistlib.loads(metadata.read_bytes()).get("MCMMetadataIdentifier") == "group.com.apple.FileProvider.LocalStorage":
            target_folder = metadata.parent / "File Provider Storage" / "Moonfin Test Attachments"
            target_folder.mkdir(exist_ok=True)
            break
    else:
        raise SystemExit("The simulator's local Files provider has not been initialized.")

    image = runpy.run_path(fixture)["PHOTO_COMPOSE_PNG"]
    if len(image) != 129 or not image.startswith(b"\x89PNG"):
        raise SystemExit("Unexpected image fixture.")
    target = target_folder / "MoonfinChatFixture.png"
    if target.exists():
        if target.read_bytes() != image:
            raise SystemExit("The fixture path already contains different data.")
    else:
        with target.open("xb") as output:
            output.write(image)
    print("On My iPhone / Moonfin Test Attachments / MoonfinChatFixture.png")


if __name__ == "__main__":
    main()
