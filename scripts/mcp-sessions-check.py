#!/usr/bin/env python3
"""BH-2 live check (P1 measured the lock-file option with the prototype commit 2357965): several `browserctl mcp` sessions send write actions to the same devtools Chrome.

Scenarios on Tests/Fixtures/queue.html, where each button takes about 400 ms to handle a click:
  order      sessions A, B, C click their buttons 100 ms apart; the page must log A,B,C; B and C must report waiting
             time, and A's result must name the sessions waiting behind it (coordination.waiting).
  crash      A clicks, B clicks 100 ms later, A's MCP process is killed with SIGKILL 200 ms after its click; B must finish.
  daemon     the daemon is killed with SIGKILL between calls; the next call must work.
  latency    one session, `page` tree:full, median over --runs calls.

Every run uses its own BROWSERHUB_HOME. A watchdog thread enforces a deadline, a budget of one main Chrome for the
run's profile and one daemon for its home, and on failure or interruption kills only those processes.
Usage: scripts/mcp-sessions-check.py [--rounds 5] [--runs 30] [--deadline 180] [--bin PATH]
  --bin  a browserctl that is already built (for example by eyebuild); skips the release build inside the repository.
"""
import argparse, json, os, signal, statistics, subprocess, sys, tempfile, threading, time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
QUEUE = f"file://{ROOT}/Tests/Fixtures/queue.html"
BIN = ROOT / ".build/release/browserctl"


class Interrupted(RuntimeError):
    pass


def pids_matching(pattern):
    out = subprocess.run(["pgrep", "-f", pattern], capture_output=True, text=True).stdout.split()
    return [int(p) for p in out]


def main_chromes(profile):
    return [p for p in pids_matching(f"--user-data-dir={profile}")
            if subprocess.run(["ps", "-o", "comm=", "-p", str(p)], capture_output=True, text=True).stdout.strip().endswith("Google Chrome")]


def daemon_pid(home):
    try:
        pid = int((home / "daemon.lock").read_text().strip() or 0)
    except (OSError, ValueError):
        return None
    if not pid:
        return None
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return None
    args = subprocess.run(["ps", "-o", "args=", "-p", str(pid)], capture_output=True, text=True).stdout
    return pid if "browserctl daemon" in args else None


class Session:
    def __init__(self, name, env):
        self.name = name
        self.p = subprocess.Popen([str(BIN), "mcp"], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        self.id = 0
        self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": f"p1-{name}", "version": "1"}})

    def rpc(self, method, params):
        self.id += 1
        self.p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.id, "method": method, "params": params}) + "\n")
        self.p.stdin.flush()
        line = self.p.stdout.readline()
        if not line:
            raise RuntimeError(f"session {self.name} closed")
        return json.loads(line)

    def call(self, args):
        r = self.rpc("tools/call", {"name": "browser", "arguments": dict(args, engine="devtools")})["result"]
        text = "".join(c.get("text", "") for c in r.get("content", []))
        return r, text

    def close(self):
        try:
            self.p.stdin.close(); self.p.wait(timeout=5)
        except Exception:
            self.p.kill()


def element(page, label):
    for line in page.splitlines():
        parts = line.split(" ", 2)
        if len(parts) == 3 and parts[0].isdigit() and parts[2].startswith(f'"{label}"'):
            return int(parts[0])
    raise RuntimeError(f"no button {label}")


