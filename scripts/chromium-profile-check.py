#!/usr/bin/env python3
"""AB-03. Prove explicit Chromium launch and storage isolation with the shared AB-01 watchdog."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import runpy
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--bin", type=Path, required=True)
parser.add_argument("--chromium", type=Path, required=True)
parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
args = parser.parse_args()
suite = runpy.run_path(str(Path(__file__).with_name("agent-browser-check.py")))
check, until = suite["check"], suite["until"]
users = plistlib.loads(subprocess.check_output(["ioreg", "-a", "-n", "Root", "-d", "1"], timeout=4))
check(any(u.get("kCGSSessionOnConsoleKey") and not u.get("CGSSessionScreenIsLocked")
          for u in users["IOConsoleUsers"]), "desktop locked")
runtime = args.chromium.resolve(strict=True)
check(runtime.name == "Chromium" and os.access(runtime, os.X_OK), "expected executable Chromium")
with (runtime.parents[1] / "Info.plist").open("rb") as stream:
    info = plistlib.load(stream)
# A development snapshot or the managed ungoogled-chromium runtime (scripts/chromium_runtime.py).
BUNDLES = ("org.chromium.Chromium", "io.ungoogled-software.ungoogled-chromium")
check(info["CFBundleIdentifier"] in BUNDLES, "expected standalone Chromium")

with suite["isolated"](args) as (exe, env, owned), suite["site"](args.root) as (urls, counts):
    def cli(*words, expected=0):
        run = subprocess.run([exe, *words], env=env, timeout=20, capture_output=True, text=True)
        check(run.returncode == expected, f"{words[0]} exited {run.returncode}: {run.stderr[:240]}")
        return run.stdout.strip()

    def stop():
        cli("daemon", "stop")
        until(lambda: not owned())

    def browsers():
        return [line for line in owned().values() if "--user-data-dir=" in line and "--type=" not in line]

    # The daemon inherits the browser path once. Restart after the missing-path case.
    env["BROWSERHUB_AUTOMATED_CHROME"] = str(Path(env["HOME"]) / "absent")
    missing = json.loads(cli("session", "open", "--json", expected=9))
    check(missing["error"]["code"] == "browser_not_found" and not browsers(), "unexpected fallback")
    stop()
    print("Missing executable refused before launch")
    env["BROWSERHUB_AUTOMATED_CHROME"] = str(runtime)

    def visit(profile, expected, write=None):
        cli("session", "open", *(["--profile", profile] if profile else []))
        active = browsers()
        check(len(active) == 1 and active[0].startswith(str(runtime) + " ")
              and "--load-extension" not in active[0] and "--headless" in active[0], "unexpected runtime")
        cli("open", urls[0] + "/draft")
        read = "[localStorage.getItem('probe')||'',document.cookie].join('|')"
        observed = cli("eval", read)
        check(observed == (f"{expected}|marker={expected}" if expected else "|"), "marker mismatch")
        if write:
            cli("storage", "set", "probe", write)
            cli("eval", f"document.cookie='marker={write}; Max-Age=3600; Path=/'")
            check(cli("eval", read) == f"{write}|marker={write}", "marker not set")
        cli("session", "close")
        until(lambda: not browsers())
        print(profile or "temporary", "retained" if expected else "empty")

    visit("alpha", "", "a")
    visit("beta", "", "b")
    visit(None, "", "ephemeral")
    visit(None, "")
    stop()
    visit("alpha", "a")
    visit("beta", "b")
    stop()
print("PASS Chromium", info["CFBundleShortVersionString"], "cookie and local storage profiles")
