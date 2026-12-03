#!/usr/bin/env python3
"""Prepare the opt-in iOS Aether project from verified upstream artifacts."""

from concurrent.futures import ThreadPoolExecutor
from difflib import unified_diff
from hashlib import sha256
from pathlib import Path, PurePosixPath
import fcntl
import plistlib
import re
import shutil
import subprocess
import tarfile
from tempfile import TemporaryDirectory
from urllib.request import Request, urlopen


HERE = Path(__file__).resolve().parent
APPLE = HERE.parent
BUILD = APPLE / ".build"
CACHE = BUILD / "aether"
SLICES = {"ios-arm64", "ios-arm64_x86_64-simulator"}
AETHER = (
    "RadicalMuffinMan/AetherEngine",
    "34f149ba2dd483f490dca13a5a3027d58a9956f5",
    "Package.swift",
    "e9de0936d4e2f16342d3dec82638d7aea2dc3be741008771acfcf6d7fa5db3b2",
)
FFMPEG = (
    "superuser404notfound/FFmpegBuild",
    "2ff2238f6b65d7686e71c8aa9e45fa4e26f33e1d",
    "BUILD-INFO.txt",
    "2d0f1d97368cbb7e7ddca09723fd6d8105243c68eec122fc73c3dfa80235c56d",
)
DOVI = (
    "superuser404notfound/LibDovi",
    "caff700968700467c089a3f38c8b4180620518b5",
    "BUILD-INFO.txt",
    "aa381036fa51db99e9cc465eff734f83f9b1916005c795f8447d1387012fe0bf",
)
DOVI_SOURCE = "https://raw.githubusercontent.com/quietvoid/dovi_tool/d1abe0e27ff2c7ab3339614d06db9f8a058af6b2/dolby_vision/LICENSE"
AETHER_LICENSE_SHA = "18100902a54f56b75111b14242769c1671ecc1995376f8dbcc3e2e026ddbea9d"
AETHER_SOURCE_SHA = "553583c12f4f2ca0ea9516595ffd19261c324458457cb1eef5feb7c298d38a02"
DOVI_LICENSE_SHA = "e9d76c149b1176de4aa0202cfb6a4a266a0c4cb71959f429d670c3a857f95e52"
FRAMEWORK_TREES = {
    "FFmpegBuild": "d1e5fa477b780356535b8db55c9e16ad0446530927e3117800a9db2b5b537287",
    "LibDovi": "ea37d197e14d3e17bde7894b6efcb03ecae5e5b5a40700a70d9c72d2c35160c9",
}


def download(url):
    return urlopen(Request(url, headers={"User-Agent": "Moonfin-Aether-Build"}), timeout=60)


def file_hash(path):
    digest = sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest


def tree_hash(directory):
    digest = sha256()
    for path in sorted(file for file in directory.rglob("*") if file.is_file()):
        digest.update(path.relative_to(directory).as_posix().encode() + b"\0" + file_hash(path).digest())
    return digest.hexdigest()


def verify_digest(path, expected):
    if file_hash(path).hexdigest() != expected:
        raise ValueError(f"SHA-256 mismatch for {path.name}")


def includes(package, path):
    name = str(path)
    if name in {"LICENSE", "Package.swift", "BUILD-INFO.txt", "docs/licensing.md"}:
        return True
    if package == "AetherEngine":
        return name.startswith("Sources/AetherEngine/")
    if name.startswith(("LICENSES/", "Sources/AetherFFmpegBuild/")):
        return True
    if ".xcframework/" not in name:
        return False
    return name.endswith(".xcframework/Info.plist") or bool(SLICES.intersection(path.parts))


def unpack(pin, target):
    repo, revision, digest_file, digest = pin
    package = repo.rsplit("/", 1)[1]
    folder = target / package
    url = f"https://codeload.github.com/{repo}/tar.gz/{revision}"
    with download(url) as source, tarfile.open(fileobj=source, mode="r|gz") as archive:
        for entry in archive:
            path = PurePosixPath(*PurePosixPath(entry.name).parts[1:])
            if not entry.isfile() or path.is_absolute() or ".." in path.parts or not includes(package, path):
                continue
            destination = folder.joinpath(*path.parts)
            destination.parent.mkdir(parents=True, exist_ok=True)
            with archive.extractfile(entry) as data, destination.open("wb") as output:
                shutil.copyfileobj(data, output)
    verify_digest(folder / digest_file, digest)


