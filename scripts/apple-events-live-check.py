#!/usr/bin/env python3
"""Live check of the apple_events engine in the user's own Chrome and Safari (migration plan BH-3), next to the original
mac-cu 6965390 apple_events engine (scripts/build-mac-cu-baseline.sh, BASELINE_ENGINE=apple_events).

For each browser it opens its own test window (never touching the user's windows and tabs), brings it forward, and runs
tabs -> page -> fill -> value -> click -> covered click -> signals.html counts with BrowserHub and then with the baseline,
each on a fresh document. It then checks that a window of the other browser over the test window refuses the click,
that (with --guest-check only) a Chrome Guest window (where "Allow JavaScript from Apple Events" starts off) lists tabs but refuses page, and it
times `page` on Tests/Fixtures/page.html for both tools.

A watchdog thread enforces a deadline and an exact process budget (one main Chrome and one Safari, two Chromes only
while the Guest window is being opened; one daemon for this run's BROWSERHUB_HOME). On failure or interruption it
closes only the windows this run opened and stops only this run's daemon. Run it on an unlocked desktop, alone: it
moves the pointer and types. It does not start while any Chrome or Safari window is open and not minimized (it
counts windows only, reading no title, URL or tab), and checks that again right before it opens its first window.
It starts only after the desktop has had no input for --idle seconds, and before every
step it checks that its test window is still the browser's front window (and, for input, that the browser is the front
app); if a person took over, it stops.
Usage: scripts/apple-events-live-check.py --baseline /tmp/bh3-baseline/mac-cu-baseline [--runs 30] [--deadline 420]
       [--only chrome|safari] [--guest-check]
Before it starts and after it ends it also counts Chrome's and Safari's on-screen windows from the window server (sizes
only), which sees windows AppleScript misses. The Guest check is off by default: after a Guest window, Chrome answered
--new-window with a window AppleScript does not list (live-14, live-15).
"""
import argparse, json, os, queue, re, signal, statistics, subprocess, sys, tempfile, threading, time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SIGNALS = f"file://{ROOT}/Tests/Fixtures/signals.html"
STATIC = f"file://{ROOT}/Tests/Fixtures/page.html"
BROWSERS = {"chrome": ("com.google.Chrome", "Google Chrome"), "safari": ("com.apple.Safari", "Safari")}
BOUNDS = "{80, 80, 1180, 880}"


class Interrupted(RuntimeError):
    pass


class TakenOver(RuntimeError):
    pass


class UserWindowsChanged(RuntimeError):
    pass


# Set while a short-lived second Chrome process hands a request to the running Chrome (the watchdog allows two).
LAUNCHING = threading.Event()


def idle_seconds():
    out = subprocess.run(["ioreg", "-c", "IOHIDSystem"], capture_output=True, text=True).stdout
    return int(re.search(r'"HIDIdleTime" = (\d+)', out).group(1)) / 1e9


def front_bundle():
    asn = subprocess.run(["lsappinfo", "front"], capture_output=True, text=True).stdout.strip()
    m = re.search(r'"([^"]+)"', subprocess.run(["lsappinfo", "info", "-only", "bundleid", asn], capture_output=True, text=True).stdout)
    return m.group(1) if m else ""


def open_windows():
    """Non-minimized windows of Chrome and Safari, counted without reading any title, URL or tab."""
    out = {}
    for bundle, name, minimized in [("com.google.Chrome", "Google Chrome", "minimized is false"),
                                    ("com.apple.Safari", "Safari", "miniaturized is false and visible is true")]:
        if not count(name):
            raise SystemExit(f"{name} is not running. Start it with no windows open; this check does not launch browsers.")
        out[name] = int(osa(f'tell application id "{bundle}" to count (every window whose {minimized})'))
    return out


SCREEN_WINDOWS = None  # compiled scripts/screen-windows.swift


def screen_windows():
    """Sizes of Chrome's and Safari's on-screen windows from the window server (owner and size only, no title). It also
    sees windows AppleScript does not list, such as Chrome's profile picker."""
    global SCREEN_WINDOWS
    if SCREEN_WINDOWS is None:
        folder = Path(tempfile.mkdtemp(prefix="bh-ae-tools."))
        subprocess.run(["swiftc", "-O", "-o", str(folder / "screen-windows"), str(ROOT / "scripts/screen-windows.swift")],
                       check=True, capture_output=True)
        SCREEN_WINDOWS = str(folder / "screen-windows")
    return json.loads(subprocess.run([SCREEN_WINDOWS], capture_output=True, text=True, check=True).stdout)


def headless():
    return len(subprocess.run(["pgrep", "-f", "--", "--headless"], capture_output=True, text=True).stdout.split())


def require_only_the_users_chrome():
    """Exactly one Chrome main process (the user's) and no headless Chrome: another Chrome with the same bundle ID
    takes AppleScript (live-19 failed with -609) and could receive the test's input."""
    chrome, quiet = count("Google Chrome"), headless()
    if chrome != 1 or quiet:
        raise SystemExit(f"Not started: {chrome} Chrome main processes and {quiet} headless Chrome processes are running; "
                         "the check needs exactly the user's one Chrome and no headless Chrome.")


