#!/usr/bin/env python3
"""Live check of the extension engine (migration plan BH-4, "자동화 신호", "실제", "성능") in two temporary Chrome
profiles. The user's Chrome and its profiles are never touched.

How the extension gets into a test profile: Chrome 137 and later ignore --load-extension, and an extension loaded with
Extensions.loadUnpacked (CDP, --remote-debugging-pipe --enable-unsafe-extension-debugging) is gone after a restart. So
each profile runs in the session that loaded it, with the debugging pipe open but unused after the load. That pipe
makes navigator.webdriver true in every tab (measured here as a control on a tab no engine touched), so the harness, not
the extension, owns that one counter; every other counter must be 0. A user's Chrome has no such flag (Load unpacked).
Profile 1 also gets the mac-cu 2.3.0 extension (6965390, host com.kakao.mac_cu served by the baseline from
scripts/build-mac-cu-baseline.sh).

Checks: in each profile page -> fill -> click -> value check, covered click refused, signals.html counts;
closing one profile's Chrome removes only that profile's socket; the two extensions in profile 1 each talk only to their
own host and a foreign client is refused; mac-cu's signals on the same page; `page` latency of both on page.html.

A watchdog thread enforces a deadline and exact budgets (main Chrome per profile 1, BrowserHub hosts 2, baseline hosts
1, daemons 1) and on failure or interruption kills only this run's processes.
Usage: scripts/extension-live-check.py --baseline /tmp/bh-baseline/mac-cu-baseline --mac-pilot <mac-pilot checkout>
       [--bin PATH] [--runs 30] [--deadline 420]
--bin takes a browserctl that is already built (for example by eyebuild) instead of a release build in the repository.
The installer under test installs it into this run's temporary folder, and every call uses that installed copy.
"""
import argparse, json, os, shutil, signal, socket, statistics, subprocess, sys, tempfile, threading, time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
BH_ID, MC_ID = "mkdhchfcbldgnifojkannikdicnnakmd", "ifkhldnpkcfdbegecenabmnkjonmddng"
SIGNALS = f"file://{ROOT}/Tests/Fixtures/signals.html"
STATIC = f"file://{ROOT}/Tests/Fixtures/page.html"


class Failed(RuntimeError):
    pass


def pids(pattern):
    # -l shows the command line, so the watchdog's own concurrent pgrep (which contains the pattern) is left out.
    rows = subprocess.run(["pgrep", "-lf", "--", pattern], capture_output=True, text=True).stdout.splitlines()
    return [int(r.split()[0]) for r in rows if r.split()[1:2] != ["pgrep"] and int(r.split()[0]) != os.getpid()]


