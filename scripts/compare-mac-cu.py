#!/usr/bin/env python3
"""Runs the same signals.html scenario and `page` timing with mac-cu 2.3.0 (`browser`, engine devtools) and BrowserHub
(`browserctl --batch`, engine devtools). Prints the signals of each and the median latency and output size of `page`.
Three tools: the installed mac-cu over MCP stdio, the 6965390 baseline from scripts/build-mac-cu-baseline.sh (the
installed one fails on macOS 27, see that script), and BrowserHub. All are optimized builds.

A watchdog thread enforces a deadline and a budget of one main Chrome per profile, and on failure or interruption
kills only the Chromes of the two devtools profiles (mac-cu's browser-profile and this run's BrowserHub profile).
Usage: scripts/compare-mac-cu.py --baseline /tmp/bh-baseline/mac-cu-baseline [--runs 30] [--deadline 300]
       [--only mac-cu|baseline|browserhub]
"""
import argparse, json, os, signal, statistics, subprocess, sys, tempfile, threading, time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PAGE = f"file://{ROOT}/Tests/Fixtures/signals.html"
STATIC = f"file://{ROOT}/Tests/Fixtures/page.html"
MAC_CU = Path.home() / "Library/Application Support/mac-cu/mac-cu.app/Contents/MacOS/mac-cu"
MAC_CU_PROFILE = Path.home() / "Library/Application Support/mac-cu/browser-profile"


class Interrupted(RuntimeError):
    pass


def profile_pids(profile):
    rows = subprocess.run(["pgrep", "-f", f"--user-data-dir={profile}"], capture_output=True, text=True).stdout.split()
    return [int(p) for p in rows]


def main_chromes(profile):
    out = []
    for pid in profile_pids(profile):
        comm = subprocess.run(["ps", "-o", "comm=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
        if comm.endswith("Google Chrome"):
            out.append(pid)
    return out


def kill_profile(profile):
    for _ in range(3):
        pids = profile_pids(profile)
        if not pids:
            return
        for sig in (signal.SIGSTOP, signal.SIGKILL):
            for pid in pids:
                try:
                    os.kill(pid, sig)
                except ProcessLookupError:
                    pass
        time.sleep(0.3)


class MacCU:
    name = "mac-cu 2.3.0"

    def __init__(self):
        self.p = subprocess.Popen([str(MAC_CU)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        self.id = 0
        self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "bh-compare", "version": "1"}})
        self.p.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n"); self.p.stdin.flush()

    def rpc(self, method, params):
        self.id += 1
        self.p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.id, "method": method, "params": params}) + "\n"); self.p.stdin.flush()
        while True:
            line = self.p.stdout.readline()
            if not line:
                raise RuntimeError("mac-cu closed its output")
            msg = json.loads(line)
            if msg.get("id") == self.id:
                return msg

    def call(self, args):
        args = dict(args, engine="devtools")
        r = self.rpc("tools/call", {"name": "browser", "arguments": args}).get("result", {})
        text = "".join(c.get("text", "") for c in r.get("content", []) if c.get("type") == "text")
        return (None, text) if r.get("isError") else (text, None)

    def close(self):
        self.p.stdin.close(); self.p.wait(timeout=5)


class Lines:
    """A tool that answers one JSON line per request line: browserctl --batch or the baseline."""

    def __init__(self, command, env):
        self.p = subprocess.Popen(command, env=dict(os.environ, **env),
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)

    def call(self, args):
        self.p.stdin.write(json.dumps(args) + "\n"); self.p.stdin.flush()
        r = json.loads(self.p.stdout.readline())
        return (r.get("text"), r.get("error"))

    def close(self):
        self.p.stdin.close(); self.p.wait(timeout=5)


def element(page, pattern):
    for line in page.splitlines():
        parts = line.split(" ", 1)
        if len(parts) == 2 and parts[0].isdigit() and parts[1].startswith(pattern):
            return int(parts[0])
    raise RuntimeError(f"no element {pattern} in page")


