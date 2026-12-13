"""Resolve and install notarized Chromium for the standalone macOS launcher."""

import hashlib
import json
import os
import platform
import plistlib
import re
import subprocess
import tempfile
from pathlib import Path

REPO = "ungoogled-software/ungoogled-chromium-macos"
LATEST = f"https://api.github.com/repos/{REPO}/releases/latest"
IDENTIFIER = "io.ungoogled-software.ungoogled-chromium"
REQUIREMENT = (
    f'anchor apple generic and identifier "{IDENTIFIER}" and certificate leaf[subject.OU] = "B9A88FL5XJ"'
)
MINIMUM = "159.0.8154.58-1.1"


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def run(*command, timeout=90):
    subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, check=True, timeout=timeout)


def download(url, target, limit):
    run(
        "/usr/bin/curl",
        "-q",
        "--proto",
        "=https",
        "--proto-redir",
        "=https",
        "--max-redirs",
        "4",
        "--max-time",
        "240",
        "--connect-timeout",
        "15",
        "--max-filesize",
        str(limit),
        "-fsSL",
        "--output",
        target,
        url,
        timeout=250,
    )


def version(tag):
    require(
        isinstance(tag, str) and re.fullmatch(r"[0-9]+(?:\.[0-9]+){3}-[0-9]+\.[0-9]+", tag),
        "Invalid Chromium release tag",
    )
    return tuple(map(int, re.split(r"[.-]", tag)))


def select(release, arch, previous):
    require(arch in ("arm64", "x86_64"), "Unsupported Mac architecture")
    require(not release["draft"] and not release["prerelease"], "Expected a stable release")
    tag = release["tag_name"]
    require(
        version(tag) >= max(version(MINIMUM), version(previous or MINIMUM)), "Refusing automatic downgrade"
    )
    name = f"ungoogled-chromium_{tag}_{arch}-macos.dmg"
    url = f"https://github.com/{REPO}/releases/download/{tag}/{name}"
    matches = [a for a in release["assets"] if a["name"] == name]
    require(len(matches) == 1, f"Expected one release asset named {name}, found {len(matches)}")
    asset = matches[0]
    require(asset["browser_download_url"] == url, "Unexpected download URL")
    require(re.fullmatch(r"sha256:[a-f0-9]{64}", asset["digest"] or ""), "Missing SHA-256")
    require(0 < asset["size"] <= 512 * 1024 * 1024, "Unexpected image size")
    return tag, url, asset["digest"][7:], asset["size"]


def verify(app, tag, arch):
    binary = app / "Contents/MacOS/Chromium"
    require(
        not app.is_symlink() and binary.resolve(strict=True) == binary and os.access(binary, os.X_OK),
        "Invalid Chromium executable path",
    )
    with (app / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    require(
        info["CFBundleIdentifier"] == IDENTIFIER
        and info["CFBundleExecutable"] == "Chromium"
        and info["CFBundleShortVersionString"] == tag.split("-")[0],
        "Unexpected browser identity",
    )
    run("/usr/bin/lipo", binary, "-verify_arch", arch)
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", "-R=" + REQUIREMENT, app)
    run("/usr/sbin/spctl", "-a", "-t", "execute", app)
    return binary


def extract(image, staging):
    mount = staging / "mount"
    mount.mkdir()
    app = staging / "Chromium.app"
    try:
        if int(platform.mac_ver()[0].split(".")[0]) >= 27:
            run(
                "/usr/sbin/diskutil",
                "image",
                "attach",
                "--readOnly",
                "--nobrowse",
                "--mountPoint",
                mount,
                image,
            )
        else:
            run(
                "/usr/bin/hdiutil",
                "attach",
                "-readonly",
                "-nobrowse",
                "-noautoopen",
                "-mountpoint",
                mount,
                image,
            )
        source = mount / app.name
        require(source.is_dir() and not source.is_symlink(), "Missing Chromium.app")
        run("/usr/bin/ditto", source, app)
    finally:
        if os.path.ismount(mount):
            run("/usr/sbin/diskutil", "eject", mount)
    # The HFS image carries FinderInfo on nested helpers. Keep quarantine and all signing data.
    run("/usr/bin/xattr", "-r", "-s", "-d", "com.apple.FinderInfo", app)
    return app


def install(root, previous=None):
    directory = root.resolve() / "runtimes"
    directory.mkdir(mode=0o700, exist_ok=True)
    require(
        not directory.is_symlink()
        and directory.stat().st_uid == os.getuid()
        and not directory.stat().st_mode & 0o022,
        "Unsafe runtime directory",
    )
    arch = platform.machine()
    with tempfile.TemporaryDirectory(dir=directory) as tmp:
        staging = Path(tmp)
        meta = staging / "release.json"
        download(LATEST, meta, 1024 * 1024)
        tag, url, checksum, size = select(json.loads(meta.read_bytes()), arch, previous)
        folder = directory / f"{tag}-{arch}-{checksum}"
        require(not folder.is_symlink(), "Linked runtime directory")
        if not folder.exists():
            image = staging / "chromium.dmg"
            download(url, image, size)
            require(image.stat().st_size == size, "Incomplete runtime download")
            digest = hashlib.sha256()
            with image.open("rb") as stream:
                for block in iter(lambda: stream.read(1024 * 1024), b""):
                    digest.update(block)
            require(digest.hexdigest() == checksum, "Runtime SHA-256 mismatch")
            app = extract(image, staging)
            verify(app, tag, arch)
            payload = staging / "payload"
            payload.mkdir()
            app.rename(payload / app.name)
            payload.rename(folder)
        return verify(folder / "Chromium.app", tag, arch), tag