def require_ascii_input():
    """Typing needs an ASCII-capable input source (BrowserHub refuses fill otherwise, migration plan Q4). The check
    does not change it."""
    source = screen_windows()["input source"]
    if not source["ascii"]:
        raise SystemExit(f"Not started: the keyboard input source is {source['name']}. The user switches to an ASCII "
                         "input source such as ABC first; the check does not change it.")


def require_empty_browsers():
    windows, screen = open_windows(), screen_windows()
    screen = {k: v for k, v in screen.items() if k != "input source"}
    if any(windows.values()) or any(screen.values()):
        raise SystemExit(f"Not started: browser windows are open (AppleScript {windows}, on screen {screen}). Close or "
                         "minimize every Chrome and Safari window first; the check then opens and closes only its own windows.")


current = {}  # the test window the next step must act on: {"bundle", "wid"}
INPUT = {"click", "fill", "key"}


def osa(script, timeout=20):
    r = subprocess.run(["osascript", "-e", script], capture_output=True, text=True, timeout=timeout)
    if r.returncode:
        raise RuntimeError(f"osascript: {r.stderr.strip()}")
    return r.stdout.strip()


def count(name):
    return len(subprocess.run(["pgrep", "-x", name], capture_output=True, text=True).stdout.split())


opened = []  # (bundle id, window id) of every window this run opened


def window_states(bundle):
    """{window id: minimized} of the app's windows, read without any title, URL or tab."""
    if not count({"com.google.Chrome": "Google Chrome", "com.apple.Safari": "Safari"}[bundle]):
        return {}
    flag = "miniaturized" if bundle == "com.apple.Safari" else "minimized"
    out = osa(f'tell application id "{bundle}"\nset out to ""\nrepeat with w in windows\n'
              f'set out to out & (id of w) & ":" & ({flag} of w) & ","\nend repeat\nout\nend tell')
    return {i: m == "true" for i, m in (pair.split(":") for pair in out.split(",") if pair)}


def check_user_windows(bundle, before):
    """The user's windows (those open before the test window) keep their number and minimized state."""
    after = window_states(bundle)
    changed = {i: (m, after.get(i)) for i, m in before.items() if after.get(i) != m}
    if changed:
        raise UserWindowsChanged(f"{bundle}: the user's windows changed (id: (before, after) minimized) {changed}; "
                                 "the check stopped and left them as they are")


def open_window(bundle, url):
    before = window_states(bundle)
    if bundle == "com.apple.Safari":
        # Activate first: activation raises the app's last key window, so the test window must be made after it.
        osa(f'tell application id "{bundle}" to activate')
        time.sleep(1.0)
        wid = osa(f'tell application id "{bundle}"\nmake new document with properties {{URL:"{url}"}}\nid of front window\nend tell')
        if wid in before:
            raise UserWindowsChanged(f"Safari answered with an existing window {wid}")
    else:
        # A second Chrome process hands --new-window to the running Chrome, which always makes a new window: no tab
        # joins a minimized user window and none is restored. The new window is the one ID that was not there before.
        LAUNCHING.set()
        try:
            subprocess.run(["open", "-na", "Google Chrome", "--args", "--new-window", url], check=True, timeout=20)
            new = set()
            for _ in range(40):
                time.sleep(0.25)
                new = set(window_states(bundle)) - set(before)
                if new and count("Google Chrome") == 1:
                    break
        finally:
            LAUNCHING.clear()
        if len(new) != 1:
            for w in new:
                opened.append((bundle, w))
            raise RuntimeError(f"expected one new Chrome window, found {len(new)}")
        wid = new.pop()
    opened.append((bundle, wid))
    check_user_windows(bundle, before)
    if bundle == "com.google.Chrome" and front_bundle() != bundle:
        osa(f'tell application id "{bundle}" to activate')  # raises the key window, which is now the test window
        time.sleep(0.5)
    osa(f'tell application id "{bundle}" to set bounds of (first window whose id is {wid}) to {BOUNDS}')
    time.sleep(1.5)
    if osa(f'tell application id "{bundle}" to id of window 1') != wid:
        raise TakenOver(f"the test window {wid} did not stay in front")
    current.update(bundle=bundle, wid=wid)
    return wid


def window_ids(bundle):
    """IDs of the app's windows, read without any title, URL or tab. Never asks an app that is not running."""
    if not count({"com.google.Chrome": "Google Chrome", "com.apple.Safari": "Safari"}[bundle]):
        return set()
    return {i for i in osa(f'tell application id "{bundle}" to get id of windows').replace(" ", "").split(",") if i}


def close_window(bundle, wid):
    try:
        osa(f'tell application id "{bundle}" to close (first window whose id is {wid})')
    except Exception as e:  # already closed
        print(f"  (close {bundle} {wid}: {e})")
    # Opening a window while the last one is still closing fails with -10000, so wait until it is gone.
    for _ in range(40):
        if wid not in window_ids(bundle):
            break
        time.sleep(0.25)
    else:
        # Safari keeps some closed windows in its AppleScript list, not visible (live-14, live-21, live-22). They are
        # recorded, not closed again: closing did not remove them.
        try:
            visible = osa(f'tell application id "{bundle}" to visible of (first window whose id is {wid})', timeout=10)
        except (RuntimeError, subprocess.TimeoutExpired) as e:
            visible = f"not read: {e}"
        if visible == "false":
            lingering.append({"bundle": bundle, "window": wid, "state": "left in the AppleScript list (not visible)"})
        else:
            print(f"  (window {bundle} {wid} still open after 10 s, visible {visible})")
    if (bundle, wid) in opened:
        opened.remove((bundle, wid))
    if current.get("wid") == wid:
        current.clear()


