#!/usr/bin/env python3
"""Compares the `browser` tool of `browserctl mcp` tools/list with mac-cu 3.0.0's, and checks its size.

BrowserHub adds exactly what the owner decided for BH-7.4: the `automated_chrome` engine and its optional `session`
argument, within ADDED_BYTES more bytes. The agent browser plan (AB-04) adds exactly two optional properties, `backend`
(enum chromium, webkit) and `ref`, checked separately within BACKEND_BYTES. Everything else must match.

The mac-cu definition comes from mac-pilot `main` main.swift: its schema helpers and the `browser` toolDef are cut out
and run as a Swift script that prints the JSON, so nothing of mac-cu is built or started and no daemon is reached.
browserctl answers initialize and tools/list without starting its daemon (only tools/call does).
Usage: scripts/check-mcp-tools.py [--mac-pilot /path/to/mac-pilot] [--ref main] [--bin PATH]
--bin takes a browserctl that is already built (for example by eyebuild) instead of a debug build inside the repository.
--mac-pilot defaults to the sibling checkout ../mac-pilot; a worktree without that sibling must pass it.
"""
import argparse, json, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = "mac-computer-use/skills/mac-computer-use/scripts/mac-cu-src/main.swift"
ADDED_ENGINES = ["automated_chrome"]
ADDED_PROPERTIES = {"session": "string"}
# The engine value, the session property and one description sentence saying sites can detect the automated Chrome.
ADDED_BYTES = 256
# AB-04: the two backend properties, as JSON-Schema fragments, and their own byte budget: 316 bytes measured with
# their descriptions on 2026-12-13 (docs/AGENT_SETUP.md), plus 4 bytes of slack.
BACKEND_PROPERTIES = {"backend": {"type": "string", "enum": ["chromium", "webkit"]}, "ref": {"type": "string"}}
BACKEND_BYTES = 320


def mac_cu_browser(repo, ref):
    main = subprocess.run(["git", "-C", repo, "show", f"{ref}:{SRC}"], check=True, capture_output=True, text=True).stdout
    helpers = main[main.index("private func p("):main.index("private let guidesP")]
    start = main.index('    toolDef("browser"')
    end = main.index('req: ["action"]),', start) + len('req: ["action"])')
    script = ("import Foundation\n" + helpers.replace("private ", "")
              + 'let engines = ["apple_events", "extension", "devtools"]\n'
              + 'let treeP: [String: Any] = ' + main[main.index("private let treeP: [String: Any] = ") + len("private let treeP: [String: Any] = "):].split("\n", 1)[0] + "\n"
              + "let browser = " + main[start:end].strip() + "\n"
              + 'print(String(decoding: try! JSONSerialization.data(withJSONObject: browser, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self))\n')
    with tempfile.TemporaryDirectory() as d:
        path = Path(d) / "browser.swift"
        path.write_text(script)
        out = subprocess.run(["swift", str(path)], check=True, capture_output=True, text=True, timeout=300).stdout
    return json.loads(out)