def manifest_patch(source, modified):
    return "diff --git a/Package.swift b/Package.swift\n" + "".join(unified_diff(
        source.splitlines(keepends=True), modified.splitlines(keepends=True), "a/Package.swift", "b/Package.swift"
    ))


def opt_out_fel(source):
    changed = source.replace('.default(enabledTraits: ["DolbyVisionFelCurves"]),', '.default(enabledTraits: []),')
    changed = changed.replace(
        '            // Xcode builds a package without its traits, so the curve fold is defined here.\n'
        '            swiftSettings: [.define("DolbyVisionFelCurves")],\n', "",
    )
    if manifest_patch(source, changed) != (HERE / "aether-disable-fel.patch").read_text():
        raise ValueError("The AetherEngine manifest no longer matches the checked-in FEL opt-out.")
    return changed


def ios_core_manifest(source):
    source = opt_out_fel(source)
    products = source.index("    products:")
    traits = source.index("    traits:")
    dependencies = source.index("    dependencies:")
    targets = source.index("\n    targets: [") + 1
    smb = source.index('        .target(\n            name: "AetherEngineSMB"')
    core = "".join(line for line in source[targets:smb].splitlines(keepends=True) if 'package: "LibTrueHD"' not in line)
    return (
        source[:products]
        + '    products: [.library(name: "AetherEngine", targets: ["AetherEngine"])],\n'
        + source[traits:dependencies]
        + '    dependencies: [.package(path: "../FFmpegBuild"), .package(path: "../LibDovi")],\n'
        + core
        + "    ]\n)\n"
    )


def framework_entries(package):
    return sorted(package.glob("**/*.xcframework/Info.plist"))


def restrict_frameworks(package):
    for index in framework_entries(package):
        data = plistlib.loads(index.read_bytes())
        data["AvailableLibraries"] = [item for item in data["AvailableLibraries"] if item["LibraryIdentifier"] in SLICES]
        index.write_bytes(plistlib.dumps(data))


def verify_frameworks(package, expected_framework_count):
    record = package / "BUILD-INFO.txt"
    hashes = dict((path, digest) for digest, path in re.findall(r"^([0-9a-f]{64})\s+(.+)$", record.read_text(), re.MULTILINE))
    indexes = framework_entries(package)
    if len(indexes) != expected_framework_count:
        raise ValueError(f"Missing official {package.name} framework indexes.")
    for index in indexes:
        entries = plistlib.loads(index.read_bytes())["AvailableLibraries"]
        if {item["LibraryIdentifier"] for item in entries} != SLICES:
            raise ValueError(f"Missing iOS slices in {index.parent.name}.")
        for entry in entries:
            library = index.parent / entry["LibraryIdentifier"] / entry["LibraryPath"]
            binary = library / library.stem if library.suffix == ".framework" else library
            relative = binary.relative_to(package).as_posix()
            if relative not in hashes:
                raise ValueError(f"No official checksum for {relative}.")
            verify_digest(binary, hashes[relative])


def expected_notices(target):
    copies = [
        (APPLE.parent / "LICENSE", "GPL-3.0.txt"),
        (target / "AetherEngine/LICENSE", "AetherEngine.txt"),
        (target / "LibDovi/LICENSE", "LibDovi-Packaging.txt"),
        (target / "FFmpegBuild/BUILD-INFO.txt", "FFmpegBuild-Build-Info.txt"),
        (target / "LibDovi/BUILD-INFO.txt", "LibDovi-Build-Info.txt"),
        (HERE / "aether-disable-fel.patch", "AetherEngine-FEL-Opt-Out.patch"),
    ]
    for name in ("LGPL-2.1.txt", "dav1d.BSD-2-Clause.txt", "zimg.WTFPL.txt", "libzvbi-ure.MIT.txt"):
        copies.append((target / "FFmpegBuild/LICENSES" / name, f"FFmpegBuild-{name}"))
    return copies


