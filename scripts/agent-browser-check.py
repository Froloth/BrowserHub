#!/usr/bin/env python3
"""Exercise a standalone BrowserHub daemon through real stdio MCP, CLI and a PTY.
Run on an unlocked Mac. No credentials, user profiles or installed daemon involved.
"""

import argparse
import base64
import collections
import fcntl
import hashlib
import http.server
import io
import json
import os
import plistlib
import pty
import re
import secrets
import select
import shutil
import signal
import statistics
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time
import wave
from contextlib import ExitStack, contextmanager
from pathlib import Path

ACTIONS = "tabs open navigate select_tab close_tab back forward reload page click fill key wait js screenshot network response_body console cookies quit".split()


def check(value, reason):
    if not value:
        raise RuntimeError(reason)
    return value


def until(f, timeout=6):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if result := f():
            return result
        time.sleep(0.08)
    raise RuntimeError("observation timeout: " + f.__name__)


@contextmanager
def site(root):
    counts = collections.Counter()
    lock = threading.Lock()

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            if self.path not in ("/accepted", "/covered"):
                self.send_error(404)
                return
            with lock:
                counts[self.path] += 1
            if self.path == "/accepted":
                time.sleep(0.25)
            self.send_response(204)
            self.end_headers()

        def do_GET(self):
            kind = "text/html; charset=utf-8"
            if self.path in ("/page.html", "/queue.html"):
                body = (root / "Tests/Fixtures" / self.path[1:]).read_bytes()
            elif self.path == "/redirect":
                self.send_response(302)
                self.send_header("Location", "/draft")
                self.end_headers()
                return
            elif self.path == "/draft":
                marker = secrets.token_hex(6)
                body = f"""<!doctype html><meta charset=utf-8><title>Draft {marker}</title>
                <h1>Draft {marker}</h1><label>Password<input id=p type=password oninput="if(this.value.length===24)document.getElementById('ready').textContent='Private step ready'"></label>
                <p id=ready></p><label>Memo<input id=m placeholder=Memo></label>
                <button onclick="const r=new XMLHttpRequest(); r.open('POST','/accepted',false); r.send(); document.title='Saved'">Send once</button>
                <span style="position:relative;display:inline-block"><button onclick="fetch('/covered',{{method:'POST'}})">Hidden target</button>
                <span style="position:absolute;inset:0;background:gray"></span></span>
                <a href="{urls[1]}/draft">Second origin</a><a download href="/file">Download</a>
                <input type=file id=upload onchange="this.files[0].text().then(v=>out.textContent=v)">
                <p id=out></p><script>m.oninput=e=>out.textContent=m.value+(e.isTrusted?' trusted':' synthetic');
                setTimeout(()=>out.dataset.ready='yes',150)</script>""".encode()
            elif self.path == "/media":
                body = b"""<!doctype html><title>Offline media</title>
                <audio id=tone muted src="/silence.wav" onended="document.title='Played'"></audio>
                <button onclick="document.getElementById('tone').play()">Play audio</button>
                <script>globalThis.siteOnly = 123; setTimeout(()=>{
                    const b=document.createElement('button'); b.textContent='Delayed'; b.id='later';
                    document.body.appendChild(b)},750)</script>"""
            elif self.path == "/silence.wav":
                audio = io.BytesIO()
                with wave.open(audio, "wb") as wav:
                    wav.setparams((1, 2, 8000, 0, "NONE", "NONE"))
                    wav.writeframes(bytes(4000))
                kind, body = "audio/wav", audio.getvalue()
            elif self.path == "/file":
                kind, body = "application/octet-stream", b"fixture-download"
            else:
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

    with ExitStack() as stack:
        servers = [
            stack.enter_context(http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)) for _ in range(2)
        ]
        urls = ["http://127.0.0.1:" + str(s.server_port) for s in servers]
        for s in servers:
            threading.Thread(target=s.serve_forever, daemon=True).start()
            stack.callback(s.shutdown)
        yield urls, counts


def stop(*args):
    raise RuntimeError("interruption or execution budget exceeded")