lingering = []  # closed test windows the browser still lists, not visible
# How often each browser left a 1+1 by osascript unanswered in 5 s, and how often a tool's read was asked once more.
# A read unanswered also when asked again ends the call with an error that says so (live-25: the front window's ID).
no_answers = {"Google Chrome": {"1+1 asked": 0, "1+1 unanswered": 0, "tool reads asked again": 0, "tool reads unanswered twice": 0},
              "Safari": {"1+1 asked": 0, "1+1 unanswered": 0, "tool reads asked again": 0, "tool reads unanswered twice": 0}}
steps = []   # every tool call in order: tool, action, ms and error (never the answer text)
stalls = []  # what the run saw when a browser did not answer in time
AX_DIALOG = None  # compiled scripts/ax-test-window-dialog.swift, if it built
STALLED = re.compile(r"did not answer|timed out|-1712")


HOME = None  # this run's BROWSERHUB_HOME, for the daemon's pid
EVIDENCE = Path("/tmp/bh3-evidence")
# How each tool sends page JavaScript (from the code; recorded with a stall).
PATHS = {
    "browserhub": "browserctl daemon: NSAppleScript on one dedicated thread that runs a run loop (AppleScriptThread), one "
                  "at a time; read-only scripts 'with timeout of 5 seconds' and sent once more after a timeout, other "
                  "scripts 20 seconds and never sent again; Chrome 'execute active tab of front window javascript' "
                  "(Chrome's isolated world; no option chooses the world), Safari 'do JavaScript … in current tab of "
                  "front window' (main world)",
    "mac-cu 6965390": "baseline process: NSAppleScript on the main thread (DispatchQueue.main.sync under dispatchMain); "
                      "no 'with timeout' (AppleScript's 120 s default); the same 'active tab of front window' target",
    "osascript": "osascript child process: its main thread; 'execute active tab of (first window whose id is <test "
                 "window>)'",
}


def tab_loading():
    """Chrome's 'loading' of the test window's active tab (the test window only); for Safari, which has no AppleScript
    'loading', its web area's AXLoaded and AXLoadingProgress by accessibility. Or why not read."""
    if not current:
        return "not read (no test window)"
    if current["bundle"] != "com.google.Chrome":
        found = test_window_dialog("web-areas")
        areas = found.get("web areas") if isinstance(found, dict) else None
        if not areas:
            return f"not read: {found}"
        return [{k: a[k] for k in ("loaded", "loading progress") if k in a} or "no loading attributes" for a in areas]
    try:
        return osa(f'tell application id "com.google.Chrome" to loading of active tab of (first window whose id is {current["wid"]})', timeout=10)
    except (RuntimeError, subprocess.TimeoutExpired) as e:
        return f"not read: {e}"


def front_window():
    """Chrome's `id of front window` (the ID only, no title) and whether it is the test window."""
    if not current or current["bundle"] != "com.google.Chrome":
        return "not read (Chrome only)"
    try:
        wid = osa('tell application id "com.google.Chrome" to id of front window', timeout=10)
        return {"id": wid, "is the test window": wid == current["wid"]}
    except (RuntimeError, subprocess.TimeoutExpired) as e:
        return f"not read: {e}"


def one_plus_one(front=False):
    """1+1 straight through osascript, with its time: in the test window's tab (by its ID), or with front=True in
    `active tab of front window`, the target the tools use. 1+1 runs in Chrome's isolated world and leaves nothing."""
    if not current or current["bundle"] != "com.google.Chrome":
        return "not sent (Chrome only)"
    target = "active tab of front window" if front else f'active tab of (first window whose id is {current["wid"]})'
    t = time.perf_counter()
    try:
        answer = osa(f'tell application id "com.google.Chrome" to execute {target} javascript "1+1"', timeout=25)
    except (RuntimeError, subprocess.TimeoutExpired) as e:
        answer = f"FAIL {e}"
    return {"answer": answer, "ms": round((time.perf_counter() - t) * 1000)}


def sample_process(pid, label):
    """Two seconds of `sample` of one of this run's own processes, saved next to the evidence."""
    path = EVIDENCE / f"sample-{label}-{time.strftime('%H%M%S')}.txt"
    try:
        subprocess.run(["sample", str(pid), "2", "-file", str(path)], capture_output=True, timeout=30)
        return str(path) if path.exists() else "no sample file"
    except Exception as e:
        return f"not sampled: {e}"


