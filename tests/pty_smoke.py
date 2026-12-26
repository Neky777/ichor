#!/usr/bin/env python3
"""Smoke test: replay a deterministic real-PTY capture through an ichor binary.

Usage: python3 tests/pty_smoke.py PATH_TO_EXECUTABLE
"""
import errno
import fcntl
import os
import pty
import select
import struct
import subprocess
import sys
import termios
import time

COLS, ROWS = 40, 6
CAPTURE_TIMEOUT, EXEC_TIMEOUT = 5.0, 10.0
# Minimal environment: no inherited secrets, no shell startup files.
CLEAN_ENV = {"PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "LC_ALL": "C", "LANG": "C"}

# UTF-8 via octal escapes so the shell command stays ASCII and locale-independent.
UTF8 = "".join("\\%03o" % b for b in "caf\u00e9 \u4e2d\u6587".encode("utf-8"))

# Fixed printf script: CR redraw, progress, CUP + UTF-8, cursor-left overwrite,
# alternate screen that must not leak, then a redraw on the main screen.
SCRIPT = (
    r"printf 'loading...\r\033[Kready\n'; "
    r"printf 'progress  0%%\rprogress 55%%\rprogress 100%%\033[K\n'; "
    r"printf '\033[3;5H" + UTF8 + r"'; "
    r"printf '\033[4;3Habc\033[2DXY\033[K'; "
    r"printf '\033[?1049h\033[2J\033[HALT-SCREEN-NOT-LEAK\033[?1049l'; "
    r"printf '\033[5;1Hafter-alt\033[K'"
)

EXPECTED_ROWS = ["ready", "progress 100%", "    caf\u00e9 \u4e2d\u6587",
                 "  aXY", "after-alt", ""]


def capture(timeout=CAPTURE_TIMEOUT):
    """Run SCRIPT under a disposable 40x6 PTY and return its raw output bytes."""
    master, slave = pty.openpty()
    try:
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLS, 0, 0))
        proc = subprocess.Popen(
            ["/bin/sh", "-c", SCRIPT], stdin=slave, stdout=slave, stderr=slave,
            close_fds=True, start_new_session=True, env=CLEAN_ENV)
    except BaseException:
        os.close(master)
        os.close(slave)
        raise
    os.close(slave)
    out, deadline = bytearray(), time.monotonic() + timeout
    try:
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("PTY capture timed out after %.1fs" % timeout)
            ready, _, _ = select.select([master], [], [], min(remaining, 0.25))
            if not ready:
                if proc.poll() is not None:
                    break
                continue
            try:
                chunk = os.read(master, 4096)
            except OSError as exc:  # Linux reports EIO once slave is gone
                if exc.errno == errno.EIO:
                    break
                raise
            if not chunk:  # macOS reports EOF once slave is gone
                break
            out.extend(chunk)
    finally:
        os.close(master)
        if proc.poll() is None:
            proc.kill()  # only the disposable child, never our process group
        proc.wait()
    if proc.returncode != 0:
        raise RuntimeError("capture shell exited with status %s" % proc.returncode)
    return bytes(out)


def main():
    if len(sys.argv) != 2 or not sys.argv[1]:
        sys.exit("usage: python3 tests/pty_smoke.py PATH_TO_EXECUTABLE")
    exe = sys.argv[1]
    expected = "".join(row.rstrip(" ") + "\n" for row in EXPECTED_ROWS).encode("utf-8")
    try:
        captured = capture()
        if not captured:
            raise RuntimeError("PTY capture was empty")
        result = subprocess.run(
            [exe, "--cols", str(COLS), "--rows", str(ROWS)], input=captured,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            timeout=EXEC_TIMEOUT, env=CLEAN_ENV)
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as exc:
        sys.exit("FAIL: %s" % exc)
    if result.returncode != 0 or result.stdout != expected:
        sys.exit("FAIL: %s rendered wrong screen (exit %d)\n  expected: %s\n  stdout:   %s\n  stderr:   %s"
                 % (exe, result.returncode, ascii(expected.decode("utf-8")),
                    ascii(result.stdout.decode("utf-8", "replace")),
                    ascii(result.stderr.decode("utf-8", "replace"))))
    print("PASS: %d captured bytes rendered to %dx%d" % (len(captured), COLS, ROWS))


if __name__ == "__main__":
    main()
