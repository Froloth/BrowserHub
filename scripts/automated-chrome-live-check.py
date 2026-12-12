#!/usr/bin/env python3
"""Live check of the automated_chrome engine of the browser tool (migration plan BH-7.4a, "실제").

Serves Tests/Fixtures on a loopback port and drives one automated_chrome session through `browserctl --engine
automated_chrome --batch` (the same form in BH-7.4a and BH-7.4b) under a temporary BROWSERHUB_HOME:

- page, fill, click, the refusal of a covered button, and the values the page saw;
- the automated Chrome commands (`--automated-cli`) on the same session and tab, between browser tool calls, so
  BrowserHub's isolated world and the commands' isolated world are both in the page;
- a tab switch made by those commands, so the engine's isolated world belongs to another tab and must be made again;
- per-call latency of page, js and click through the daemon;
- the signals of Tests/Fixtures/signals.html after all of that;
- quit, then no Chrome and no daemon of this home.

A watchdog thread enforces the deadline and a budget of one main Chrome, and everything of this home is killed on
exit. Processes are found only by this run's home path; no other Chrome is touched.

usage: automated-chrome-live-check.py --bin BROWSERCTL --automated-cli EXE [--runs N] [--deadline S]
  BH-7.4a: --automated-cli is the froloth-browser executable; BH-7.4b: it is browserctl itself.
"""
import argparse, functools, http.server, json, os, re, shutil, signal, statistics, subprocess, sys, tempfile
import threading, time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SESSION = "live"


class Failure(Exception):
    pass


def processes_of(home):
    out = subprocess.run(["ps", "-axo", "pid=,comm=,args="], capture_output=True, text=True).stdout
    found = []
    for line in out.splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) == 3 and home in parts[2] and int(parts[0]) != os.getpid():
            found.append((int(parts[0]), parts[1], parts[2]))
    return found


def main_chromes(home):
    return [p for p in processes_of(home) if "--user-data-dir=" in p[2] and "Helper" not in p[1]
            and "--type=" not in p[2]]


def kill_all(home):
    for _ in range(3):
        pids = [p[0] for p in processes_of(home)]
        if not pids:
            return
        for sig in (signal.SIGSTOP, signal.SIGKILL):
            for pid in pids:
                try:
                    os.kill(pid, sig)
                except ProcessLookupError:
                    pass
        time.sleep(0.3)


class Batch:
    """One `browserctl --engine automated_chrome --batch` process; one reply line per request line."""

    def __init__(self, binary, env):
        self.proc = subprocess.Popen([binary, "--engine", "automated_chrome", "--batch"], stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env, bufsize=1)

    def call(self, args, timeout=60):
        args = dict(args, session=SESSION)
        start = time.perf_counter()
        self.proc.stdin.write(json.dumps(args) + "\n")
        self.proc.stdin.flush()
        result = {}
        reader = threading.Thread(target=lambda: result.update(line=self.proc.stdout.readline()), daemon=True)
        reader.start()
        reader.join(timeout)
        if reader.is_alive():
            raise Failure(f"no reply in {timeout}s to {args}")
        elapsed = (time.perf_counter() - start) * 1000
        if not result["line"]:
            raise Failure(f"browserctl exited: {self.proc.stderr.read()}")
        return json.loads(result["line"]), elapsed

    def ok(self, args, timeout=60):
        reply, elapsed = self.call(args, timeout)
        if "error" in reply:
            raise Failure(f"{args['action']} failed: {reply['error']}")
        return reply["text"], elapsed

    def close(self):
        if self.proc.poll() is None:
            self.proc.stdin.close()
            try:
                self.proc.wait(10)
            except subprocess.TimeoutExpired:
                self.proc.kill()


def element(page, pattern):
    for line in page.splitlines():
        m = re.match(r"\s*\[?(\d+)\]?\s+(.*)", line)
        if m and re.search(pattern, m.group(2)):
            return int(m.group(1))
    raise Failure(f"no element matching {pattern!r} in page:\n{page[:1500]}")


