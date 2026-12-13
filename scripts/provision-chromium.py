#!/usr/bin/env python3
"""Install a verified local macOS Chromium ZIP alongside other immutable versions."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import tempfile
import zipfile

# Only for isolated fixture runs. This upstream development build is linker-signed.
SNAPSHOT = ("161.0.8217.0", "fff3aa15a23b2ad472f03cb2c357e002ba7dd4e20d51702dcb31487294c093c2")
APP = Path("chrome-mac/Chromium.app")
BINARY = APP / "Contents/MacOS/Chromium"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(stream):
    h = hashlib.sha256()
    for data in iter(lambda: stream.read(1024 * 1024), b""):
        h.update(data)
    return h.hexdigest()


def validate_archive(archive):
    # Reject links used as parent directories and entries outside the bundle before ditto runs.
    names = set()
    links = set()
    for entry in archive.infolist():
        path = Path(entry.filename)
        require(path.is_relative_to(APP) and ".." not in path.parts and path not in names,
                "invalid archive path")
        names.add(path)
        if stat.S_ISLNK(entry.external_attr >> 16):
            links.add(path)
            link = Path(os.fsdecode(archive.read(entry)))
            require(not link.is_absolute() and ".." not in link.parts, "unsafe archive link")
    require(not any(links.intersection(path.parents) for path in names), "linked parent directory")


def check_tree(folder, archive):
    expected = set()
    for entry in archive.infolist():
        name = Path(entry.filename)
        expected.add(name)
        target = folder / name
        kind = entry.external_attr >> 16
        if stat.S_ISLNK(kind):
            require(target.is_symlink() and os.fsencode(os.readlink(target)) == archive.read(entry)
                    and target.resolve(strict=True).is_relative_to(folder / APP), "invalid bundle link")
        elif entry.is_dir():
            require(not target.is_symlink() and target.is_dir(), "missing directory")
        else:
            require(not target.is_symlink() and target.is_file(), "missing file")
            with target.open("rb") as installed, archive.open(entry) as source:
                require(digest(installed) == digest(source), "file differs from pinned archive")
    actual = {path.relative_to(folder) for path in (folder / APP).rglob("*")}
    require(actual == expected - {APP}, "unexpected bundle entries")


def provision(args):
    require(args.archive.is_file(), "expected a local ZIP file")
    require(re.fullmatch(r"[0-9a-f]{64}", args.sha256), "expected lowercase SHA-256")
    require(re.fullmatch(r"[0-9]+(\.[0-9]+){3}", args.version), "expected four numeric version parts")
    if args.fixture_snapshot:
        require((args.version, args.sha256) == SNAPSHOT, "fixture pin mismatch")
        print("Development snapshot only. No publisher signature assurance.", file=sys.stderr)
    root = args.root.expanduser()
    root.mkdir(parents=True, mode=0o700, exist_ok=True)
    require(not root.is_symlink() and root.stat().st_uid == os.getuid()
            and not root.stat().st_mode & 0o022, "unsafe installation directory")
    root = root.resolve()
    require(not any(ord(c) < 32 for c in str(root)), "invalid installation path")
    dest = root / f"{args.version}-{args.sha256}"
    require(not dest.is_symlink(), "refusing linked destination")
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        tmp = Path(tmp)
        # ditto preserves macOS metadata, including quarantine, on this private copy.
        payload = tmp / "source.zip"
        subprocess.run(["/usr/bin/ditto", args.archive.resolve(strict=True), payload], check=True)
        with payload.open("rb") as stream:
            require(digest(stream) == args.sha256, "archive SHA-256 mismatch")
        fresh = not dest.exists()
        folder = tmp / "install" if fresh else dest
        with zipfile.ZipFile(payload) as archive:
            validate_archive(archive)
            if fresh:
                subprocess.run(["/usr/bin/ditto", "-x", "-k", payload, folder], check=True)
            require(not (folder / "chrome-mac").is_symlink(), "invalid bundle directory")
            check_tree(folder, archive)
        with (folder / APP / "Contents/Info.plist").open("rb") as stream:
            info = plistlib.load(stream)
        require(info.get("CFBundleIdentifier") == "org.chromium.Chromium"
                and info.get("CFBundleShortVersionString") == args.version
                and info.get("CFBundleExecutable") == "Chromium"
                and os.access(folder / BINARY, os.X_OK), "Chromium identity or version mismatch")
        if not args.fixture_snapshot:
            subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "--deep", folder / APP], check=True)
            subprocess.run(["/usr/sbin/spctl", "-a", "-t", "execute", folder / APP], check=True)
        lock = folder / "runtime.json"
        record = dict(version=args.version, sha256=args.sha256, executable=str(BINARY),
                      fixtureOnly=args.fixture_snapshot)
        if fresh:
            lock.write_text(json.dumps(record, indent=2) + "\n")
            os.rename(folder, dest)
        else:
            require(not lock.is_symlink() and json.loads(lock.read_text()) == record, "runtime lock mismatch")
    print(dest / BINARY)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--sha256", required=True)
    parser.add_argument("--fixture-snapshot", action="store_true",
                        help="allow only the known upstream test snapshot for local development")
    try:
        provision(parser.parse_args())
    except (ValueError, OSError, subprocess.CalledProcessError, zipfile.BadZipFile) as exc:
        sys.exit(f"Chromium provisioning failed: {exc}")
