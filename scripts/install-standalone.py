#!/usr/bin/env python3
"""Install a verified standalone CLI locally. Switch by release ID to roll back."""

import argparse
import fcntl
import hashlib
import json
import os
import platform
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True
import chromium_runtime  # noqa: E402


def require(condition, reason):
    if not condition:
        raise SystemExit(reason)


def digest(path):
    with path.open("rb") as stream:
        return hashlib.sha256(stream.read()).hexdigest()


def wrapper(chromium, release_id, default="chromium"):
    return f"""#!/bin/sh
set -eu
root="$HOME/.local/share/browserhub"
release="$root/releases/{release_id}"
export BROWSERHUB_HOME="$root/state"
export BROWSERHUB_AUTOMATED_CHROME={shlex.quote(chromium)}
export BROWSERHUB_DEFAULT_BACKEND="${{BROWSERHUB_DEFAULT_BACKEND:-{default}}}"
exec "$release/libexec/browserctl" "$@"
"""


def check(folder, release_id):
    record = (folder / "release.json").read_bytes()
    require(hashlib.sha256(record).hexdigest() == release_id, "Release record changed")
    info = json.loads(record)
    runtime = Path(info["chromium"])
    for exe, checksum in (
        (folder / "libexec/browserctl", info["cli_sha256"]),
        (runtime, info["chromium_sha256"]),
    ):
        require(
            not exe.is_symlink() and exe.is_file() and os.access(exe, os.X_OK), f"Missing executable: {exe}"
        )
        require(digest(exe) == checksum, f"Checksum mismatch: {exe}")
    default = info.get("default_backend", "required")
    require(default in ("chromium", "required"), "Invalid launcher default")
    if "runtime_tag" in info:
        chromium_runtime.verify(runtime.parents[2], info["runtime_tag"], platform.machine())
    launcher = folder / "browserctl"
    require(
        not launcher.is_symlink()
        and os.access(launcher, os.X_OK)
        and launcher.read_text() == wrapper(str(runtime), release_id, default),
        "Unexpected launcher",
    )
    return info


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--binary", type=Path, help="Standalone browserctl (not inside an app bundle)")
    action.add_argument(
        "--update-runtime",
        action="store_true",
        help="Update the installed CLI's managed Chromium without changing the CLI",
    )
    action.add_argument("--activate", help="Previously installed release ID")
    parser.add_argument("--sha256", help="Expected binary checksum from a trusted source")
    source = parser.add_mutually_exclusive_group()
    source.add_argument(
        "--managed", action="store_true", help="Switch a manually pinned browser to managed updates"
    )
    source.add_argument("--chromium", type=Path, help="Executable inside the provisioned Chromium.app")
    args = parser.parse_args()
    require(
        args.binary or not (args.sha256 or args.chromium or args.managed),
        "Only --binary takes --sha256, --managed or --chromium",
    )
    os.umask(0o077)
    root = Path.home() / ".local/share/browserhub"
    state = root / "state"
    versions = root / "releases"
    active = root / "bin"
    require(len(os.fsencode(state / "daemon.sock")) < 104, "BrowserHub socket path too long")
    for folder in (root, versions, state):
        require(not folder.is_symlink(), f"Refusing a linked folder: {folder}")
        folder.mkdir(parents=True, exist_ok=True)
        meta = folder.stat()
        require(meta.st_uid == os.getuid() and not meta.st_mode & 0o022, f"Unsafe directory: {folder}")
    require(not (state / "daemon.lock").is_symlink(), "Unexpected linked daemon lock")
    with (state / "daemon.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit("Standalone daemon is active. Close sessions and stop it before switching.")
        old = None
        if active.is_symlink():
            old = os.readlink(active)
            require(re.fullmatch(r"releases/[0-9a-f]{64}", old), "Unmanaged bin link")
        else:
            require(not active.exists(), "Refusing to replace an existing bin directory")
        with tempfile.TemporaryDirectory(dir=root) as staging:
            staged = Path(staging)
            if args.binary or args.update_runtime:
                previous = None
                if old and not args.chromium:
                    prior = root / old
                    require(not prior.is_symlink(), "Linked release")
                    previous = check(prior, prior.name)
                    if not previous.get("runtime_tag") and not args.managed:
                        args.chromium = Path(previous["chromium"])
                if args.update_runtime:
                    require(previous and previous.get("runtime_tag"), "No automatically managed runtime")
                    args.binary = prior / "libexec/browserctl"
                    args.sha256 = previous["cli_sha256"]
                require(args.sha256, "Provide --sha256")
                binary = args.binary.resolve(strict=True)
                require(not any(d.suffix == ".app" for d in binary.parents), "Use the standalone build")
                require(digest(binary) == args.sha256, "CLI checksum mismatch")
                if args.chromium:
                    runtime, tag = args.chromium.resolve(strict=True), None
                else:
                    runtime, tag = chromium_runtime.install(root, previous and previous.get("runtime_tag"))
                require(
                    runtime.parts[-4:] == ("Chromium.app", "Contents", "MacOS", "Chromium"),
                    "Expected the provisioned Chromium executable",
                )
                info = dict(
                    chromium=str(runtime),
                    chromium_sha256=digest(runtime),
                    cli_sha256=args.sha256,
                    default_backend="chromium",
                )
                if tag:
                    info["runtime_tag"] = tag
                record = json.dumps(info, sort_keys=True).encode()
                release_id = hashlib.sha256(record).hexdigest()
                new = staged / "new"
                (new / "libexec").mkdir(parents=True)
                shutil.copy2(binary, new / "libexec/browserctl")
                (new / "release.json").write_bytes(record)
                (new / "browserctl").write_text(wrapper(str(runtime), release_id))
                (new / "browserctl").chmod(0o700)
                check(new, release_id)
                if not (versions / release_id).exists():
                    new.rename(versions / release_id)
            else:
                release_id = args.activate
                require(re.fullmatch(r"[0-9a-f]{64}", release_id), "Invalid release ID")
            selected = versions / release_id
            require(selected.is_dir() and not selected.is_symlink(), "Unknown release")
            check(selected, release_id)
            switch = staged / "bin"
            switch.symlink_to(Path("releases") / release_id)
            os.replace(switch, active)
    print(json.dumps({"active": release_id, "previous": Path(old).name if old else None}))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError) as exc:
        sys.exit(f"Installation failed before activation: {exc}")