def stall_report(where, tool=None):
    """Chrome's process state and the test window, and whether a dialog shows in or over the test window (by
    accessibility, roles and frames only). Nothing of the user's windows or tabs is read."""
    report = {"at": where, "test window": dict(current) or None}
    pids = subprocess.run(["pgrep", "-x", "Google Chrome"], capture_output=True, text=True).stdout.split()
    report["Chrome main process (pid stat %cpu elapsed)"] = [
        subprocess.run(["ps", "-o", "pid=,stat=,%cpu=,etime=", "-p", pid], capture_output=True, text=True).stdout.strip() for pid in pids]
    helpers = subprocess.run(["pgrep", "-f", "Google Chrome Helper"], capture_output=True, text=True).stdout.split()
    report["Chrome helper processes"] = len(helpers)
    # Renderer helpers' state and CPU only; which tab each one serves is not read.
    renderers = subprocess.run(["pgrep", "-f", "--", "--type=renderer"], capture_output=True, text=True).stdout.split()
    report["Chrome renderers (stat %cpu), busiest first"] = sorted(
        (subprocess.run(["ps", "-o", "stat=,%cpu=", "-p", pid], capture_output=True, text=True).stdout.split() for pid in renderers),
        key=lambda r: -float(r[1]) if len(r) == 2 else 0)[:8]
    report["dialog in the test window"] = test_window_dialog()
    if tool is not None:
        report["path"] = PATHS.get(tool.name, "?")
        # Is Chrome answering others right after the stall? Then only the tool's own sending was stuck.
        report["front window right after"] = front_window()
        report["1+1 by osascript right after (test window by ID)"] = one_plus_one()
        report["1+1 by osascript right after (active tab of front window)"] = one_plus_one(front=True)
        report["osascript path"] = PATHS["osascript"]
        lock = HOME / "daemon.lock" if HOME else None
        pid = lock.read_text().strip() if tool.name == "browserhub" and lock and lock.exists() else tool.p.pid
        report["sample (2 s, after)"] = sample_process(pid, tool.name.replace(" ", "-"))
        report["tab loading after"] = tab_loading()
    stalls.append(report)


def is_two(answer):
    """Whether osascript's answer to 1+1 is 2 as a number: Chrome answers "2", Safari "2.0" (live-24)."""
    try:
        return float(answer) == 2
    except (TypeError, ValueError):
        return False


def js_answers_in_test_tab():
    """Whether the test tab still runs JavaScript: 1+1 by the test window's ID, at most 5 s, asked once more when it
    does not answer (as the engine does with its reads). Safari runs it in the check's own page's main world, where 1+1
    keeps nothing. Each try's time and answer, and the tab's loading state when a try gets no answer."""
    if not current:
        return {"answers": None}
    target = (f'execute active tab of (first window whose id is {current["wid"]}) javascript "1+1"' if current["bundle"] == "com.google.Chrome"
              else f'do JavaScript "1+1" in current tab of (first window whose id is {current["wid"]})')
    counts = no_answers["Google Chrome" if current["bundle"] == "com.google.Chrome" else "Safari"]
    tries = []
    for _ in range(2):
        counts["1+1 asked"] += 1
        t = time.perf_counter()
        try:
            answer = osa(f'with timeout of 5 seconds\ntell application id "{current["bundle"]}" to {target}\nend timeout', timeout=10)
        except (RuntimeError, subprocess.TimeoutExpired) as e:
            answer = f"no answer: {str(e)[:120]}"
        tries.append({"ms": round((time.perf_counter() - t) * 1000), "answer": answer})
        if is_two(answer):
            break
        counts["1+1 unanswered"] += 1
        tries[-1]["tab loading"] = tab_loading()
    return {"answers": is_two(tries[-1]["answer"]), "tries": tries}


def signal_line():
    """signals.html's activation line, read by accessibility from the check's own page (no JavaScript sent)."""
    found = test_window_dialog("text", "SIGNALS")
    text = found.get("text") if isinstance(found, dict) else None
    if not text:
        return f"not read: {found}"
    lines = text.splitlines()
    pick = [line for line in lines if line.startswith(("SIGNALS", "activationWithoutInput"))]
    return " | ".join(pick) or text[:60]


def test_window_dialog(*mode):
    """Accessibility facts of the current test window (scripts/ax-test-window-dialog.swift): by default dialogs in or
    over it (role, subrole and size only); 'web-areas' for web area frames and their parents; 'text', prefix for the
    check's own page text. Or why not checked."""
    if not (current and AX_DIALOG):
        return "not checked"
    name = {"com.google.Chrome": "Google Chrome", "com.apple.Safari": "Safari"}[current["bundle"]]
    pids = subprocess.run(["pgrep", "-x", name], capture_output=True, text=True).stdout.split()
    if not pids:
        return "not checked: not running"
    x1, y1, x2, y2 = (int(v) for v in BOUNDS.strip("{}").split(","))
    try:
        return json.loads(subprocess.run([AX_DIALOG, pids[0], str(x1), str(y1), str(x2 - x1), str(y2 - y1), *mode],
                                         capture_output=True, text=True, timeout=30).stdout)
    except Exception as e:
        return f"not checked: {e}"


