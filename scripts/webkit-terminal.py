#!/usr/bin/env python3
"""View a WebKit session in a terminal and hand control to its visible browser window."""
import argparse
import curses
import json
import os
import re
import secrets
import select
import subprocess
import sys
import textwrap
import time


def request(child, session, **args):
    message = json.dumps(dict(args, session=session)).encode() + b"\n"
    child.stdin.write(message)
    child.stdin.flush()
    deadline = time.monotonic() + 20
    data = bytearray()
    while not data.endswith(b"\n"):
        remaining = deadline - time.monotonic()
        if remaining <= 0 or not select.select([child.stdout], [], [], remaining)[0]:
            raise TimeoutError
        part = os.read(child.stdout.fileno(), 65536)
        if not part or len(data) + len(part) > 2**20:
            raise ValueError
        data.extend(part)
    result = json.loads(data)
    if not isinstance(result, dict) or not isinstance(result.get("text", result.get("error")), str):
        raise ValueError
    return result


def read_page(child, session):
    result = request(child, session, action="page", tree="full")
    if "error" in result:
        return "Page unavailable. Check session and human control, then press r."
    # Never pass terminal escape sequences or bidirectional formatting controls through.
    return "".join(c if c.isprintable() or c == "\n" else " " for c in result["text"])


def view(screen, child, session):
    owner = "tui-" + secrets.token_hex(12)
    human = confirming = False
    page = read_page(child, session)
    offset = 0
    while True:
        rows, cols = screen.getmaxyx()
        width = max(1, cols - 2)
        lines = [s for paragraph in page.splitlines() for s in textwrap.wrap(paragraph, width)]
        offset = min(max(offset, 0), max(0, len(lines) - max(1, rows - 4)))
        header = "LOCAL CONTROL" if human else "VIEW"
        hint = "r refresh   t take control   arrows scroll   q detach"
        if human:
            hint = "h hand back   q detach and keep agent paused"
        if confirming:
            hint = "Return control to the agent? Enter to confirm, Esc to cancel"
        screen.erase()
        screen.addnstr(0, 0, f"WebKit / {session} / {header}", width, curses.A_REVERSE)
        for n, line in enumerate(lines[offset:offset + max(0, rows - 4)]):
            screen.addnstr(n + 2, 0, line, width)
        if rows >= 2:
            screen.addnstr(rows - 1, 0, hint, width, curses.A_BOLD)
        screen.refresh()
        key = screen.getch()
        if key == ord("q"):
            return human
        if confirming:
            confirming = False
            if key in (10, 13, curses.KEY_ENTER):
                result = request(child, session, action="control", op="release", owner=owner)
                if "error" in result:
                    page = "Handback failed. Check control status in a separate terminal."
                else:
                    human = False
                    page = read_page(child, session)
            continue
        if human:
            confirming = key == ord("h")
        elif key == ord("r"):
            page = read_page(child, session)
            offset = 0
        elif key == ord("t"):
            screen.clear()
            screen.refresh()
            offset = 0
            result = request(child, session, action="control", op="take", owner=owner)
            human = "error" not in result
            page = ("Use the WebKit window for private input. Return here to hand back."
                    if human else "Takeover failed. Check control status in a separate terminal.")
        elif key in (curses.KEY_DOWN, curses.KEY_UP):
            offset += 1 if key == curses.KEY_DOWN else -1


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--bin", default="browserctl")
    parser.add_argument("--session", default="live")
    args = parser.parse_args()
    if not re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9._-]{0,63}", args.session):
        parser.error("invalid session name")
    if not sys.stdin.isatty() or not sys.stdout.isatty():
        parser.error("an interactive terminal is required")
    try:
        with subprocess.Popen([args.bin, "--backend", "webkit", "--batch"], stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as child:
            try:
                taken = curses.wrapper(view, child, args.session)
            finally:
                child.stdin.close()
                try:
                    child.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    child.kill()
        if taken:
            print("Detached without handback. Check control status before recovery.")
    except (KeyboardInterrupt, OSError, ValueError, curses.error):
        sys.exit("Terminal interrupted. Control outcome unknown. Check control status before acting.")


if __name__ == "__main__":
    main()