@contextmanager
def isolated(a):
    users = plistlib.loads(subprocess.check_output(["ioreg", "-a", "-n", "Root", "-d", "1"], timeout=4))
    check(
        any(
            u.get("kCGSSessionOnConsoleKey") and not u.get("CGSSessionScreenIsLocked")
            for u in users["IOConsoleUsers"]
        ),
        "desktop locked",
    )
    # Use a unique, short executable path and browser profile. Never match a global process name.
    with tempfile.TemporaryDirectory(prefix="bh-", dir="/private/tmp") as tmp:
        home = Path(tmp)
        binary = shutil.copy2(a.bin, home / "browserctl")
        env = dict(
            HOME=tmp,
            CFFIXED_USER_HOME=tmp,
            BROWSERHUB_HOME=str(home / "hub"),
            TMPDIR=tmp,
            PATH="/usr/bin:/bin:/usr/sbin:/sbin",
            TERM="xterm-256color",
            LANG="en_US.UTF-8",
        )
        if a.chromium:
            env["BROWSERHUB_AUTOMATED_CHROME"] = str(a.chromium.resolve())

        def owned():
            rows = subprocess.check_output(["ps", "-axo", "pid=,args="], timeout=3, text=True).splitlines()
            return {
                int(p): cmd
                for line in rows
                if tmp in line
                for p, cmd in [line.strip().split(None, 1)]
                if cmd.startswith(str(binary) + " ") or "--user-data-dir=" + tmp + "/" in cmd
            }

        done = threading.Event()

        def monitor():
            try:
                while not done.wait(0.15):
                    cmds = list(owned().values())
                    check(
                        sum(x.startswith(str(binary) + " ") for x in cmds) <= 4, "4 clients including daemon"
                    )
                    check(sum(x.startswith(str(binary) + " daemon") for x in cmds) <= 1, "duplicate daemon")
                    check(
                        sum("--user-data-dir=" in x and "--type=" not in x for x in cmds) <= 1,
                        "duplicate browser",
                    )
            except Exception as e:
                print("watchdog", e, file=sys.stderr)
                os.kill(os.getpid(), signal.SIGTERM)

        guard = threading.Thread(target=monitor, daemon=True)
        for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGALRM):
            signal.signal(sig, stop)
        signal.alarm(120)
        guard.start()
        try:
            yield binary, env, owned
        finally:
            signal.alarm(0)
            done.set()
            guard.join(4)
            for sig in (signal.SIGINT, signal.SIGTERM):
                signal.signal(sig, signal.SIG_IGN)
            for pid, cmd in owned().items():
                if cmd.startswith(str(binary) + " daemon"):
                    try:
                        os.kill(pid, signal.SIGTERM)
                    except ProcessLookupError:
                        pass
            for _ in range(60):
                if not owned():
                    break
                time.sleep(0.1)
            rest = owned()
            for sig in (signal.SIGSTOP, signal.SIGKILL):
                for pid in rest:
                    try:
                        os.kill(pid, sig)
                    except ProcessLookupError:
                        pass
            print("cleanup forced", len(rest), "remaining", len(owned()), flush=True)
            check(not rest and not owned(), "unexpected residual processes")


class Agent:
    def __init__(self, exe, env, engine):
        self.engine = engine
        self.options = {"backend": engine} if engine in ("chromium", "webkit") else {"engine": engine}
        self.info = {}
        self.ref = None
        self.p = subprocess.Popen(
            [exe, "mcp"],
            env=env,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            start_new_session=True,
        )
        self.seq = 0
        self.rpc(
            "initialize",
            dict(protocolVersion="2025-06-18", capabilities={}, clientInfo=dict(name="fixture", version="1")),
        )
        self.p.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n')

    def rpc(self, method, params):
        self.seq += 1
        self.p.stdin.write(json.dumps(dict(jsonrpc="2.0", id=self.seq, method=method, params=params)) + "\n")
        self.p.stdin.flush()
        check(select.select([self.p.stdout], [], [], 42)[0], "MCP timed out " + method)
        obj = json.loads(self.p.stdout.readline())
        check(obj["id"] == self.seq, "response id mismatch")
        return obj["result"]

    def call(self, action, negative=False, **kw):
        if "backend" in self.options and action in ("click", "fill") and self.ref:
            kw.setdefault("ref", self.ref)
        result = self.rpc(
            "tools/call",
            dict(name="browser", arguments=dict(dict(self.options, session="live"), action=action, **kw)),
        )
        self.info = result.get("structuredContent", {})
        text = " ".join(c.get("text", "") for c in result["content"])
        check(bool(result.get("isError")) == negative, action + " unexpected outcome: " + text[:210])
        if action == "page" and "backend" in self.options and not negative:
            self.ref = check(re.search(r"(?m)^ref: (.+)$", text), "missing page ref")[1]
        if action == "screenshot" and not negative:
            check(
                any(
                    c.get("type") == "image"
                    and len(c["data"]) > 200
                    and base64.b64decode(c["data"], validate=True).startswith(b"\xff\xd8")
                    for c in result["content"]
                ),
                "no screenshot",
            )
        return text

    def close(self):
        self.p.stdin.close()
        try:
            self.p.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.p.kill()
            self.p.wait()
            raise