class Lines:
    """A tool that answers one JSON line per request line: browserctl --batch or the baseline. A call that gets no line
    within `limit` seconds is a stall: the check stops that process (one it started), records the call, and starts the
    tool again for the next call. The original waits AppleScript's 120 s default for a browser that does not answer
    (live-23); the check does not wait that long."""

    def __init__(self, name, command, env, limit):
        self.name, self.paged, self.limit, self.command, self.env = name, False, limit, command, env
        self.stalled_calls = 0
        self.start()

    def start(self):
        self.p = subprocess.Popen(self.command, env=dict(os.environ, **self.env), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL, text=True)
        self.lines = queue.Queue()
        threading.Thread(target=lambda out=self.p.stdout, q=self.lines: [q.put(line) for line in out] and None, daemon=True).start()

    def stop(self):
        """Stops this tool's own process (never another), and waits for it."""
        try:
            self.p.kill()
            self.p.wait(timeout=10)
        except Exception:
            pass

    def call(self, args):
        where = f"{self.name} {args.get('action')}"
        if args.get("action") == "page" and not self.paged:
            # Before this tool's first page: the tab's loading state, and 1+1 through osascript as a warm-up (live-14 and
            # live-16, which had it, did not stall).
            self.paged = True
            steps.append({"call": f"{self.name} before first page", "tab loading": tab_loading(), "front window": front_window(),
                          "1+1": one_plus_one()})
        if current:
            try:
                front = osa(f'tell application id "{current["bundle"]}" to id of window 1')
            except (RuntimeError, subprocess.TimeoutExpired) as e:
                stall_report(f"guard before {where}: {e}")
                raise
            if front != current["wid"]:
                raise TakenOver(f"window 1 of {current['bundle']} is {front}, not the test window {current['wid']}")
            if args.get("action") in INPUT and front_bundle() != current["bundle"]:
                raise TakenOver(f"{front_bundle()} is the front app")
        if args.get("action") == "page":
            before = {"front window before": front_window()}
        else:
            before = {}
        # A call still running after 8 s is sampled while it waits (this run's own process only).
        in_flight = {}
        lock = HOME / "daemon.lock" if HOME else None
        pid = (lock.read_text().strip() if self.name == "browserhub" and lock and lock.exists() else self.p.pid)
        timer = threading.Timer(8, lambda: in_flight.update(sample=sample_process(pid, self.name.replace(" ", "-") + "-in-flight")))
        timer.daemon = True
        t = time.perf_counter()
        timer.start()
        if self.p.poll() is not None:
            self.start()
            steps.append({"call": f"{self.name} started again", "after": "its earlier process ended"})
        try:
            self.p.stdin.write(json.dumps(args) + "\n"); self.p.stdin.flush()
            line = self.lines.get(timeout=self.limit)
            r = json.loads(line) if line.strip() else {"error": f"{self.name} answered an empty line"}
        except queue.Empty:
            # No answer within the check's limit: stop this process; the next call starts the tool again.
            timer.cancel()
            self.stalled_calls += 1
            self.stop()
            r = {"error": f"no answer in {self.limit} s (the check's limit); the check stopped this {self.name} process"}
        except (BrokenPipeError, ValueError) as e:
            r = {"error": f"{self.name} process failed: {e}"}
        timer.cancel()
        err = r.get("error")
        steps.append({"call": where, "ms": round((time.perf_counter() - t) * 1000), **({"error": err} if err else {}),
                      **({"front window before": before["front window before"]} if err and before else {}),
                      **({"sample (2 s, in flight at 8 s)": in_flight["sample"]} if in_flight else {})})
        if err and (STALLED.search(err) or "the check's limit" in err):
            stall_report(where, self)
            stalls[-1]["error"] = err
            if "nor when BrowserHub asked once more" in err:
                no_answers["Safari" if "Safari did not answer" in err else "Google Chrome"]["tool reads unanswered twice"] += 1
        retried = [line for line in (r.get("text") or err or "").splitlines() if "asked once more" in line]
        if retried:
            steps[-1]["retried read"] = retried[0]
            stalls.append({"at": where, "retried read": retried[0], "front window": front_window(), "test window": dict(current) or None})
            no_answers["Safari" if "Safari" in retried[0] else "Google Chrome"]["tool reads asked again"] += 1
        return (r.get("text"), err)

    def close(self):
        try:
            self.p.stdin.close(); self.p.wait(timeout=10)
        except Exception:
            self.stop()


def element(page, pattern):
    for line in page.splitlines():
        parts = line.split(" ", 1)
        if len(parts) == 2 and parts[0].isdigit() and parts[1].startswith(pattern):
            return int(parts[0])
    raise AssertionError(f"no element {pattern} in page:\n{page[:600]}")


def read(tool):
    """The page as text, read with page (tree full). js is refused in Safari, so values come from the element lines and
    the page text, the same way for both tools and browsers."""
    text, err = tool.call({"action": "page", "tree": "full", "text_limit": 20000})
    assert text, err
    return text


def field_value(page):
    m = re.search(r'^\d+ input\[text\].*? value="([^"]*)"', page, re.M)
    return m.group(1) if m else ""


def signals(page):
    m = re.search(r"^SIGNALS \d+[\s\S]*?^events: .*$", page, re.M)
    return m.group(0) if m else "no signals block"


def signal_count(text):
    m = re.search(r"SIGNALS (\d+)", text or "")
    return int(m.group(1)) if m else None


def added(now, baseline):
    return None if now is None or baseline is None else now - baseline


def events_line(page):
    m = re.search(r"^events: .*$", page, re.M)
    return m.group(0) if m else "no events line"


