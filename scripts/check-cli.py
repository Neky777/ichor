#!/usr/bin/env python3
"""Opt-in local smoke. Requires Vim and the selected CLIs on PATH."""
import errno
import fcntl
import os
import pty
import select
import shutil
import struct
import subprocess
import sys
import tempfile
import termios
import time
from pathlib import Path

ICHOR = Path(__file__).resolve().parents[1] / "build" / "ichor"


def screen(raw, cols, rows):
    return subprocess.check_output([ICHOR, "--cols", str(cols), "--rows", str(rows)],
                                   input=raw, timeout=5).decode()


def capture(command, home, vim=False):
    cols, rows = (80, 24) if vim else (160, 300)
    env = dict(PATH=os.environ["PATH"], HOME=home, TERM="xterm-256color", LANG="en_US.UTF-8",
               XDG_CONFIG_HOME=home + "/config", XDG_DATA_HOME=home + "/data",
               XDG_CACHE_HOME=home + "/cache", XDG_STATE_HOME=home + "/state")
    master, slave = pty.openpty()
    raw = bytearray()
    deadline = time.monotonic() + 10
    try:
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
        with subprocess.Popen(command, env=env, cwd=home, stdin=slave, stdout=slave,
                              stderr=slave, close_fds=True) as child:
            os.close(slave)
            slave = -1
            inserted = False
            snapshot = None
            try:
                while True:
                    if time.monotonic() > deadline or len(raw) > 1 << 20:
                        raise RuntimeError("PTY time or output limit")
                    if not select.select([master], [], [], 0.1)[0]:
                        if child.poll() is not None:
                            break
                        if vim and raw and not inserted:
                            os.write(master, b"iICHOR-vim-25\x1b")
                            inserted = True
                        elif vim and inserted and not snapshot and b"ICHOR-vim-25" in raw:
                            snapshot = bytes(raw)
                            os.write(master, b":qa!\r")
                        continue
                    try:
                        chunk = os.read(master, 16384)
                    except OSError as err:
                        if err.errno == errno.EIO:
                            break
                        raise
                    if not chunk:
                        break
                    raw.extend(chunk)
                if child.wait(timeout=1) or (vim and not snapshot):
                    raise RuntimeError("CLI exited unexpectedly")
            finally:
                if child.poll() is None:
                    child.kill()
    finally:
        os.close(master)
        if slave >= 0:
            os.close(slave)
    return screen(snapshot or raw, cols, rows)


def main():
    for name in [*(sys.argv[1:] or ["codex", "claude", "opencode", "grok", "cursor-agent"]), "vim"]:
        binary = shutil.which(name)
        if not binary:
            raise SystemExit(f"{name} not found")
        with tempfile.TemporaryDirectory() as home:
            if name == "vim":
                result = capture([binary, "-Nu", "NONE", "-i", "NONE", "-n", "-X", "--noplugin"], home, True)
                if not result.startswith("ICHOR-vim-25"):
                    raise SystemExit("Vim first row mismatch")
                print("PASS Vim first row before exit")
            else:
                result = capture([binary, "--help"], home)
                if "--help" not in result or "\ufffd" in result:
                    raise SystemExit(f"{name} help text mismatch")
                print(f"PASS {name} --help")


if __name__ == "__main__":
    main()
