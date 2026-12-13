#!/usr/bin/env python3
"""Exercise standalone switching, MCP and new local agent processes without a model prompt."""
import argparse
from contextlib import contextmanager
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import threading

ROOT = Path(__file__).resolve().parents[1]
PLUGIN_FILES = (
    ".agents/plugins/marketplace.json", ".claude-plugin/marketplace.json", ".claude-plugin/plugin.json",
    ".codex-plugin/plugin.json", "browserhub.mcp.json", "skills/browserhub/SKILL.md",
    "skills/browserhub/agents/openai.yaml", "LICENSE", "README.md"
)


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def stop(*_):
    raise InterruptedError("Agent check interrupted or exceeded its deadline")


def owned(home):
    rows = subprocess.check_output(["/bin/ps", "-axo", "pid=,comm="], timeout=3, text=True)
    prefix = str(home / ".local/share/browserhub/releases") + "/"
    return [int(pid) for pid, file in (line.strip().split(None, 1) for line in rows.splitlines() if line.strip())
            if file.startswith(prefix) and file.endswith("/libexec/browserctl")]


@contextmanager
def budget(home):
    # Each phase runs a single MCP server. Agent processes can create their own process group.
    done = threading.Event()
    errors = []

    def monitor():
        while not done.wait(.15):
            try:
                require(len(owned(home)) <= 1, "Extra browserctl instance")
            except Exception as failure:
                errors.append(failure)
                os.kill(os.getpid(), signal.SIGALRM)
                return

    worker = threading.Thread(target=monitor, daemon=True)
    worker.start()
    try:
        yield
    finally:
        done.set()
        worker.join()
        left = owned(home)
        for sig in (signal.SIGSTOP, signal.SIGKILL):
            for pid in set(left) & set(owned(home)):
                try:
                    os.kill(pid, sig)
                except ProcessLookupError:
                    pass
        require(not errors and not left, f"Instance watchdog: {errors}, leftover count {len(left)}")