def comm(pid):
    return subprocess.run(["ps", "-o", "comm=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()


def args_of(pid):
    return subprocess.run(["ps", "-o", "args=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()


class Run:
    def __init__(self, a):
        self.a = a
        # Resolved (/private/tmp), as the installer resolves --bin-dir, so every path names the same file.
        self.dir = Path(tempfile.mkdtemp(prefix="bhx-", dir="/tmp")).resolve()
        self.home, self.bhome = self.dir / "h", self.dir / "b"
        self.profiles = [self.dir / "p1", self.dir / "p2"]
        # The copy that install-extension.sh installs; the host serves only that executable.
        self.browserctl = self.dir / "bin/browserctl"
        self.env = dict(os.environ, BROWSERHUB_HOME=str(self.home), BASELINE_HOME=str(self.bhome))
        self.chromes = {}
        self.failure = None
        self.done = False

    # Processes of this run only: Chromes by profile path, hosts by executable path, daemons by home.
    def main_chromes(self, profile):
        return [p for p in pids(f"--user-data-dir={profile}") if comm(p).endswith("Google Chrome")]

    def bh_hosts(self):
        return pids(f"{self.browserctl} chrome-extension://")

    def mc_hosts(self):
        return pids(f"{self.a.baseline} chrome-extension://")

    def daemons(self):
        return pids(f"{self.browserctl} daemon")

    def everything(self):
        out = set(self.bh_hosts() + self.mc_hosts() + self.daemons())
        for p in self.profiles:
            out.update(pids(f"--user-data-dir={p}"))
        return out

    def kill_all(self):
        for _ in range(4):
            left = self.everything()
            if not left:
                return
            for sig in (signal.SIGSTOP, signal.SIGKILL):
                for pid in left:
                    try:
                        os.kill(pid, sig)
                    except ProcessLookupError:
                        pass
            time.sleep(0.3)

    def watchdog(self):
        start = time.time()
        while not self.done:
            over = None
            if time.time() - start > self.a.deadline:
                over = f"deadline {self.a.deadline}s"
            for p in self.profiles:
                if len(self.main_chromes(p)) > 1:
                    over = f"{len(self.main_chromes(p))} main Chromes for {p.name} > budget 1"
            if len(self.bh_hosts()) > 2:
                over = f"{len(self.bh_hosts())} BrowserHub hosts > budget 2"
            if len(self.mc_hosts()) > 1:
                over = f"{len(self.mc_hosts())} mac-cu hosts > budget 1"
            if len(self.daemons()) > 1:
                over = f"{len(self.daemons())} daemons > budget 1"
            if over:
                self.failure = "WATCHDOG: " + over
                print(self.failure, file=sys.stderr, flush=True)
                self.kill_all()
                os.kill(os.getpid(), signal.SIGTERM)
                return
            time.sleep(0.25)

    # ---- setup

    def prepare(self):
        built = self.a.bin
        if built is None:
            subprocess.run(["swift", "build", "-c", "release", "--package-path", str(ROOT), "--product", "browserctl"],
                           check=True, stdout=subprocess.DEVNULL)
            built = ROOT / ".build/release/browserctl"
        mc = self.dir / "mc-ext"
        mc.mkdir()
        for name in ("manifest.json", "background.js"):
            data = subprocess.run(["git", "-C", self.a.mac_pilot, "show",
                                   f"6965390:mac-computer-use/skills/mac-computer-use/chrome-extension/{name}"],
                                  check=True, capture_output=True).stdout
            (mc / name).write_bytes(data)
        for i, p in enumerate(self.profiles):
            p.mkdir()
            # The installer under test writes the host manifest and copies the extension.
            subprocess.run([str(ROOT / "scripts/install-extension.sh"), "--browserctl", str(built.resolve()),
                            "--bin-dir", str(self.browserctl.parent), "--chrome-dir", str(p),
                            "--extension-dir", str(self.dir / "bh-ext")],
                           check=True, stdout=subprocess.DEVNULL)
            if i == 0:
                (p / "NativeMessagingHosts/com.kakao.mac_cu.json").write_text(json.dumps({
                    "name": "com.kakao.mac_cu", "description": "mac-cu baseline", "path": str(self.a.baseline), "type": "stdio",
                    "allowed_origins": [f"chrome-extension://{MC_ID}/"]}))
        self.mc_ext = mc

    def launch(self, i):
        exts = [self.dir / "bh-ext"] + ([self.mc_ext] if i == 0 else [])
        chrome = PipeChrome(self.profiles[i], self.env, i, f"{SIGNALS}?profile={i + 1}")
        self.chromes[i] = chrome
        ids = [chrome.call("Extensions.loadUnpacked", {"path": str(e)})["id"] for e in exts]
        expected = [BH_ID] + ([MC_ID] if i == 0 else [])
        print(f"p{i + 1}: loaded unpacked {ids}")
        if ids != expected:
            raise Failed(f"extension ids {ids} != {expected}")
        flags = args_of(chrome.p.pid)
        for bad in ("enable-automation", "load-extension", "headless", "remote-debugging-port"):
            if bad in flags:
                raise Failed(f"Chrome has {bad}")

    def stop(self, i):
        self.chromes.pop(i).close()
        for _ in range(40):
            if not pids(f"--user-data-dir={self.profiles[i]}"):
                return
            time.sleep(0.25)
        raise Failed(f"processes of {self.profiles[i].name} remain after closing it")

    # ---- sockets

    def sockets(self, folder):
        d = folder / "chrome-sockets"
        return sorted(x.name for x in d.iterdir() if x.suffix == ".sock") if d.exists() else []

    def wait_sockets(self, folder, n, seconds=20):
        end = time.time() + seconds
        while time.time() < end:
            if len(self.sockets(folder)) == n:
                return self.sockets(folder)
            time.sleep(0.2)
        raise Failed(f"{folder.name}/chrome-sockets has {self.sockets(folder)}, expected {n}")

    # ---- tools

    def ctl(self, *words, ok=True, env=None):
        r = subprocess.run([str(self.browserctl), "--engine", "extension", *words], capture_output=True, text=True,
                           env=env or self.env, timeout=60)
        if ok and r.returncode != 0:
            raise Failed(f"browserctl {' '.join(words)}: {r.stderr.strip()}")
        return (r.stdout if r.returncode == 0 else r.stderr).strip()


class Lines:
    """A process that answers one JSON line per request line."""

    def __init__(self, argv, env):
        self.p = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, env=env)

    def call(self, **args):
        self.p.stdin.write(json.dumps(args) + "\n")
        self.p.stdin.flush()
        return json.loads(self.p.stdout.readline())

    def close(self):
        self.p.stdin.close()
        self.p.wait(timeout=10)


class PipeChrome:
    """A Chrome of a test profile with a CDP pipe, used only to load the unpacked extensions and to read the control."""

    def __init__(self, profile, env, i, url):
        r_in, w_in = os.pipe()
        r_out, w_out = os.pipe()

        def child():
            os.dup2(r_in, 3)
            os.dup2(w_out, 4)

        self.p = subprocess.Popen([CHROME, f"--user-data-dir={profile}", "--no-first-run", "--no-default-browser-check",
                                   "--remote-debugging-pipe", "--enable-unsafe-extension-debugging",
                                   f"--window-position={20 + i * 640},40", "--window-size=620,760", url],
                                  pass_fds=(3, 4), preexec_fn=child, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        os.close(r_in)
        os.close(w_out)
        self.w, self.r, self.buf, self.n = w_in, r_out, b"", 0

    def call(self, method, params=None, session=None):
        self.n += 1
        msg = {"id": self.n, "method": method, "params": params or {}}
        if session:
            msg["sessionId"] = session
        os.write(self.w, json.dumps(msg).encode() + b"\0")
        end = time.time() + 20
        while time.time() < end:
            while b"\0" in self.buf:
                raw, self.buf = self.buf.split(b"\0", 1)
                m = json.loads(raw)
                if m.get("id") == self.n:
                    if "error" in m:
                        raise Failed(f"{method}: {m['error']}")
                    return m.get("result", {})
            chunk = os.read(self.r, 1 << 16)
            if not chunk:
                break
            self.buf += chunk
        raise Failed(f"{method}: no answer")

    def control_webdriver(self):
        """navigator.webdriver in a new tab that no engine touches, read over the harness pipe (no Runtime.enable)."""
        target = self.call("Target.createTarget", {"url": "about:blank", "background": True})["targetId"]
        session = self.call("Target.attachToTarget", {"targetId": target, "flatten": True})["sessionId"]
        value = self.call("Runtime.evaluate", {"expression": "navigator.webdriver", "returnByValue": True}, session)["result"].get("value")
        self.call("Target.closeTarget", {"targetId": target})
        return value

    def close(self):
        try:
            self.call("Browser.close")
        except Exception:
            pass
        try:
            self.p.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.p.kill()
        for fd in (self.w, self.r):
            try:
                os.close(fd)
            except OSError:
                pass


def stop_daemons(run):
    subprocess.run(["pkill", "-f", "--", f"{run.browserctl} daemon"], check=False)
    for _ in range(20):
        if not run.daemons():
            return
        time.sleep(0.1)


def element(page, prefix):
    for line in page.splitlines():
        head, _, rest = line.partition(" ")
        if head.isdigit() and rest.startswith(prefix):
            return head
    raise Failed(f"no element {prefix!r} in page")


def signals_of(js):
    text = js()
    total = int(text.splitlines()[0].split()[1])
    return total, text


def scenario(run, profile_id, label):
    """page -> fill -> click -> values -> covered click -> signals, all through browserctl one-shot calls."""
    c = lambda *w, ok=True: run.ctl("--profile", profile_id, *w, ok=ok)
    page = c("page")
    name, go, covered = element(page, "input[text]"), element(page, 'button "Go"'), element(page, 'button "Covered"')
    print(f"{label}: fill {c('fill', name, 'Ada Lovelace')}; click {c('click', go)}")
    refusal = c("click", covered, ok=False)
    value = c("js", "document.getElementById('name').value")
    result = c("js", "document.getElementById('result').textContent")
    cov = c("js", "document.getElementById('covered-result').textContent")
    print(f"{label}: value {value!r} | result {result!r} | covered refusal {refusal!r} | {cov!r}")
    if value != "Ada Lovelace" or result != 'clicked with name "Ada Lovelace"' or "covered by" not in refusal or cov != "covered not clicked":
        raise Failed(f"{label}: values")
    time.sleep(0.6)
    total, text = signals_of(lambda: c("js", "document.getElementById('signals').textContent"))
    print(f"{label}: " + text.replace("\n", "\n    "))
    webdriver = int([l for l in text.splitlines() if l.startswith("webdriver ")][0].split()[1])
    return total - webdriver, webdriver


def median_ms(call, runs):
    for _ in range(3):
        call()
    times = []
    for _ in range(runs):
        t = time.perf_counter()
        call()
        times.append((time.perf_counter() - t) * 1000)
    return statistics.median(times)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--baseline", required=True, type=Path)
    ap.add_argument("--mac-pilot", required=True)
    ap.add_argument("--bin", type=Path)
    ap.add_argument("--runs", type=int, default=30)
    ap.add_argument("--deadline", type=int, default=420)
    a = ap.parse_args()
    run = Run(a)
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(Failed(run.failure or "terminated")))
    signal.signal(signal.SIGINT, lambda *_: (_ for _ in ()).throw(Failed("interrupted")))
    threading.Thread(target=run.watchdog, daemon=True).start()
    results = {}
    try:
        if any(pids(f"--user-data-dir={p}") for p in run.profiles):
            raise Failed("a Chrome with this run's profile already exists")
        run.prepare()
        run.launch(0)
        run.launch(1)
        socks = run.wait_sockets(run.home, 2)
        run.wait_sockets(run.bhome, 1)
        print(f"BrowserHub sockets {socks}; mac-cu sockets {run.sockets(run.bhome)}")
        print(f"main Chromes {[len(run.main_chromes(p)) for p in run.profiles]}, BrowserHub hosts {len(run.bh_hosts())}, mac-cu hosts {len(run.mc_hosts())}")
        ids = {}
        for s in socks:
            tabs = run.ctl("--profile", s[:-5], "tabs")
            ids[1 if "profile=1" in tabs else 2] = s[:-5]
        if sorted(ids) != [1, 2]:
            raise Failed(f"could not tell the profiles apart: {ids}")
        print(f"profile ids: p1 {ids[1]}, p2 {ids[2]}")
        many = run.ctl("tabs", ok=False)
        print(f"tabs without profile: {many}")

        # Signals and real input in each profile (BrowserHub first, before mac-cu touches any tab).
        for i in (1, 2):
            control = run.chromes[i - 1].control_webdriver()
            others, webdriver = scenario(run, ids[i], f"BrowserHub p{i}")
            print(f"BrowserHub p{i}: control tab navigator.webdriver {control} (harness pipe); signals other than webdriver {others}")
            if webdriver and control is not True:
                raise Failed("navigator.webdriver is true without the harness causing it")
            results[f"signals p{i}"] = others

        # Coexistence in profile 1: each extension started only its own host, with its own origin.
        bh_origins = sorted({args_of(p).split()[1] for p in run.bh_hosts()})
        mc_origins = sorted({args_of(p).split()[1] for p in run.mc_hosts()})
        print(f"BrowserHub host origins {bh_origins}; mac-cu host origins {mc_origins}")
        if bh_origins != [f"chrome-extension://{BH_ID}/"] or mc_origins != [f"chrome-extension://{MC_ID}/"]:
            raise Failed("a host was started for the other extension")
        if len(run.bh_hosts()) != 2 or len(run.mc_hosts()) != 1:
            raise Failed("host counts")
        # A client other than browserctl is refused by the BrowserHub host (here: this Python process).
        with socket.socket(socket.AF_UNIX) as s:
            s.connect(str(run.home / "chrome-sockets" / f"{ids[1]}.sock"))
            s.sendall(b'{"id":"x","method":"tabs","params":{}}\n')
            reply = s.makefile().readline()
        print(f"foreign client on the BrowserHub socket: {reply.strip()[:110]}…")
        if '"refused"' not in reply:
            raise Failed("foreign client was not refused")
        # mac-cu's client against BrowserHub's sockets, and BrowserHub against mac-cu's.
        foreign = Lines([str(a.baseline)], dict(run.env, BASELINE_HOME=str(run.home)))
        mc_on_bh = foreign.call(engine="extension", action="tabs", profile=ids[1])
        foreign.close()
        print(f"mac-cu client on BrowserHub sockets: {str(mc_on_bh)[:140]}")
        if "refused" not in str(mc_on_bh):
            raise Failed("mac-cu client reached the BrowserHub host")
        # BrowserHub pointed at mac-cu's socket folder (its own daemon there; the first daemon is stopped for the budget).
        stop_daemons(run)
        bh_on_mc = run.ctl("tabs", ok=False, env=dict(run.env, BROWSERHUB_HOME=str(run.bhome)))
        stop_daemons(run)
        print(f"BrowserHub client on mac-cu sockets: {bh_on_mc[:120]}")
        if "does not answer" not in bh_on_mc:
            raise Failed("BrowserHub reached the mac-cu host")

        # mac-cu 2.3.0 extension on the same page in a new tab of profile 1.
        mc = Lines([str(a.baseline)], run.env)
        print("mac-cu open:", mc.call(engine="extension", action="open", url=f"{SIGNALS}?mac-cu")["text"][:60])
        mpage = mc.call(engine="extension", action="page")["text"]
        mc.call(engine="extension", action="fill", element=int(element(mpage, "input[text]")), text="Ada Lovelace")
        mc.call(engine="extension", action="click", element=int(element(mpage, 'button "Go"')))
        time.sleep(0.6)
        results["signals mac-cu"], text = signals_of(lambda: mc.call(engine="extension", action="js", code="document.getElementById('signals').textContent")["text"])
        print("mac-cu 2.3.0 p1: " + text.replace("\n", "\n    "))
        results["signals mac-cu"] -= int([l for l in text.splitlines() if l.startswith("webdriver ")][0].split()[1])

        # Performance: page tree full on page.html, one long-lived process each, in profile 1.
        bh = Lines([str(run.browserctl), "--engine", "extension", "--batch"], run.env)
        bh.call(action="open", url=STATIC, profile=ids[1])
        mc.call(engine="extension", action="open", url=STATIC)
        bh_page = lambda: bh.call(action="page", tree="full", profile=ids[1])
        mc_page = lambda: mc.call(engine="extension", action="page", tree="full")
        sizes = (len(bh_page()["text"]), len(mc_page()["text"]))
        # Each tool measures with its own tab shown (a background tab runs at lower priority).
        star = lambda text: next(l.split()[0] for l in text.splitlines() if len(l.split()) > 1 and l.split()[1] == "*")
        bh_tab = star(bh.call(action="tabs", profile=ids[1])["text"])
        mc_tab = star(mc.call(engine="extension", action="tabs")["text"])
        rounds = []
        for _ in range(3):
            mc.call(engine="extension", action="select_tab", tab=mc_tab)
            m = median_ms(mc_page, a.runs)
            bh.call(action="select_tab", tab=bh_tab, profile=ids[1])
            rounds.append((m, median_ms(bh_page, a.runs)))
        print(f"page tree full on page.html, median of {a.runs} (3 warm-up), mac-cu vs BrowserHub ms: " +
              ", ".join(f"{m:.2f}/{b:.2f}" for m, b in rounds) + f"; output chars {sizes[0]}/{sizes[1]}")
        results["perf"] = rounds
        mc.close()
        bh.close()

        # Socket isolation: closing profile 2 removes only its socket; profile 1 keeps working with the same socket file.
        p1_sock = run.home / "chrome-sockets" / f"{ids[1]}.sock"
        inode = p1_sock.stat().st_ino
        run.stop(1)
        left = run.wait_sockets(run.home, 1)
        print(f"after closing p2: sockets {left}, p1 inode same: {p1_sock.stat().st_ino == inode}")
        if left != [f"{ids[1]}.sock"] or p1_sock.stat().st_ino != inode:
            raise Failed("closing p2 changed p1's socket")
        print("p1 after closing p2:", run.ctl("--profile", ids[1], "tabs").splitlines()[0])
        run.launch(1)
        again = run.wait_sockets(run.home, 2)
        print(f"after reopening p2: sockets {again}, p1 inode same: {p1_sock.stat().st_ino == inode}")
        if p1_sock.stat().st_ino != inode:
            raise Failed("reopening p2 changed p1's socket")
        print("p2 after reopening:", run.ctl("--profile", ids[2], "tabs").splitlines()[0])

        bad = {k: v for k, v in results.items() if k.startswith("signals p") and v != 0}
        if bad:
            raise Failed(f"automation signals: {bad}")
        worst = max(b / m for m, b in rounds)
        print(f"PASS signals other than the harness webdriver: 0 in both profiles; mac-cu {results['signals mac-cu']}; worst latency ratio {worst:.3f}")
        if worst > 1.2:
            raise Failed(f"page latency +{(worst - 1) * 100:.0f}% > 20%")
    except Failed as e:
        print(f"FAIL: {e}", file=sys.stderr)
        return 1
    finally:
        for i in list(run.chromes):
            try:
                run.stop(i)
            except Exception:
                pass
        stop_daemons(run)
        run.kill_all()
        run.done = True
        left = run.everything()
        print(f"processes of this run left: {len(left)}")
        shutil.rmtree(run.dir, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