def scenario(tool, runs):
    out = {}
    ok, err = tool.call({"action": "open", "url": PAGE}); assert ok, err
    page, err = tool.call({"action": "page", "tree": "full"}); assert page, err
    name, go, covered = element(page, "input[text]"), element(page, 'button "Go"'), element(page, 'button "Covered"')
    out["fill"] = tool.call({"action": "fill", "element": name, "text": "Ada Lovelace"})
    out["click"] = tool.call({"action": "click", "element": go})
    out["covered click"] = tool.call({"action": "click", "element": covered})
    out["value"] = tool.call({"action": "js", "code": "document.getElementById('name').value"})[0]
    out["result"] = tool.call({"action": "js", "code": "document.getElementById('result').textContent"})[0]
    out["covered result"] = tool.call({"action": "js", "code": "document.getElementById('covered-result').textContent"})[0]
    time.sleep(0.6)
    out["signals"] = tool.call({"action": "js", "code": "document.getElementById('signals').textContent"})[0]
    # Timing on a static page, whose text does not depend on the tool, after warm-up, from request write to reply read.
    ok, err = tool.call({"action": "open", "url": STATIC}); assert ok, err
    for _ in range(3):
        tool.call({"action": "page", "tree": "full"})
    times, sizes = [], set()
    for _ in range(runs):
        t = time.perf_counter(); text, err = tool.call({"action": "page", "tree": "full"}); times.append((time.perf_counter() - t) * 1000)
        assert text, err
        sizes.add(len(text))
    out["page full ms"] = {"median": round(statistics.median(times), 2), "min": round(min(times), 2), "max": round(max(times), 2)}
    out["page full chars"] = sorted(sizes)
    out["page full sample"] = text
    times = []
    for _ in range(runs):
        t = time.perf_counter(); text, err = tool.call({"action": "page"}); times.append((time.perf_counter() - t) * 1000)
    out["page repeat ms"] = round(statistics.median(times), 2)
    out["page repeat chars"] = len(text or "")
    out["quit"] = tool.call({"action": "quit"})
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--runs", type=int, default=30)
    ap.add_argument("--deadline", type=float, default=300)
    ap.add_argument("--baseline", required=True)
    ap.add_argument("--only")
    a = ap.parse_args()
    run = Path(tempfile.mkdtemp(prefix="bh-compare."))
    home = run / "home"
    base_home = run / "baseline"
    base_home.mkdir()
    profiles = [MAC_CU_PROFILE, base_home / "browser-profile", home / "devtools-profile"]
    for prof in profiles:
        if profile_pids(prof):
            sys.exit(f"A Chrome with {prof} already runs; stop it first.")
    subprocess.run(["swift", "build", "-c", "release", "--package-path", str(ROOT), "--product", "browserctl"], check=True, capture_output=True)
    failure = []
    me = os.getpid()

    def watchdog():
        start = time.monotonic()
        while not done.is_set():
            for prof in profiles:
                if len(main_chromes(prof)) > 1:
                    failure.append(f"more than one main Chrome for {prof}"); os.kill(me, signal.SIGTERM); return
            if time.monotonic() - start > a.deadline:
                failure.append(f"deadline {a.deadline}s"); os.kill(me, signal.SIGTERM); return
            time.sleep(0.2)

    def interrupted(signum, frame):
        raise Interrupted(failure[-1] if failure else f"signal {signum}")

    signal.signal(signal.SIGTERM, interrupted); signal.signal(signal.SIGINT, interrupted)
    done = threading.Event()
    threading.Thread(target=watchdog, daemon=True).start()
    results = {}
    try:
        tools = [("mac-cu", MacCU),
                 ("baseline", lambda: Lines([a.baseline], {"BASELINE_HOME": str(base_home)})),
                 ("browserhub", lambda: Lines([str(ROOT / ".build/release/browserctl"), "--engine", "devtools", "--batch"], {"BROWSERHUB_HOME": str(home)}))]
        for key, make in tools:
            if a.only and a.only != key:
                continue
            tool = make()
            try:
                results[key] = scenario(tool, a.runs)
            except AssertionError as e:
                results[key] = {"failed": str(e), "page full sample": ""}
                tool.call({"action": "quit"})
            finally:
                tool.close()
            for prof in profiles:
                kill_profile(prof)
    finally:
        done.set()
        time.sleep(0.5)
        for prof in profiles:
            kill_profile(prof)
        left = {str(p): len(profile_pids(p)) for p in profiles}
    for key, r in results.items():
        sample = r.pop("page full sample")
        print(f"== {key}")
        for k, v in r.items():
            print(f"{k}: {v}")
        print("-- page full sample (first 6 lines):\n" + "\n".join(sample.splitlines()[:6]))
    print("processes left per profile:", left)
    if failure:
        sys.exit("FAIL: " + failure[-1])


if __name__ == "__main__":
    main()