def ref(page, name):
    for line in page.splitlines():
        if (m := re.match(r"^\s*\[?(\d+)\]?\s+", line)) and re.search(name, line, re.I):
            return int(m[1])
    raise RuntimeError("missing " + name + " in " + page[:450])


def preflight(exe, env, owned):
    for args, expected in [
        (("--version",), 0),
        (("--native-host",), 0),
        (("chrome-extension://other/",), 1),
        (("--native-check",), 2),
        (("--unsupported-launch",), 2),
    ]:
        run = subprocess.run(
            [exe, *args],
            env=dict(env, MAC_CU_NATIVE_CHECK_CHILD="1"),
            capture_output=True,
            input=b"",
            timeout=5,
        )
        check(run.returncode == expected and not owned(), "standalone dispatch failed " + args[0])
    print("standalone dispatch passed")


def profiles(a, exe, env, urls, owned):
    check(a.engine in ("chromium", "webkit"), "select independent backend")

    def visit(name, expected="", seed=""):
        agent = Agent(exe, env, a.engine)
        agent.options["profile"] = name
        if a.engine == "webkit":
            agent.options["presentation"] = "offscreen"
        call = agent.call
        try:
            call("open", url=urls[0] + "/draft")
            until(lambda: "Draft" in call("page"))
            read = "(localStorage.getItem('probe')||'empty')+'|'+(document.cookie||'empty')"
            wanted = f"{expected}|marker=sample-{expected}" if expected else "empty|empty"
            check(wanted in call("js", code=read), "wrong profile " + name)
            if seed:
                call(
                    "js",
                    code=f"localStorage.setItem('probe','{seed}');document.cookie='marker=sample-{seed}; Max-Age=3600; Path=/';true",
                )
                check(f"{seed}|marker=sample-{seed}" in call("js", code=read), "failed to set marker")
                cookies = call("cookies")
                check("marker" in cookies and f"sample-{seed}" not in cookies, "cookie missing or unredacted")
                time.sleep(1)
            call("quit")
        finally:
            agent.close()
        print(name, "retained" if expected else "empty")

    for name in ("alpha", "beta", "private"):
        visit(name, seed=name)
    visit("private")
    subprocess.run([exe, "daemon", "stop"], env=env, timeout=12, capture_output=True, check=True)
    until(lambda: not owned())
    for name in ("alpha", "beta"):
        visit(name, expected=name)
    defaults(a, exe, env, urls, owned)


def defaults(a, exe, env, urls, owned):
    """A session without profile or presentation: hidden, its own persistent profile, conflicts refused."""
    read = "(localStorage.getItem('probe')||'empty')"
    cli = lambda *args: subprocess.run([exe, *args], env=env, timeout=15, text=True, capture_output=True)

    def session(name, seed="", expected="empty", keep=False, **options):
        agent = Agent(exe, env, a.engine)
        agent.options.update(options)
        call = lambda action, **kw: agent.call(action, session=name, **kw)
        try:
            call("open", url=urls[0] + "/draft")
            until(lambda: "Draft" in call("page"))
            check(expected in call("js", code=read), f"session {name} expected {expected}")
            if seed:
                call("js", code=f"localStorage.setItem('probe','{seed}');true")
            if keep:
                return agent
            call("quit")
        except BaseException:
            agent.close()
            raise
        agent.close()

    generated = "bh-auto-" + hashlib.sha256("live".encode()).hexdigest()[:24]
    holder = session("live", seed="default-live", keep=True)
    try:
        if a.engine == "chromium":
            profile = env["BROWSERHUB_HOME"] + "/profiles/" + generated
            cmds = list(owned().values())
            check(any("--user-data-dir=" + profile in x and "--headless" in x for x in cmds), "default not hidden")
        else:
            status = cli("browser", "--backend", "webkit", "--session", "live", "control", "status").stdout
            check("offscreen" in status and "profile " + generated in status, "default not hidden: " + status[:160])
        # Generated names are reserved; live cannot switch profile or presentation.
        holder.call("open", negative=True, session="work", profile=generated, url=urls[0] + "/draft")
        holder.call("page", negative=True, profile="beta")
        holder.call("page", negative=True, presentation="visible")
        holder.call("page")
        holder.call("quit")
    finally:
        holder.close()
    session("other", expected="empty")
    session("Live", expected="empty")
    subprocess.run([exe, "daemon", "stop"], env=env, timeout=12, capture_output=True, check=True)
    until(lambda: not owned())
    session("live", expected="default-live")
    session("live", expected="empty", profile="private")
    print("default session: hidden, own persistent profile, conflicts refused, private kept")