def js_value(text):
    """The value line of a js reply: the first line, without the detectability label the engine adds."""
    lines = [line for line in text.splitlines() if line.strip() and not line.startswith("automated_chrome session")]
    return lines[0].strip() if lines else ""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", required=True, help="browserctl")
    ap.add_argument("--automated-cli", required=True, help="the executable of the automated Chrome commands")
    ap.add_argument("--runs", type=int, default=20)
    ap.add_argument("--deadline", type=float, default=300)
    a = ap.parse_args()

    run = tempfile.mkdtemp(prefix="ac-")
    home = os.path.join(run, "home")
    env = {k: v for k, v in os.environ.items() if not k.startswith(("FROLOTH_BROWSER_", "BROWSERHUB_"))}
    env["BROWSERHUB_HOME"] = home
    if processes_of(home):
        raise SystemExit("FAIL: processes of this home exist before the run")

    class Quiet(http.server.SimpleHTTPRequestHandler):
        def log_message(self, *args):
            pass

    handler = functools.partial(Quiet, directory=str(ROOT / "Tests/Fixtures"))
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{server.server_address[1]}"

    failures, me, done = [], os.getpid(), threading.Event()

    def watchdog():
        start = time.monotonic()
        while not done.wait(0.2):
            if time.monotonic() - start > a.deadline:
                failures.append(f"WATCHDOG: deadline {a.deadline}s"); os.kill(me, signal.SIGTERM); return
            mains = main_chromes(home)
            if len(mains) > 1:
                failures.append(f"WATCHDOG: {len(mains)} main Chrome processes > budget 1")
                os.kill(me, signal.SIGTERM); return

    def interrupted(signum, frame):
        raise Failure(failures[-1] if failures else f"signal {signum}")

    signal.signal(signal.SIGTERM, interrupted)
    signal.signal(signal.SIGINT, interrupted)
    threading.Thread(target=watchdog, daemon=True).start()

    def cli(*words, timeout=60):
        start = time.perf_counter()
        done_ = subprocess.run([a.automated_cli, *words, "--session", SESSION], capture_output=True, text=True,
                               env=env, timeout=timeout)
        elapsed = (time.perf_counter() - start) * 1000
        if done_.returncode != 0:
            raise Failure(f"{' '.join(words)} exited {done_.returncode}: {done_.stderr.strip()}")
        return done_.stdout.strip(), elapsed

    report, batch = {}, None
    try:
        batch = Batch(a.bin, env)
        text, cold = batch.ok({"action": "open", "url": base + "/signals.html"}, timeout=90)
        report["open (cold: daemon, Chrome, session)"] = round(cold)
        print(f"open: {text.splitlines()[0]} ({cold:.0f} ms)")
        if "navigator.webdriver" not in text or "HeadlessChrome" not in text:
            raise Failure(f"the detectability label is missing: {text}")
        page, _ = batch.ok({"action": "page"})
        name, go, covered = element(page, r"input"), element(page, r'"Go"'), element(page, r'"Covered"')
        print(f"elements: name {name}, go {go}, covered {covered}")
        batch.ok({"action": "fill", "element": name, "text": "Ada Lovelace"})
        batch.ok({"action": "click", "element": go})
        refused, _ = batch.call({"action": "click", "element": covered})
        if "error" not in refused:
            raise Failure(f"the covered click was not refused: {refused}")
        print(f"covered click refused: {refused['error'].splitlines()[0]}")
        values = [js_value(batch.ok({"action": "js", "code": f"document.getElementById('{i}').{p}"})[0])
                  for i, p in (("name", "value"), ("result", "textContent"), ("covered-result", "textContent"))]
        print(f"values: {values}")
        if values != ["Ada Lovelace", 'clicked with name "Ada Lovelace"', "covered not clicked"]:
            raise Failure(f"values {values}")

        # Both isolated worlds in the same tab: the commands' snapshot and eval between browser tool calls.
        snapshot, _ = cli("snapshot")
        if "Go" not in snapshot:
            raise Failure(f"snapshot of the automated Chrome commands: {snapshot[:500]}")
        seen, _ = cli("eval", "document.getElementById('name').value")
        ours = js_value(batch.ok({"action": "js", "code": "document.getElementById('name').value"})[0])
        again, _ = cli("eval", "document.getElementById('result').textContent")
        print(f"coexistence: commands eval {seen!r}, browser js {ours!r}, commands eval {again!r}")
        if "Ada Lovelace" not in seen or ours != "Ada Lovelace" or "clicked" not in again:
            raise Failure("the two isolated worlds did not both work in the same tab")

        # A tab switch made by the commands: the engine's world belongs to the other tab and must be made again.
        tabs, _ = cli("tab", "list")
        first = re.search(r"\b(t\d+)\b.*signals", tabs) or re.search(r"\b(t\d+)\b", tabs)
        cli("tab", "new", base + "/page.html")
        title = js_value(batch.ok({"action": "js", "code": "document.title"})[0])
        cli("tab", "switch", first.group(1))
        back = js_value(batch.ok({"action": "js", "code": "document.title"})[0])
        print(f"tab switch by the commands: new tab {title!r}, after switching back {back!r}")
        if title != "BrowserHub static page" or back != "BrowserHub signals":
            raise Failure("the isolated world was not made again in the tab the commands switched to")

        timings = {"page": [], "js": [], "click": []}
        for _ in range(a.runs):
            timings["page"].append(batch.ok({"action": "page"})[1])
            timings["js"].append(batch.ok({"action": "js", "code": "document.title"})[1])
            timings["click"].append(batch.ok({"action": "click", "element": go})[1])
        eval_ms = [cli("eval", "document.title")[1] for _ in range(min(a.runs, 10))]
        for action, ms in timings.items():
            report[f"{action} p50/max ms"] = [round(statistics.median(ms), 1), round(max(ms), 1)]
            print(f"{action:6} p50 {statistics.median(ms):7.1f} ms   max {max(ms):7.1f} ms   runs {len(ms)}")
        report["automated Chrome command eval (own process) p50/max ms"] = [round(statistics.median(eval_ms), 1),
                                                                           round(max(eval_ms), 1)]
        print(f"commands eval (new process each) p50 {statistics.median(eval_ms):7.1f} ms   max {max(eval_ms):7.1f} ms")

        time.sleep(0.6)
        full = batch.ok({"action": "js", "code": "document.getElementById('signals').textContent"})[0]
        print(full)
        total = int(re.search(r"SIGNALS (\d+)", full).group(1))
        webdriver = int(re.search(r"^webdriver (\d+)", full, re.M).group(1))
        report["signals"] = total
        if total - webdriver != 0 or total > 1:
            raise Failure(f"signals {total}, more than navigator.webdriver")

        text, _ = batch.ok({"action": "quit"})
        print(f"quit: {text.splitlines()[0]}")
        for _ in range(40):
            if not main_chromes(home):
                break
            time.sleep(0.25)
        if main_chromes(home):
            raise Failure(f"Chrome remains after quit: {main_chromes(home)}")
        batch.close()
        lock = Path(home, "daemon.lock").read_text().strip() if Path(home, "daemon.lock").exists() else ""
        if lock.isdigit():
            os.kill(int(lock), signal.SIGTERM)
        for _ in range(40):
            if not processes_of(home):
                break
            time.sleep(0.25)
        left = processes_of(home)
        report["processes of this home after quit and daemon stop"] = len(left)
        if left:
            raise Failure(f"processes remain: {left}")
        print("PASS automated_chrome: actions, covered refusal, both isolated worlds, world after a tab switch, "
              "signals only navigator.webdriver, no Chrome or daemon left")
        print(json.dumps(report, ensure_ascii=False))
        return 0
    except (Failure, subprocess.TimeoutExpired) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        print(json.dumps(report, ensure_ascii=False))
        return 1
    finally:
        done.set()
        if batch:
            batch.close()
        kill_all(home)
        server.shutdown()
        left = processes_of(home)
        print(f"cleanup: {len(left)} process(es) of this home left")
        shutil.rmtree(run, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
