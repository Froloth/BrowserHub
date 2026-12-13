#!/usr/bin/env python3
"""Exercise the WebKit terminal with a stub CLI and real PTY, without starting a browser."""
import fcntl
import json
import os
from pathlib import Path
import pty
import select
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time

CLIENT = Path(__file__).with_name("webkit-terminal.py")
STUB = '''#!/usr/bin/env python3
import json, os, sys
assert sys.argv[1:] == ["--backend", "webkit", "--batch"]
for line in sys.stdin:
    request = json.loads(line)
    with open("calls", "a") as log:
        print(line.strip(), file=log)
    op = request.get("op", "page")
    if os.getenv("FAIL") == op:
        print('{"error": "denied"}', flush=True)
    else:
        print(json.dumps(dict(text="Draft42\\x1b]52;c;no\\a")), flush=True)
'''


def exercise(fail="", detach=False):
    with tempfile.TemporaryDirectory() as tmp:
        stub = Path(tmp, "browserctl")
        stub.write_text(STUB)
        stub.chmod(0o700)
        master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 90, 0, 0))
        child = subprocess.Popen([sys.executable, CLIENT, "--bin", stub], cwd=tmp,
                                 stdin=slave, stdout=slave, stderr=slave, start_new_session=True,
                                 env=dict(os.environ, TERM="xterm-256color", FAIL=fail))
        os.close(slave)
        seen = bytearray()

        def expect(pattern):
            start = len(seen)
            end = time.monotonic() + 4
            while time.monotonic() < end:
                if select.select([master], [], [], 0.05)[0]:
                    seen.extend(os.read(master, 8192))
                    if pattern in seen[start:]:
                        return
            raise RuntimeError("did not see " + repr(pattern))

        try:
            expect(b"Draft42")
            os.write(master, b"t")
            expect(b"Takeover failed" if fail == "take" else b"LOCAL CONTROL")
            if fail != "take":
                os.write(master, b"rttDummyPrivate")
                if not detach:
                    os.write(master, b"h")
                    expect(b"Enter to confirm")
                    os.write(master, b"\n")
                    expect(b"Handback failed" if fail else b"Draft42")
            os.write(master, b"q")
            deadline = time.monotonic() + 5
            while child.poll() is None and time.monotonic() < deadline:
                if select.select([master], [], [], 0.05)[0]:
                    try:
                        data = os.read(master, 8192)
                        if not data: break
                        seen.extend(data)
                    except OSError:
                        break
            assert child.wait(timeout=2) == 0
            assert b"DummyPrivate" not in seen and b"\x1b]52;" not in seen
            calls = [json.loads(line) for line in Path(tmp, "calls").read_text().splitlines()]
            expected = ["page", "take"]
            if not detach and fail != "take":
                expected += ["release"] if fail else ["release", "page"]
                assert calls[1]["owner"] == calls[2]["owner"]
            assert [x.get("op", x["action"]) for x in calls] == expected
            assert all(x["session"] == "live" and not x.get("force") for x in calls)
            assert "DummyPrivate" not in str(calls)
            return calls[1]["owner"]
        finally:
            os.close(master)
            if child.poll() is None:
                os.killpg(child.pid, signal.SIGKILL)
                child.wait()


if __name__ == "__main__":
    owners = {exercise(), exercise(detach=True), exercise("take"), exercise("release")}
    assert len(owners) == 4
    print("WebKit terminal PTY: handback, detach, refusals, display and input privacy passed")