def browserhub_tools(binary=None, default=None):
    if binary is None:
        subprocess.run(["swift", "build", "--package-path", str(ROOT), "--product", "browserctl"], check=True, capture_output=True)
        binary = ROOT / ".build/debug/browserctl"
    lines = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
             {"jsonrpc": "2.0", "id": 2, "method": "tools/list"}]
    with tempfile.TemporaryDirectory() as home:
        out = subprocess.run([str(binary), "mcp"], input="".join(json.dumps(l) + "\n" for l in lines),
                             capture_output=True, text=True, timeout=30, env={"BROWSERHUB_HOME": home, "PATH": "/usr/bin:/bin",
                                  **({"BROWSERHUB_DEFAULT_BACKEND": default} if default else {})}).stdout
        if (Path(home) / "daemon.lock").exists():
            sys.exit("FAIL: tools/list started the daemon")
    replies = {r["id"]: r for r in map(json.loads, out.splitlines())}
    return replies[1]["result"], replies[2]["result"]["tools"]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mac-pilot", help="mac-pilot checkout (default: the sibling ../mac-pilot)")
    ap.add_argument("--ref", default="main")
    ap.add_argument("--bin", type=Path)
    a = ap.parse_args()
    if a.mac_pilot is None:
        sibling = ROOT.parent / "mac-pilot"
        if not (sibling / ".git").exists():
            ap.error(f"no sibling mac-pilot checkout at {sibling}; pass --mac-pilot")
        a.mac_pilot = str(sibling)
    theirs = mac_cu_browser(a.mac_pilot, a.ref)
    init, tools = browserhub_tools(a.bin.resolve() if a.bin else None)
    fails = []
    if [t["name"] for t in tools] != ["browser"]:
        fails.append(f"tools/list names {[t['name'] for t in tools]}")
    full = tools[0]
    size = lambda t: len(json.dumps(t, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode())
    # The AB-04 properties are checked on their own; the BH-7.4 comparison below runs without them.
    for key, expected in BACKEND_PROPERTIES.items():
        got = full["inputSchema"]["properties"].get(key)
        if got is None or {k: got.get(k) for k in expected} != expected or not got.get("description"):
            fails.append(f"{key} is {got}, expected {expected} with a description")
    ours = json.loads(json.dumps(full))
    for key in BACKEND_PROPERTIES:
        ours["inputSchema"]["properties"].pop(key, None)
    backend_bytes = size(full) - size(ours)
    if backend_bytes > BACKEND_BYTES:
        fails.append(f"backend and ref add {backend_bytes} bytes (limit {BACKEND_BYTES})")
    tp, op = theirs["inputSchema"]["properties"], ours["inputSchema"]["properties"]
    if tp["action"]["enum"] != op["action"]["enum"]:
        fails.append(f"action enum differs: {op['action']['enum']} vs {tp['action']['enum']}")
    if tp["engine"]["enum"] + ADDED_ENGINES != op["engine"]["enum"]:
        fails.append(f"engine enum is {op['engine']['enum']}, expected mac-cu's plus {ADDED_ENGINES}")
    if set(tp) | set(ADDED_PROPERTIES) != set(op):
        fails.append(f"properties differ: only BrowserHub {sorted(set(op) - set(tp))}, only mac-cu {sorted(set(tp) - set(op))}")
    for key, kind in ADDED_PROPERTIES.items():
        if op.get(key, {}).get("type") != kind:
            fails.append(f"{key} type {op.get(key, {}).get('type')} vs {kind}")
    for key in set(tp) & set(op):
        if tp[key].get("type") != op[key].get("type"):
            fails.append(f"{key} type {op[key].get('type')} vs {tp[key].get('type')}")
    if "verify" in op:
        fails.append("verify is offered")
    if theirs["inputSchema"].get("required") != ours["inputSchema"].get("required"):
        fails.append("required differs")
    print(f"mac-cu {a.ref} browser: {len(tp['action']['enum'])} actions, engines {tp['engine']['enum']}, {size(theirs)} bytes")
    print(f"BrowserHub browser:   {len(op['action']['enum'])} actions, engines {op['engine']['enum']}, {size(ours)} bytes "
          f"without backend/ref, {size(full)} with them ({backend_bytes} bytes, limit {BACKEND_BYTES})")
    print(f"BrowserHub initialize instructions: {len(init.get('instructions', ''))} chars")
    # The installed launcher sets a default backend; its agents must hear that default, not apple_events.
    for default, phrase in (("chromium", "Default backend chromium"), ("webkit", "Default backend webkit"),
                            ("required", "calls without one are refused")):
        text = browserhub_tools(a.bin.resolve() if a.bin else None, default)[0].get("instructions", "")
        print(f"BrowserHub initialize instructions with {default}: {len(text)} chars")
        if phrase not in text or "; default)" in text or len(text) > 400:
            fails.append(f"instructions with BROWSERHUB_DEFAULT_BACKEND={default}: {text!r}")
    if "apple_events (user's Chrome/Safari; default)" not in init.get("instructions", ""):
        fails.append("legacy instructions changed without a launcher default")
    if size(ours) > size(theirs) + ADDED_BYTES:
        fails.append(f"tools/list browser definition grew by {size(ours) - size(theirs)} bytes (limit {ADDED_BYTES})")
    if fails:
        sys.exit("FAIL: " + "; ".join(fails))
    print(f"PASS mac-cu's actions, engines, properties, types and required plus {ADDED_ENGINES} and {sorted(ADDED_PROPERTIES)}; "
          f"no verify; {size(ours) - size(theirs)} bytes added (limit {ADDED_BYTES}); backend and ref exact, "
          f"{backend_bytes} bytes (limit {BACKEND_BYTES})")


if __name__ == "__main__":
    main()