def timed_calls(plan):
    """plan: [(session, args, delay)]; returns [(start, end, result, text)] in plan order."""
    t0 = time.perf_counter() + 0.05
    out = [None] * len(plan)

    def run(i, s, args, delay):
        while time.perf_counter() < t0 + delay:
            time.sleep(0.001)
        start = time.perf_counter()
        try:
            r, text = s.call(args)
        except Exception as e:
            r, text = {"isError": True}, f"exception: {e}"
        out[i] = (start - t0, time.perf_counter() - t0, r, text)

    threads = [threading.Thread(target=run, args=(i, *p)) for i, p in enumerate(plan)]
    for t in threads: t.start()
    for t in threads: t.join()
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", choices=["daemon"], default="daemon")
    ap.add_argument("--rounds", type=int, default=5)
    ap.add_argument("--runs", type=int, default=30)
    ap.add_argument("--deadline", type=float, default=180)
    ap.add_argument("--bin", type=Path)
    a = ap.parse_args()
    global BIN
    if a.bin:
        BIN = a.bin.resolve()
    else:
        subprocess.run(["swift", "build", "-c", "release", "--package-path", str(ROOT), "--product", "browserctl"], check=True, capture_output=True)
    home = Path(tempfile.mkdtemp(prefix="bh-p1.")) / "home"
    home.mkdir(parents=True)
    profile = home / "devtools-profile"
    env = dict(os.environ, BROWSERHUB_HOME=str(home))
    failure, me, done = [], os.getpid(), threading.Event()

    def watchdog():
        start = time.monotonic()
        while not done.is_set():
            daemons = [p for p in pids_matching("browserctl daemon") if f"{home}" in (subprocess.run(["ps", "-E", "-o", "args=", "-p", str(p)], capture_output=True, text=True).stdout)]
            if len(main_chromes(profile)) > 1 or len(daemons) > 1:
                failure.append("process budget exceeded"); os.kill(me, signal.SIGTERM); return
            if time.monotonic() - start > a.deadline:
                failure.append(f"deadline {a.deadline}s"); os.kill(me, signal.SIGTERM); return
            time.sleep(0.2)

    def interrupted(signum, frame):
        raise Interrupted(failure[-1] if failure else f"signal {signum}")

    signal.signal(signal.SIGTERM, interrupted); signal.signal(signal.SIGINT, interrupted)
    threading.Thread(target=watchdog, daemon=True).start()
    sessions, report = [], {"mode": a.mode}
    try:
        A, B, C = (Session(n, env) for n in "ABC")
        sessions += [A, B, C]
        r, text = A.call({"action": "open", "url": QUEUE}); assert not r.get("isError"), text
        r, text = A.call({"action": "console"})
        report["console"] = text if r.get("isError") else "NOT REFUSED: " + text
        r, page = A.call({"action": "page", "tree": "full"})
        buttons = {n: element(page, n) for n in "ABC"}

        # order
        rounds = []
        for i in range(a.rounds):
            A.call({"action": "js", "code": "document.getElementById('log').textContent = ''"})
            res = timed_calls([(s, {"action": "click", "element": buttons[s.name]}, 0.1 * k) for k, s in enumerate([A, B, C])])
            log = A.call({"action": "js", "code": "document.getElementById('log').textContent"})[1]
            waiting = res[0][2].get("structuredContent", {}).get("coordination", {}).get("waiting", [])
            rounds.append({
                "log": log,
                "end_s": [round(x[1], 3) for x in res],
                "waited_s": [x[2].get("structuredContent", {}).get("coordination", {}).get("waited_seconds", 0) for x in res],
                "A_notice": [w["label"] + "#" + str(w["position"]) for w in waiting],
                "errors": [x[3] for x in res if x[2].get("isError")],
            })
        report["order"] = rounds
        report["order_ok"] = all(r["log"] == "A,B,C" and not r["errors"] for r in rounds)
        report["notice_ok"] = all(len(r["A_notice"]) >= 1 for r in rounds)

        # crash of a session's MCP process while it holds the engine
        A.call({"action": "js", "code": "document.getElementById('log').textContent = ''"})
        killer = threading.Timer(0.25, lambda: A.p.kill())
        killer.start()
        res = timed_calls([(A, {"action": "click", "element": buttons["A"]}, 0), (B, {"action": "click", "element": buttons["B"]}, 0.1)])
        time.sleep(0.6)
        log = B.call({"action": "js", "code": "document.getElementById('log').textContent"})[1]
        report["crash"] = {"B_end_s": round(res[1][1], 3), "B_error": res[1][3] if res[1][2].get("isError") else None,
                           "B_waited_s": res[1][2].get("structuredContent", {}).get("coordination", {}).get("waited_seconds", 0), "log": log}
        A.close()
        sessions.remove(A)

        # daemon crash between calls
        if a.mode == "daemon":
            pid = daemon_pid(home)
            os.kill(pid, signal.SIGKILL)
            time.sleep(0.3)
            t = time.perf_counter(); r, text = B.call({"action": "page", "tree": "full"})
            report["daemon_crash"] = {"killed": pid, "next_call_ms": round((time.perf_counter() - t) * 1000, 1),
                                      "error": text if r.get("isError") else None, "new_daemon": daemon_pid(home)}

        # daemon crash during a write call: the caller must get an error that says the effect is unknown
        if a.mode == "daemon":
            pid = daemon_pid(home)
            B.call({"action": "js", "code": "document.getElementById('log').textContent = ''"})
            threading.Timer(0.15, lambda: os.kill(daemon_pid(home), signal.SIGKILL)).start()
            r, text = B.call({"action": "click", "element": buttons["B"]})
            t = time.perf_counter(); r2, text2 = B.call({"action": "js", "code": "document.getElementById('log').textContent"})
            report["daemon_crash_mid_call"] = {"effect": r.get("structuredContent", {}).get("effect"), "error": text if r.get("isError") else None,
                                               "next_call_ms": round((time.perf_counter() - t) * 1000, 1), "log_after": text2}

        # latency of page with one session
        for _ in range(3): B.call({"action": "page", "tree": "full"})
        times = []
        for _ in range(a.runs):
            t = time.perf_counter(); r, text = B.call({"action": "page", "tree": "full"}); times.append((time.perf_counter() - t) * 1000)
        report["page_ms"] = {"median": round(statistics.median(times), 2), "chars": len(text)}
        r, text = B.call({"action": "quit"})
        report["quit"] = text
    finally:
        done.set()
        for s in sessions: s.close()
        pid = daemon_pid(home)
        if pid:
            os.kill(pid, signal.SIGKILL)
        for _ in range(3):
            left = pids_matching(f"--user-data-dir={profile}")
            for p in left:
                try: os.kill(p, signal.SIGKILL)
                except ProcessLookupError: pass
            if not left: break
            time.sleep(0.3)
        report["left"] = {"chrome": len(pids_matching(f"--user-data-dir={profile}")), "daemon": 1 if daemon_pid(home) else 0}
    print(json.dumps(report, indent=1, ensure_ascii=False))
    if failure:
        sys.exit("FAIL: " + failure[-1])


if __name__ == "__main__":
    main()
