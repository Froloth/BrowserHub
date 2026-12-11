#!/usr/bin/env python3
"""Registers `browserctl mcp` in a fresh Claude Code run, through flags only, and has it read a page with devtools.

The user's MCP settings are not changed: the server exists only for this run (`--strict-mcp-config --mcp-config`), with
its own BROWSERHUB_HOME. A watchdog enforces a deadline and a budget of one main Chrome and one daemon for that home,
and afterwards kills only those processes and checks that none remain.
Usage: scripts/agent-registration-check.py [--deadline 240] [--model sonnet]
"""
import argparse, json, os, signal, subprocess, sys, tempfile, threading, time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PAGE = f"file://{ROOT}/Tests/Fixtures/page.html"
BIN = ROOT / ".build/release/browserctl"


def pids(pattern):
    return [int(p) for p in subprocess.run(["pgrep", "-f", pattern], capture_output=True, text=True).stdout.split()]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--deadline", type=float, default=240)
    ap.add_argument("--model", default="sonnet")
    a = ap.parse_args()
    subprocess.run(["swift", "build", "-c", "release", "--package-path", str(ROOT), "--product", "browserctl"], check=True, capture_output=True)
    run = Path(tempfile.mkdtemp(prefix="bh-agent."))
    home = run / "home"; home.mkdir()
    profile = home / "devtools-profile"
    config = run / "mcp.json"
    config.write_text(json.dumps({"mcpServers": {"browserhub": {"command": str(BIN), "args": ["mcp"], "env": {"BROWSERHUB_HOME": str(home)}}}}))
    prompt = (f"Use the browser tool of the browserhub MCP server with engine devtools. First open {PAGE}, then call page. "
              "Reply with only the first line of the page result, then the number of elements it reports.")
    cmd = ["claude", "-p", prompt, "--model", a.model, "--strict-mcp-config", "--mcp-config", str(config),
           "--allowedTools", "mcp__browserhub__browser", "--output-format", "json"]
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, cwd=run, start_new_session=True)
    failure = []

    def daemon():
        try:
            pid = int((home / "daemon.lock").read_text().strip())
            os.kill(pid, 0)
            return pid
        except (OSError, ValueError):
            return None

    start = time.monotonic()
    try:
        while proc.poll() is None:
            chromes = [p for p in pids(f"--user-data-dir={profile}")
                       if subprocess.run(["ps", "-o", "comm=", "-p", str(p)], capture_output=True, text=True).stdout.strip().endswith("Google Chrome")]
            if len(chromes) > 1:
                failure.append("more than one main Chrome"); break
            if time.monotonic() - start > a.deadline:
                failure.append(f"deadline {a.deadline}s"); break
            time.sleep(0.2)
    except KeyboardInterrupt:
        failure.append("interrupted")
    finally:
        if proc.poll() is None:
            os.killpg(proc.pid, signal.SIGKILL)
        out, err = proc.communicate()
        quit_out = subprocess.run([str(BIN), "--engine", "devtools", "quit"], env=dict(os.environ, BROWSERHUB_HOME=str(home)),
                                  capture_output=True, text=True, timeout=30)
        if (pid := daemon()):
            os.kill(pid, signal.SIGKILL)
        for p in pids(f"--user-data-dir={profile}"):
            os.kill(p, signal.SIGKILL)
        time.sleep(0.5)
    try:
        reply = json.loads(out)
        answer, turns, cost = reply.get("result", ""), reply.get("num_turns"), reply.get("total_cost_usd")
    except json.JSONDecodeError:
        answer, turns, cost = out.strip() or err.strip(), None, None
    left = len(pids(f"--user-data-dir={profile}")) + (1 if daemon() else 0)
    print(f"claude {subprocess.run(['claude', '--version'], capture_output=True, text=True).stdout.strip()}, model {a.model}, turns {turns}")
    print("answer:", answer)
    print("quit:", (quit_out.stdout or quit_out.stderr).strip())
    print("processes left:", left)
    if failure or "BrowserHub static page" not in answer or left:
        sys.exit("FAIL: " + (failure[-1] if failure else "the page header was not in the answer" if left == 0 else "processes left"))
    print("PASS Claude Code used browserctl mcp with devtools")


if __name__ == "__main__":
    main()