def stage_notices(target):
    destination = target / "Notices"
    destination.mkdir()
    for source, name in expected_notices(target):
        shutil.copyfile(source, destination / name)
    with download(DOVI_SOURCE) as notice, (destination / "quietvoid-libdovi-MIT.txt").open("wb") as output:
        shutil.copyfileobj(notice, output)
    (destination / "Sources.md").write_text(source_links())
    (destination / "AetherEngine-iOS-Package.patch").write_text(local_manifest_patch(target))


def source_links():
    links = "\n".join(f"- [Exact {pin[0].rsplit('/', 1)[1]} source](https://github.com/{pin[0]}/tree/{pin[1]})"
                      for pin in (AETHER, FFMPEG, DOVI))
    return "# Compatibility playback source\n\n" + links + "\n- [quietvoid libdovi MIT license](" + DOVI_SOURCE + ")\n"


def local_manifest_patch(target):
    engine = target / "AetherEngine"
    return manifest_patch((engine / "Package.upstream.txt").read_text(), (engine / "Package.swift").read_text())


def verify(target):
    if tree_hash(target / "AetherEngine/Sources/AetherEngine") != AETHER_SOURCE_SHA:
        raise ValueError("The staged Aether source differs from the pinned revision.")
    verify_digest(target / "AetherEngine/LICENSE", AETHER_LICENSE_SHA)
    source = target / "AetherEngine/Package.upstream.txt"
    verify_digest(source, AETHER[3])
    if (target / "AetherEngine/Package.swift").read_text() != ios_core_manifest(source.read_text()):
        raise ValueError("The staged AetherEngine manifest changed.")
    for pin, count in ((FFMPEG, 9), (DOVI, 1)):
        package = target / pin[0].rsplit("/", 1)[1]
        verify_digest(package / pin[2], pin[3])
        verify_frameworks(package, count)
        if tree_hash(package) != FRAMEWORK_TREES[package.name]:
            raise ValueError(f"The staged {package.name} package differs from the pinned iOS files.")
    notices = target / "Notices"
    for expected, name in expected_notices(target):
        if (notices / name).read_bytes() != expected.read_bytes():
            raise ValueError(f"The staged {name} notice changed.")
    verify_digest(notices / "quietvoid-libdovi-MIT.txt", DOVI_LICENSE_SHA)
    if (notices / "Sources.md").read_text() != source_links():
        raise ValueError("The pinned Aether source references changed.")
    if (notices / "AetherEngine-iOS-Package.patch").read_text() != local_manifest_patch(target):
        raise ValueError("The staged AetherEngine manifest patch changed.")


def prepare():
    try:
        verify(CACHE)
    except (FileNotFoundError, ValueError):
        print("Staging pinned iOS compatibility dependencies.", flush=True)
        BUILD.mkdir(exist_ok=True)
        with TemporaryDirectory(prefix="stage-aether-", dir=BUILD) as work:
            temporary = Path(work)
            staged = temporary / "verified"
            with ThreadPoolExecutor(max_workers=3) as pool:
                list(pool.map(lambda pin: unpack(pin, staged), (AETHER, FFMPEG, DOVI)))
            manifest = staged / "AetherEngine/Package.swift"
            source = manifest.read_text()
            manifest.with_name("Package.upstream.txt").write_text(source)
            manifest.write_text(ios_core_manifest(source))
            for package in (staged / "FFmpegBuild", staged / "LibDovi"):
                restrict_frameworks(package)
            stage_notices(staged)
            verify(staged)
            previous = temporary / "previous"
            if CACHE.exists():
                CACHE.rename(previous)
            try:
                staged.rename(CACHE)
            except OSError:
                if previous.exists():
                    previous.rename(CACHE)
                raise
    print("Verified pinned AetherEngine source, iOS framework slices, and notices.")


if __name__ == "__main__":
    if shutil.which("xcodegen") is None:
        raise SystemExit("Install XcodeGen to generate the Aether compatibility project.")
    BUILD.mkdir(exist_ok=True)
    with (BUILD / "aether.lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        prepare()
        subprocess.run(["xcodegen", "generate", "--spec", str(APPLE / "project-aether.yml")], check=True)