def scenario(tool, bundle, out):
    """Fills `out` step by step, so a step that fails leaves the ones before it."""
    wid = open_window(bundle, SIGNALS)
    try:
        tabs, err = tool.call({"action": "tabs"})
        out["tabs"] = "front tab listed" if tabs and re.search(r"^1\.1 \* BrowserHub signals — ", tabs, re.M) else f"FAIL {err or 'test tab not first'}"
        if bundle == "com.google.Chrome":
            # Plain JavaScript in the test tab (Chrome runs it in its isolated world), straight through osascript: tells
            # whether JavaScript in the tab runs at all, apart from the page script and the tool.
            t = time.perf_counter()
            try:
                out["1+1 in the test tab"] = osa(f'tell application id "{bundle}" to execute active tab of (first window whose id is {wid}) javascript "1+1"', timeout=25)
            except (RuntimeError, subprocess.TimeoutExpired) as e:
                out["1+1 in the test tab"] = f"FAIL {e}"
                stall_report("1+1 in the test tab")
            out["1+1 ms"] = round((time.perf_counter() - t) * 1000)
        out["tab loading before page"] = tab_loading()
        # The page's own signal line before BrowserHub or the original sends any JavaScript, by accessibility: tells
        # whether opening the window already set user activation (Safari's activationWithoutInput after page).
        # Safari's line has activationWithoutInput 1 here: opening the window with `make new document` activates the page
        # (live-22, both tools, before any script). That is the baseline; the verdict is what the tool adds to it.
        out["signals before any script (accessibility)"] = before = signal_line()
        baseline = signal_count(before)
        t = time.perf_counter(); page = read(tool); out["page ms"] = round((time.perf_counter() - t) * 1000, 1)
        name, go, covered = element(page, "input[text]"), element(page, 'button "Go"'), element(page, 'button "Covered"')
        time.sleep(0.6)
        out["signals after page"] = signals(read(tool)).split("\n")[0]
        out["signals baseline"] = baseline
        out["signals added by page"] = added(signal_count(out["signals after page"]), baseline)
        for text in ["에이다 ✓", "Ada Lovelace"]:
            # Web area frames around each fill (Safari reported 3634 wide after the first one, live-14 and live-21).
            out[f"web areas before fill {text}"] = test_window_dialog("web-areas")
            t = time.perf_counter(); r = tool.call({"action": "fill", "element": name, "text": text})
            out[f"fill {text}"] = (r[0] or r[1], round((time.perf_counter() - t) * 1000))
            after = read(tool)
            out[f"value after fill {text}"] = field_value(after)
            # Which element took the trusted events (signals.html records each event's target ID).
            out[f"events after fill {text}"] = events_line(after)
            out[f"web areas after fill {text}"] = test_window_dialog("web-areas")
        out["click Go"] = tool.call({"action": "click", "element": go})
        out["click Covered"] = tool.call({"action": "click", "element": covered})
        time.sleep(0.6)
        # A dialog in the page (live-16) blocks its JavaScript for every later step. Dialog windows are recorded (roles,
        # sizes and whether minimized), but the rest is skipped only when the test tab does not answer 1+1 twice in a
        # row (5 s each), whatever the dialog check found (live-22 found the user's minimized window).
        dialog = test_window_dialog()
        if isinstance(dialog, dict) and (dialog.get("dialog windows over it") or dialog.get("dialogs inside it") or dialog.get("over")):
            out["dialog after the clicks"] = dialog
        out["1+1 after the clicks"] = check = js_answers_in_test_tab()
        if check["answers"] is False:
            out["skipped"] = "the rest of this scenario: the test tab did not answer 1+1 twice in 5 s"
            return out
        page = read(tool)
        out["result"] = re.search(r"^Go (.*)$", page, re.M).group(1) if re.search(r"^Go (.*)$", page, re.M) else "?"
        out["covered result"] = "covered not clicked" if "covered not clicked" in page else "covered was clicked" if "covered was clicked" in page else "?"
        out["signals"] = signals(page)
        out["signals added by the end"] = added(signal_count(out["signals"]), baseline)
        out["events at the end"] = events_line(page)
        if bundle == "com.apple.Safari":
            out["js in Safari"] = tool.call({"action": "js", "code": "1"})
    finally:
        close_window(bundle, wid)
    return out


def covered_by_other(tool, bundle, other):
    wid = open_window(bundle, SIGNALS)
    try:
        page, err = tool.call({"action": "page", "tree": "full"}); assert page, err
        go = element(page, 'button "Go"')
        cover = open_window(other, STATIC)
        try:
            # The other browser is the front app and its window lies over the test window; the click must be refused
            # before any input. The guard checks the covered window, not the front app.
            if osa(f'tell application id "{bundle}" to id of window 1') != wid or front_bundle() != other:
                raise TakenOver("the covering setup changed")
            current.clear()
            r = tool.call({"action": "click", "element": go})
        finally:
            close_window(other, cover)
            current.update(bundle=bundle, wid=wid)
        # The covering window of the other app is closed; the click above was refused, so the result must be unchanged.
        # Reading needs only the test window to be the browser's window 1, not the front app.
        if osa(f'tell application id "{bundle}" to id of window 1') != wid:
            raise TakenOver("the test window is no longer window 1")
        current.clear()
        page = read(tool)
        result = "not clicked" if re.search(r"^Go not clicked$", page, re.M) else "clicked"
        return {"click under another window": r, "result": result}
    finally:
        close_window(bundle, wid)