def equal_tabs(call, page, url):
    def active():
        return check(re.search(r"(?m)^(\S+) \* .*Draft", call("tabs")), "selected tab")[1]

    call("navigate", url=url)
    until(lambda: "Draft" in page())
    first = active()
    call("open", url=url)
    until(lambda: "Draft" in page())
    second = active()
    check(first != second, "same tab")
    call("select_tab", tab=first)
    check(active() == first, "wrong selection")
    call("close_tab", tab=second)
    check(
        active() == first and not re.search("^" + re.escape(second) + " ", call("tabs"), re.M), "wrong close"
    )
    print("equal-URL tabs passed")


def run(a):
    schema = json.loads((a.root / "Tests/Fixtures/schema-v2.json").read_text())
    check(len(schema["commands"]) == 73, "CLI baseline drift")
    with isolated(a) as (exe, env, owned), site(a.root) as (urls, counts), ExitStack() as stack:
        preflight(exe, env, owned)
        if a.profiles:
            profiles(a, exe, env, urls, owned)
            return
        agent = Agent(exe, env, a.engine)
        stack.callback(agent.close)
        # Rows compare against the AB-01 baseline: one private session each, whatever the backend defaults are.
        if "backend" in agent.options:
            agent.options["profile"] = "private"
        if a.engine == "webkit":
            agent.options["presentation"] = a.presentation
        tools = agent.rpc("tools/list", {})["tools"]
        props = next(t for t in tools if t["name"] == "browser")["inputSchema"]["properties"]
        expected = ACTIONS + (["wrong"] if a.mutate else [])
        actual = props["action"]["enum"]
        check(
            [k for k in actual if k not in ("capabilities", "control")] == expected,
            "MCP action contract mismatch",
        )
        check(len(actual) == len(set(actual)), "duplicate action")
        if "backend" in agent.options:
            check(a.engine in props["backend"]["enum"], "missing backend selector")
            print("capabilities:", agent.call("capabilities")[:160])
        print(
            "MCP actions",
            len(expected),
            "CLI commands",
            len(schema["commands"]),
            "routes",
            props["engine"]["enum"],
        )
        cli = lambda *args: subprocess.run([exe, *args], env=env, timeout=15, text=True, capture_output=True)
        call = agent.call
        page = lambda: call("page", tree="full")
        start = time.monotonic()
        call("open", url=urls[0] + "/page.html")
        text = page()
        print(
            "cold open + page ms",
            round((time.monotonic() - start) * 1000, 1),
            "page bytes",
            len(text.encode()),
        )
        if a.chromium:
            check(
                any(
                    x.startswith(str(a.chromium.resolve()) + " ") and "--user-data-dir=" in x
                    for x in owned().values()
                ),
                "wrong runtime",
            )
        timings = []
        for _ in range(8):
            t = time.monotonic()
            text = page()
            timings.append(round((time.monotonic() - t) * 1000, 2))
        print("page ms min/median/max", min(timings), statistics.median(timings), max(timings), "n=8")
        (daemon,) = [pid for pid, cmd in owned().items() if cmd.startswith(str(exe) + " daemon")]
        print(
            "daemon only RSS KiB",
            int(subprocess.check_output(["ps", "-o", "rss=", "-p", str(daemon)], timeout=3)),
        )
        check("Static page" in text, "missing static page")
        if a.engine == "webkit" and a.presentation == "offscreen":
            call("screenshot")
            call("fill", negative=True, element=ref(text, "Name"), text="blocked")
            check("blocked" not in page(), "offscreen fill changed page")
            result = agent.rpc(
                "tools/call",
                dict(
                    name="browser",
                    arguments=dict(
                        agent.options,
                        session="live",
                        action="click",
                        ref=agent.ref,
                        element=ref(text, '"Go"'),
                    ),
                ),
            )
            print("offscreen click", result.get("isError", False))
            check(result.get("isError"), "offscreen input was permitted")
            check(("clicked with" in page()) != bool(result.get("isError")), "offscreen effect mismatch")
            call("click", negative=True, element=ref(page(), "Covered"))
            call("quit")
            return
        if "backend" in agent.options:
            old = agent.ref
            call("reload")
            text = page()
            call("click", negative=True, element=ref(text, '"Go"'), ref=old)
            check("clicked with" not in page(), "stale input")
            call("click", negative=True, session="not-live", element=ref(text, '"Go"'), ref=agent.ref)
            call("control", negative=True, op="take")
            call("control", negative=True, op="take", _interface="terminal")
            call("page", negative=True, engine="extension")
            print("stale page, wrong session and MCP takeover refused")
        call("fill", element=ref(text, "name|your name"), text="sample")
        call("click", element=ref(page(), '"Go"'))
        check("clicked with sample" in page(), "fill and click")
        print("covered:", call("click", negative=True, element=ref(page(), "Covered"))[:120])
        check("covered was clicked" not in page(), "covered input dispatched")
        call("screenshot")
        call("navigate", url=urls[0] + "/queue.html")
        for button in "ABC":
            call("click", element=ref(page(), '"' + button + '"'))
        check("A,B,C" in page(), "queue order")
        print("static + queue passed", flush=True)
        if a.engine in ("chromium", "webkit"):
            concurrent(exe, env, agent, page, call)
        call("navigate", url=urls[0] + "/redirect")
        text = page()
        marker = check(re.search("Draft ([a-f0-9]{12})", text), "missing marker")[1]
        call("fill", element=ref(text, "Memo"), text="unsent-draft")
        check("unsent-draft trusted" in page(), "missing draft or untrusted input")
        call("key", key="ArrowLeft")
        until(lambda: "11" in call("js", code="document.getElementById('m').selectionStart"))
        call("click", negative=True, element=ref(page(), "Hidden target"))
        check(counts["/covered"] == 0, "covered dispatched")
        if a.engine in ("automated_chrome", "chromium"):
            snap = cli("snapshot", "--session", "live")
            check(
                marker in snap.stdout and "unsent-draft" in snap.stdout, "CLI mismatch " + snap.stderr[:160]
            )
            if not a.fault:
                handoff(exe, env, agent, marker)
        else:
            if not a.fault:
                handoff(exe, env, agent, marker)
            ctrl = ("browser", "--backend", "webkit", "--session", "live", "control")
            check(cli(*ctrl, "take", "--owner", "terminal").returncode == 0, "take failed")
            for action in ("page", "screenshot", "reload"):
                call(action, negative=True)
            check(cli(*ctrl, "release", "--owner", "wrong").returncode != 0, "wrong owner released")
            check(cli(*ctrl, "release", "--owner", "terminal").returncode == 0, "handback failed")
            print("WebKit private handoff passed")
        if not a.fault and a.engine in ("chromium", "webkit"):
            # A one-shot controlling process has already exited on return. Losing it must not resume input.
            ctrl = ("browser", "--backend", a.engine, "--session", "live", "control")
            check(cli(*ctrl, "take", "--owner", "lost").returncode == 0, "take by short-lived owner")
            call("page", negative=True)
            call("reload", negative=True)
            check(cli(*ctrl, "release", "--owner", "other").returncode != 0, "wrong owner succeeded")
            check(cli(*ctrl, "release", "--owner", "other", "--force").returncode == 0, "terminal recovery")
            print("loss of controller, explicit recovery passed")
        check(marker in page() and "unsent-draft" in page(), "handoff lost state")
        if a.engine in ("chromium", "webkit"):
            check(
                cli("browser", "--backend", a.engine, "--session", "live", "tabs").returncode == 0,
                "CLI tabs failed",
            )
            check(marker in call("tabs"), "selected tab changed")
        if a.fault:
            interrupt_reply(agent, exe, owned, counts, page)
            return
        call("click", element=ref(page(), "Send once"))
        until(lambda: counts["/accepted"] == 1)
        if a.extended:
            inspect_features(agent, page, cli, env, urls)
        call("click", element=ref(page(), "Second origin"))
        until(lambda: marker not in page() and "Draft" in page())
        if a.extended:
            check(
                "origin-one" not in call("js", code="localStorage.getItem('marker')"),
                "cross origin disclosure",
            )
        call("back")
        check("Draft" in page(), "history back")
        call("forward")
        check("Draft" in page(), "history forward")
        call("reload")
        check("Draft" in page(), "reload")
        check(counts["/accepted"] == 1 and not counts["/covered"], "unexpected effects")
        print("cross-origin + single effect passed")
        if a.extended:
            equal_tabs(call, page, urls[0] + "/draft")
            call("navigate", url=urls[0] + "/media")
            call("wait", selector="#later", seconds=4)
            check("Delayed" in page(), "delayed button missing")
            check("undefined" in call("js", code="typeof globalThis.siteOnly"), "page globals leaked")
            call("click", element=ref(page(), "Play audio"))
            until(lambda: "Played" in call("tabs"))
            print("delayed control, isolated script, silent audio ended")
        if a.public:
            call("navigate", url="https://example.com/")
            check("Example Domain" in page(), "public reading failed")
            print("public reading passed")
        call("quit")