@contextmanager
def process(args, home):
    # No auth env, user plugins, account prompts, desktop input or inherited MCP settings.
    env = dict(HOME=str(home), CFFIXED_USER_HOME=str(home), PATH=os.environ["PATH"], TMPDIR=str(home),
               CODEX_HOME=str(home / ".codex"), CLAUDE_CONFIG_DIR=str(home / ".claude"),
               CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1", DISABLE_AUTOUPDATER="1", LANG="en_US.UTF-8")
    with subprocess.Popen(args, env=env, cwd=home, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, start_new_session=True, text=True) as p:
        try:
            yield p
        finally:
            try:
                p.stdin.close()
                p.wait(timeout=3)
            finally:
                try:
                    os.killpg(p.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass


def run(home, *args, ok=True):
    with process(args, home) as p:
        data = p.communicate(timeout=20)[0]
        require((p.returncode == 0) == ok, f"{args[0]} {args[1]} exited {p.returncode}")
        return data


def rpc(p, i, method, params=None):
    if method.startswith("control/"):
        req = dict(type="control_request", request_id=str(i), request=dict(subtype=method[8:]))
    else:
        req = dict(jsonrpc="2.0", method=method, params=params or {})
        if i is not None:
            req["id"] = i
    p.stdin.write(json.dumps(req) + "\n")
    p.stdin.flush()
    if i is None:
        return
    for line in p.stdout:
        reply = json.loads(line)
        if reply.get("id") == i:
            return reply["result"]
        if reply.get("type") == "control_response" and reply["response"]["request_id"] == str(i):
            return reply["response"]["response"]
    raise RuntimeError(f"No response to {method}")


def verify_mcp(home, cli, modern):
    with process([cli, "mcp"], home) as p:
        info = rpc(p, 1, "initialize", dict(protocolVersion="2025-06-18", capabilities={},
                                            clientInfo=dict(name="browserhub-check", version="1")))
        rpc(p, None, "notifications/initialized")
        tools = rpc(p, 2, "tools/list")["tools"]
        require([t["name"] for t in tools] == ["browser"], "Missing browser tool")
        props = tools[0]["inputSchema"]["properties"]
        require("automated_chrome" in props["engine"]["enum"], "Lost the legacy route")
        if modern:
            require(set(props["backend"]["enum"]) >= {"chromium", "webkit"}, "Missing backends")
        return info["serverInfo"]["version"]


def verify_agents(home, plugin, version):
    run(home, "claude", "plugin", "validate", str(plugin))
    with process(["claude", "-p", "--plugin-dir", str(plugin), "--input-format", "stream-json",
                  "--output-format", "stream-json", "--verbose", "--setting-sources", "user",
                  "--no-session-persistence"], home) as p:
        commands = rpc(p, 1, "control/initialize")["commands"]
        require(any(c["name"] == "browserhub:browserhub" for c in commands), "Claude skill missing")
        for i in range(2, 52):
            statuses = rpc(p, i, "control/mcp_status")["mcpServers"]
            server = next((x for x in statuses if x["name"] == "plugin:browserhub:browserhub"), {})
            if server.get("status") == "connected":
                break
            time.sleep(.15)
        require(server.get("serverInfo", {}).get("version") == version and
                any(t["name"] == "browser" for t in server.get("tools", [])), "Claude tool missing")
        print("PASS Claude Code discovered skill and connected browser tool", version)

    run(home, "codex", "plugin", "marketplace", "add", str(plugin))
    run(home, "codex", "plugin", "add", "browserhub@browserhub", "--json")
    with process(["codex", "app-server"], home) as p:
        rpc(p, 1, "initialize", dict(clientInfo=dict(name="browserhub-check", version="1")))
        rpc(p, None, "initialized")
        skills = rpc(p, 2, "skills/list", dict(cwds=[str(home)], forceReload=True))["data"][0]["skills"]
        require(any(s["name"] == "browserhub:browserhub" and s["enabled"] for s in skills), "Codex skill missing")
        data = rpc(p, 3, "mcpServerStatus/list")["data"]
        require(any(s["pluginId"] == "browserhub@browserhub" and s["serverInfo"]["version"] == version
                    and "browser" in s["tools"] for s in data), "Codex tool missing")
        print("PASS Codex discovered skill and connected browser tool", version)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", required=True, type=Path)
    parser.add_argument("--previous", required=True, type=Path)
    parser.add_argument("--chromium", type=Path, required=True)
    parser.add_argument("--legacy-only", action="store_true", help="Exercise old builds before backend support")
    args = parser.parse_args()
    for sig in (signal.SIGALRM, signal.SIGINT, signal.SIGTERM):
        signal.signal(sig, stop)
    signal.alarm(100)
    with tempfile.TemporaryDirectory(prefix="bh-agent.", dir="/private/tmp") as tmp, budget(Path(tmp)):
        home = Path(tmp)
        (home / ".codex").mkdir()
        plugin = home / "plugin"
        for name in PLUGIN_FILES:
            target = plugin / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / name, target)
        launcher = home / ".local/share/browserhub/bin/browserctl"
        state = launcher.parent.parent / "state"
        installer = ROOT / "scripts/install-standalone.py"

        def install(binary, ok=True, pin=None):
            result = run(home, sys.executable, installer, "--binary", binary.resolve(),
                         "--chromium", args.chromium.resolve(), "--sha256",
                         pin or hashlib.sha256(binary.read_bytes()).hexdigest(), ok=ok)
            if ok:
                return json.loads(result)

        old = install(args.previous)
        require(old["previous"] is None, "Unexpected previous release")
        marker = state / "profile-test"
        marker.write_text("keep")
        old_version = verify_mcp(home, launcher, False)
        install(args.binary, False, "0" * 64)
        with (state / "daemon.lock").open() as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            install(args.binary, False)
        current = install(args.binary)
        require(old["active"] == current["previous"] != current["active"], "Upgrade must use two distinct builds")
        require(install(args.binary)["active"] == current["active"], "Non-idempotent install")
        version = verify_mcp(home, launcher, not args.legacy_only)
        verify_agents(home, plugin, version)
        run(home, sys.executable, installer, "--activate", old["active"])
        require(launcher.resolve().parent.name == old["active"] and verify_mcp(home, launcher, False) == old_version
                and marker.read_text() == "keep" and not (state / "daemon.sock").exists(), "Rollback failed")
    print("PASS isolated installation, hash/lock refusals, upgrade, repeat install, MCP and rollback")
    signal.alarm(0)


if __name__ == "__main__":
    main()