def guest_setting_off(tool, guest):
    before = window_ids("com.google.Chrome")
    guest.set()
    try:
        subprocess.run(["open", "-na", "Google Chrome", "--args", "--guest", STATIC], check=True, timeout=20)
        for _ in range(40):
            time.sleep(0.25)
            now = window_ids("com.google.Chrome")
            if now - before and count("Google Chrome") == 1:
                break
    finally:
        guest.clear()
    new = sorted(now - before)
    assert len(new) == 1, f"guest window not found: {new}"
    opened.append(("com.google.Chrome", new[0]))
    try:
        osa(f'tell application id "com.google.Chrome" to set index of (first window whose id is {new[0]}) to 1')
        time.sleep(0.5)
        tabs, err = tool.call({"action": "tabs"})
        page, page_err = tool.call({"action": "page"})
        return {"tabs": "front tab listed" if tabs and tabs.splitlines()[1].startswith("1.1 *") else f"FAIL {err}",
                "page": page_err if page is None else f"FAIL page answered: {page[:80]}"}
    finally:
        close_window("com.google.Chrome", new[0])


def timing(tool, runs):
    """page timing by the tool's own time (steps' ms; the check's osascript guard before each call is not part of it).
    A failed call is recorded with its number, time and error; after a call that got no answer the tool's remaining
    calls are not sent (live-23: the original waited 120 s on its 18th call). The median is of the calls that worked."""
    times, sizes, failed = [], set(), []
    for n in range(-3, runs):  # three warm-up calls (n < 0), not timed
        text, err = tool.call({"action": "page", "tree": "full"})
        if not text:
            failed.append({"call": n + 1 if n >= 0 else f"warm-up {n + 4}", "ms": steps[-1].get("ms"), "error": err})
            if err and (STALLED.search(err) or "the check's limit" in err):
                failed[-1]["then"] = "the remaining calls of this tool were not sent"
                break
            continue
        if n >= 0:
            times.append(steps[-1]["ms"]); sizes.add(len(text))
        time.sleep(0.1)  # a short pause between runs, outside the timed call
    out = {"samples": len(times), "no answers": sum(1 for f in failed if "then" in f), "failed calls": failed}
    if times:
        out.update({"median ms": round(statistics.median(times), 2), "min": round(min(times), 2), "max": round(max(times), 2),
                    "chars": sorted(sizes)})
    return out


MIN_SAMPLES = 10