def concurrent(exe, env, agent, page, call):
    # Both workers read before either click; the fixture holds each button for 400 ms.
    from concurrent.futures import ThreadPoolExecutor

    other = Agent(exe, env, agent.engine)
    try:
        a = ref(page(), '"A"')
        b = ref(other.call("page", tree="full"), '"B"')
        with ThreadPoolExecutor(2) as threads:
            first = threads.submit(call, "click", element=a)
            time.sleep(0.12)
            second = threads.submit(other.call, "click", element=b)
            first.result()
            second.result()
        check("A,B,C,A,B" in page(), "interleaved writes")
        print("two clients: ordered effects", second.done())
    finally:
        other.close()


def inspect_features(agent, page, cli, env, urls):
    call = agent.call
    check("Draft" in call("tabs") or "Saved" in call("tabs"), "tab identity")
    call("wait", selector="#out[data-ready]", seconds=3)
    call("js", code="localStorage.setItem('marker','origin-one');document.title")
    check("origin-one" in call("js", code="localStorage.getItem('marker')"), "storage read")
    if agent.engine != "webkit":
        home = Path(env["HOME"])
        upload = home / "sample.txt"
        upload.write_text("fixture-upload")
        up = cli("upload", "css=#upload", str(upload), "--session", "live")
        check(up.returncode == 0, "upload " + up.stderr[:160])
        until(lambda: "fixture-upload" in page())
        call("click", element=ref(page(), "Download"))
        until(lambda: any(f.read_bytes() == b"fixture-download" for f in home.rglob("file") if f.is_file()))
        pdf = home / "report.pdf"
        export = cli("pdf", "--session", "live", "--output", str(pdf))
        check(export.returncode == 0 and pdf.read_bytes().startswith(b"%PDF-"), "pdf " + export.stderr[:180])
        print("upload, download bytes, PDF header passed")
        network = call("network")
        check("/accepted" in network, "fixture request not recorded")
        print("network record found")
    else:
        for name in ("network", "console", "response_body"):
            call(name, negative=True, request_id="fixture")
            check("unsupported" in str(agent.info).lower(), "not a typed unsupported result")
    for title, script in [
        ("media", "typeof RTCPeerConnection"),
        ("WebAuthn", "typeof PublicKeyCredential"),
        ("PiP", "typeof document.pictureInPictureEnabled"),
        ("service worker", "typeof navigator.serviceWorker"),
    ]:
        print("API presence only", title, call("js", code=script).splitlines()[-1][:80])