def timing_verdict(ours, theirs):
    """PASS or FAIL against the original's median (+20% limit), or NOT COMPARABLE when either has fewer than 10 samples."""
    notes = f"samples {ours['samples']} vs {theirs['samples']}, no answers {ours['no answers']} vs {theirs['no answers']}"
    if ours["samples"] < MIN_SAMPLES or theirs["samples"] < MIN_SAMPLES:
        return f"NOT COMPARABLE: fewer than {MIN_SAMPLES} samples ({notes})"
    a, b = ours["median ms"], theirs["median ms"]
    return f"{'PASS' if a <= b * 1.2 else 'FAIL'}: median {a} ms vs {b} ms ({(a / b - 1) * 100:+.0f}%, limit +20%; {notes})"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--baseline", required=True)
    ap.add_argument("--runs", type=int, default=30)
    ap.add_argument("--deadline", type=float, default=420)
    ap.add_argument("--only")
    ap.add_argument("--guest-check", action="store_true",
                    help="also open a Chrome Guest window to check the setting-off path (after it Chrome may show its profile "
                         "picker instead of new windows, so it is off by default)")
    ap.add_argument("--idle", type=float, default=60, help="seconds without input before starting")
    ap.add_argument("--wait", type=float, default=1800, help="longest wait for an idle desktop")
    a = ap.parse_args()
    require_only_the_users_chrome()
    require_ascii_input()
    require_empty_browsers()
    waited = time.monotonic()
    while idle_seconds() < a.idle:
        if time.monotonic() - waited > a.wait:
            sys.exit(f"The desktop was not idle for {a.idle}s within {a.wait}s; not started.")
        time.sleep(5)
    print(f"idle desktop after {round(time.monotonic() - waited)}s of waiting", file=sys.stderr)
    home = Path(tempfile.mkdtemp(prefix="bh-ae."))
    global HOME
    HOME = home
    subprocess.run(["swift", "build", "-c", "release", "--package-path", str(ROOT), "--product", "browserctl"], check=True, capture_output=True)
    ctl = str(ROOT / ".build/release/browserctl")
    global AX_DIALOG
    built = subprocess.run(["swiftc", "-O", "-o", str(home / "ax-test-window-dialog"), str(ROOT / "scripts/ax-test-window-dialog.swift")],
                           capture_output=True, text=True)
    AX_DIALOG = str(home / "ax-test-window-dialog") if built.returncode == 0 else None
    budget = {"Google Chrome": count("Google Chrome"), "Safari": count("Safari")}
    if budget != {"Google Chrome": 1, "Safari": 1}:
        sys.exit(f"Expected one running Chrome and one Safari, found {budget}.")
    failure, me, done, guest = [], os.getpid(), threading.Event(), LAUNCHING

    def watchdog():
        start = time.monotonic()
        while not done.is_set():
            chrome_limit = 2 if guest.is_set() else 1
            if count("Google Chrome") > chrome_limit or count("Safari") > 1:
                failure.append(f"process budget: Chrome {count('Google Chrome')}, Safari {count('Safari')}"); os.kill(me, signal.SIGTERM); return
            if headless():
                failure.append(f"a headless Chrome started ({headless()} processes)"); os.kill(me, signal.SIGTERM); return
            if time.monotonic() - start > a.deadline:
                failure.append(f"deadline {a.deadline}s"); os.kill(me, signal.SIGTERM); return
            time.sleep(0.2)

    def interrupted(signum, frame):
        raise Interrupted(failure[-1] if failure else f"signal {signum}")

    require_only_the_users_chrome()
    require_empty_browsers()
    signal.signal(signal.SIGTERM, interrupted); signal.signal(signal.SIGINT, interrupted)
    threading.Thread(target=watchdog, daemon=True).start()
    asn = subprocess.run(["lsappinfo", "front"], capture_output=True, text=True).stdout.strip()
    front = re.search(r'"([^"]+)"', subprocess.run(["lsappinfo", "info", "-only", "bundleid", asn], capture_output=True, text=True).stdout).group(1)
    results, tools, error, guest_tool = {}, [], None, None
    try:
        for key, (bundle, _) in BROWSERS.items():
            if a.only and a.only != key:
                continue
            other = BROWSERS["safari" if key == "chrome" else "chrome"][0]
            bh = Lines("browserhub", [ctl, "--engine", "apple_events", "--browser", bundle, "--batch"], {"BROWSERHUB_HOME": str(home)}, limit=60)
            base = Lines("mac-cu 6965390", [a.baseline], {"BASELINE_ENGINE": "apple_events", "BASELINE_HOME": str(home / "baseline")}, limit=30)
            tools += [bh, base]
            # The baseline names the browser in each request; give it the bundle ID through a wrapper.
            base_call = base.call
            base.call = lambda args, c=base_call, b=bundle: c(dict(args, browser=b))
            r = results[key] = {}
            # Timing first: a dialog that the original's scenario may leave (Safari, live-16) cannot block it.
            wid = open_window(bundle, STATIC)
            try:
                # Chrome: the original first (live-10 saw it time out after BrowserHub's runs). Safari: BrowserHub first,
                # because a dialog showed over the test window after the original's runs (live-16, live-20). A pause
                # between the tools; dialogs over the test window are counted after each (roles and frames only).
                order = [("mac-cu 6965390", base), ("browserhub", bh)]
                for name, tool in (order if key == "chrome" else order[::-1]):
                    r[f"page timing {name}"] = timing(tool, a.runs)
                    dialog = test_window_dialog()
                    if isinstance(dialog, dict) and (dialog.get("dialog windows over it") or dialog.get("dialogs inside it")):
                        r[f"dialog after {name} timing"] = {"test window": wid, "dialog windows over it": dialog.get("dialog windows over it"),
                                                             "dialogs inside it": dialog.get("dialogs inside it")}
                    time.sleep(3)
                r["page timing verdict"] = timing_verdict(r["page timing browserhub"], r["page timing mac-cu 6965390"])
            finally:
                close_window(bundle, wid)
            scenario(bh, bundle, r.setdefault("browserhub", {}))
            # The original's failure does not stop the rest: it is recorded and the run goes on (live-23).
            try:
                scenario(base, bundle, r.setdefault("mac-cu 6965390", {}))
            except (AssertionError, RuntimeError, subprocess.TimeoutExpired, json.JSONDecodeError) as e:
                if isinstance(e, (TakenOver, UserWindowsChanged, Interrupted)):
                    raise
                r["mac-cu 6965390"]["failed"] = f"{type(e).__name__}: {str(e)[:300]}"
            if "dialog after the clicks" in r["mac-cu 6965390"]:
                r["mac-cu 6965390"]["on-screen windows after closing the test window"] = screen_windows()
            r["covered by another window"] = covered_by_other(bh, bundle, other)
            if key == "chrome":
                guest_tool = bh
        # Last: after a Guest window Chrome may not open a new window (live-14), so nothing opens one after it.
        if a.guest_check and "chrome" in results:
            before = screen_windows()
            results["chrome"]["setting off (Guest window)"] = guest_setting_off(guest_tool, guest)
            time.sleep(1.0)
            results["chrome"]["on-screen windows around the Guest check"] = {"before": before, "after": screen_windows()}
    except Exception as e:
        error = f"{type(e).__name__}: {e}"
    finally:
        done.set()
        for t in tools:
            try:
                t.close()
            except Exception:
                t.p.kill()
        for bundle, wid in list(opened):
            close_window(bundle, wid)
        lock = home / "daemon.lock"
        if lock.exists():
            pid = lock.read_text().strip()
            if pid.isdigit():
                subprocess.run(["kill", pid], capture_output=True)
        try:
            osa(f'tell application id "{front}" to activate')
        except Exception:
            pass
        left = {"test windows": len(opened), "Chrome": count("Google Chrome"), "Safari": count("Safari")}
        try:
            left["on-screen windows (sizes)"] = {k: v for k, v in screen_windows().items() if k != "input source"}
        except Exception as e:
            left["on-screen windows (sizes)"] = f"not counted: {e}"
    left["test windows left in the browser's list (not visible)"] = lingering
    print(json.dumps({"results": results, "after": left, "failure": failure, "error": error, "stalls": stalls,
                      "no answers": no_answers, "steps": steps},
                     ensure_ascii=False, indent=1))
    sys.exit(1 if error or failure else 0)


if __name__ == "__main__":
    main()