def interrupt_reply(agent, exe, owned, counts, page):
    # Block the submit handler on the fixture so a single accepted effect precedes the lost reply.
    def cut():
        until(lambda: counts["/accepted"] == 1)
        (daemon,) = [pid for pid, cmd in owned().items() if cmd.startswith(str(exe) + " daemon")]
        os.kill(daemon, signal.SIGKILL)

    kill = threading.Thread(target=cut)
    kill.start()
    try:
        if agent.engine == "webkit":
            # The view acknowledges native click dispatch before the page's handler runs.
            # Block the MCP js reply itself on the same fixture POST for this failure case.
            agent.call(
                "js",
                negative=True,
                code="(()=>{const r=new XMLHttpRequest();r.open('POST','/accepted',false);r.send();return r.status})()",
            )
        else:
            agent.call("click", negative=True, element=ref(page(), "Send once"))
    finally:
        kill.join(7)
    check(agent.info.get("effect") in ("unverifiable", "unknown"), "lost reply was not uncertain")
    time.sleep(0.5)
    check(counts["/accepted"] == 1 and counts["/covered"] == 0, "submission repeated")
    print("lost reply, one accepted submission, no retry")


def handoff(exe, env, agent, marker):
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 130, 0, 0))
    webkit = agent.engine == "webkit"
    command = (
        [sys.executable, Path(__file__).with_name("webkit-terminal.py"), "--bin", exe, "--session", "live"]
        if webkit
        else [exe, "tui", "--session", "live"]
    )
    proc = subprocess.Popen(command, stdin=slave, stdout=slave, stderr=slave, env=env, start_new_session=True)
    os.close(slave)
    buf = bytearray()

    def drain():
        while select.select([master], [], [], 0.04)[0]:
            try:
                chunk = os.read(master, 8192)
                if not chunk:
                    break
                buf.extend(chunk)
            except OSError:
                break
        return marker.encode() in buf

    try:
        until(drain)
        check(b"unsent-draft" in buf, "terminal missing draft")
        old = agent.ref
        os.write(master, b"t")
        time.sleep(0.6)
        drain()
        started = time.monotonic()
        msg = agent.call("navigate", negative=True, url="about:blank")
        check(re.search(r"human|control|person|takeover", msg, re.I), "unexpected rejection " + msg[:80])
        print("human refusal ms", round((time.monotonic() - started) * 1000, 1))
        if "backend" in agent.options:
            for op in ("page", "screenshot", "js"):
                agent.call(op, negative=True, code="document.title")
            agent.call("control", negative=True, op="release", force=True)
            if agent.engine == "chromium":
                legacy = Agent(exe, env, "automated_chrome")
                try:
                    legacy.call("page", negative=True)
                finally:
                    legacy.close()
        secret = secrets.token_hex(12).encode()
        if not webkit:

            def saw(needle):
                drain()
                return needle in buf

            os.write(master, b"j\r")
            until(lambda: saw(b"masked input"))
            os.write(master, secret + b"\r")
            until(lambda: saw(b"human typed 24 chars"))
            check(secret not in buf, "private value in terminal")
        os.write(master, b"h\n" if webkit else b"h")
        time.sleep(0.6)
        drain()
        os.write(master, b"q")

        # curses restores the terminal with TCSADRAIN. Keep consuming PTY output through exit.
        def detached():
            drain()
            return proc.poll() is not None

        until(detached)
        check(proc.returncode == 0, "terminal exited with error")
        if "backend" in agent.options:
            agent.call("click", negative=True, element=1, ref=old)
        if not webkit:
            surface = agent.call("page", tree="full").encode()
            events = subprocess.run(
                [exe, "events", "--session", "live"], env=env, timeout=5, capture_output=True, check=True
            )
            check(b"Private step ready" in surface, "private step failed")
            check(secret not in surface + buf + events.stdout + events.stderr, "private value leaked")
            for path in Path(env["BROWSERHUB_HOME"]).rglob("*.log"):
                check(secret not in path.read_bytes(), "private value in log")
            print("private input accepted and redacted")
        print("PTY takeover and refusal passed")
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
        os.close(master)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin", type=Path, required=True)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--engine", default="automated_chrome")
    parser.add_argument("--chromium", type=Path)
    parser.add_argument("--mutate", action="store_true")
    # Explicit for WebKit runs; the backends' own default (offscreen) is checked by --profiles.
    parser.add_argument("--presentation", choices=("visible", "offscreen"), default="visible")
    parser.add_argument("--fault", action="store_true")
    parser.add_argument("--extended", action="store_true")
    parser.add_argument("--profiles", action="store_true")
    parser.add_argument("--public", action="store_true")
    run(parser.parse_args())
