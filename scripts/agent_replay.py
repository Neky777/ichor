#!/usr/bin/env python3
"""Replay isolated, offline agent TUIs through ICHOR without exposing raw output.

Each installed agent (codex, opencode, claude) is started once in a disposable
120x32 PTY inside a fresh temp HOME/TMPDIR with a cleaned environment and a
default-deny macOS sandbox profile.  The captured VT bytes stay in memory and
are checked through build/ichor (raw, fragmented and --session), build/ichor-feed
and, when present, the vt100 reference adapter.  Only safe aggregates are
printed or exported as JSON.

Reproduce:
    python3 scripts/agent_replay.py --json
"""
import argparse
import contextlib
import errno
import fcntl
import json
import os
import platform
import pty
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
COLS, ROWS = 120, 32
MID_COLS, MID_ROWS = 112, 30
TEST_TEXT = "ichor probe"
MAX_CAPTURE = 8 * 1024 * 1024
SANDBOX_EXEC = "/usr/bin/sandbox-exec"

AGENTS = (
    ("codex", {"flags": (), "network": "denied", "loopback": False}),
    ("opencode", {"flags": ("--standalone",), "network": "loopback-only", "loopback": True}),
    ("claude", {"flags": ("--bare",), "network": "denied", "loopback": False}),
)


class SafeError(Exception):
    def __init__(self, code):
        super().__init__(code)
        self.code = code


def sb_quote(path):
    return '"' + str(path).replace("\\", "\\\\").replace('"', '\\"') + '"'


def make_profile(tmp, real, loopback):
    """Build a default-deny SBPL profile with only the needed runtime grants."""
    rules = [
        "(version 1)",
        "(deny default)",
        "(deny network*)",
        "(allow process-fork process-exec)",
        "(allow sysctl-read)",
        "(allow file-read-metadata)",
        "(allow file-read*",
        ' (subpath "/System")',
        ' (subpath "/usr")',
        ' (subpath "/bin")',
        ' (subpath "/sbin")',
        ' (subpath "/Library/Apple")',
        ' (subpath "/Library/Developer/CommandLineTools")',
        ' (subpath "/private/etc")',
        ' (subpath "/private/var/db/timezone")',
        ' (literal "/")',
        ' (literal "/dev/null") (literal "/dev/zero")',
        ' (literal "/dev/urandom") (literal "/dev/random")',
        ' (literal "/dev/tty") (subpath "/dev/ttys") (subpath "/dev/fd")',
        " (literal %s)" % sb_quote(real),
        " (subpath %s)" % sb_quote(tmp),
        ")",
        "(allow file-write*",
        ' (literal "/dev/null") (literal "/dev/tty")',
        ' (subpath "/dev/ttys") (subpath "/dev/fd")',
        " (subpath %s)" % sb_quote(tmp),
        ")",
        "(allow file-ioctl",
        ' (subpath "/dev")',
        " (subpath %s)" % sb_quote(tmp),
        ")",
    ]
    if loopback:
        # OpenCode runs a local server. Keep inbound and outbound traffic on loopback.
        rules += [
            '(allow network-bind (local ip "*:*"))',
            '(allow network-inbound (local ip "localhost:*"))',
            '(allow network-outbound (remote ip "localhost:*"))',
        ]
    return "".join(rules)


def clean_env(home, tmpdir):
    env = {
        "HOME": home,
        "TMPDIR": tmpdir,
        "TMP": tmpdir,
        "TEMP": tmpdir,
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "TERM": "xterm-256color",
        "COLORTERM": "truecolor",
        "LANG": "en_US.UTF-8",
        "LC_ALL": "en_US.UTF-8",
        "USER": "ichor",
        "LOGNAME": "ichor",
        "SHELL": "/bin/sh",
        "XDG_CONFIG_HOME": os.path.join(home, ".config"),
        "XDG_DATA_HOME": os.path.join(home, ".local", "share"),
        "XDG_CACHE_HOME": os.path.join(home, ".cache"),
        "XDG_STATE_HOME": os.path.join(home, ".local", "state"),
        "XDG_RUNTIME_DIR": os.path.join(tmpdir, "run"),
        "CLAUDE_CONFIG_DIR": os.path.join(home, ".claude"),
        "CLAUDE_CODE_TMPDIR": tmpdir,
        "CODEX_HOME": os.path.join(home, ".codex"),
        "DISABLE_AUTOUPDATER": "1",
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
        "DO_NOT_TRACK": "1",
    }
    return env


def new_temp():
    tmp = os.path.realpath(tempfile.mkdtemp(prefix="ichor-agent-replay-"))
    os.chmod(tmp, 0o700)
    home = os.path.join(tmp, "home")
    tmpdir = os.path.join(tmp, "tmp")
    work = os.path.join(tmp, "work")
    for path in (
        home, tmpdir, work,
        os.path.join(home, ".codex"),
        os.path.join(home, ".claude"),
        os.path.join(home, ".config"),
        os.path.join(home, ".cache"),
        os.path.join(home, ".local", "share"),
        os.path.join(home, ".local", "state"),
        os.path.join(tmpdir, "run"),
    ):
        os.makedirs(path, mode=0o700, exist_ok=True)
    return tmp, home, tmpdir, work


def remove_tree(path):
    for _ in range(2):
        if not os.path.exists(path):
            return True
        try:
            shutil.rmtree(path)
            return True
        except OSError:
            time.sleep(0.1)
    return not os.path.exists(path)


def check_profile(profile, env, work):
    # Exercise this exact profile before letting a CLI see the PTY. Both
    # the positive and the negative controls use disposable files.
    def command(*argv):
        return subprocess.run([SANDBOX_EXEC, "-p", profile, *argv], env=env, cwd=work,
                              stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, timeout=3).returncode

    with tempfile.TemporaryDirectory() as outside:
        marker = Path(outside) / "marker"
        marker.write_text("outside")
        if (command("/usr/bin/touch", "inside") or command("/bin/cat", "inside")
                or not command("/bin/cat", str(marker))
                or not command("/usr/bin/touch", str(Path(outside) / "denied"))):
            raise SafeError("sandbox_file_policy")


def pump(master, proc, quiet, timeout, minimum=0, min_bytes=0):
    """Collect one phase, including debounced resize redraws."""
    data = bytearray()
    start = last = time.monotonic()
    while time.monotonic() - start < timeout:
        if proc.poll() is not None:
            raise SafeError("early_exit")
        if select.select([master], [], [], 0.05)[0]:
            try:
                chunk = os.read(master, 65536)
            except OSError as exc:
                if exc.errno == errno.EIO:
                    raise SafeError("pty_closed") from None
                raise
            if not chunk or len(data) + len(chunk) > MAX_CAPTURE:
                raise SafeError("capture_failed")
            data.extend(chunk)
            last = time.monotonic()
        else:
            now = time.monotonic()
            if now - last >= quiet and now - start >= minimum and len(data) >= min_bytes:
                break
    return bytes(data)


def stop_group(proc):
    # The child started a new session. Signal only that private process group.
    with contextlib.suppress(ProcessLookupError):
        os.killpg(proc.pid, signal.SIGTERM)
    with contextlib.suppress(subprocess.TimeoutExpired):
        proc.wait(timeout=1.5)
    with contextlib.suppress(ProcessLookupError):
        os.killpg(proc.pid, signal.SIGKILL)
    proc.wait(timeout=2)


def capture(name, options):
    exe = shutil.which(name)
    if not exe:
        raise SafeError("missing_cli")
    real = os.path.realpath(exe)
    tmp, home, tmpdir, work = new_temp()
    try:
        env = clean_env(home, tmpdir)
        profile = make_profile(tmp, real, options["loopback"])
        check_profile(profile, env, work)
        with contextlib.ExitStack() as cleanup:
            master, slave = pty.openpty()
            cleanup.callback(os.close, master)
            def size(fd, cols, rows):
                fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

            try:
                size(slave, COLS, ROWS)
                proc = subprocess.Popen([SANDBOX_EXEC, "-p", profile, real, *options["flags"]],
                                        stdin=slave, stdout=slave, stderr=slave, cwd=work,
                                        env=env, close_fds=True, start_new_session=True)
                cleanup.callback(stop_group, proc)
            finally:
                os.close(slave)
            phases = [pump(master, proc, 0.6, 8, minimum=3, min_bytes=64)]
            for cols, rows in [(MID_COLS, MID_ROWS), (COLS, ROWS)]:
                size(master, cols, rows)
                os.killpg(proc.pid, signal.SIGWINCH)
                phases.append(pump(master, proc, 0.45, 3, min_bytes=64))
            probe = TEST_TEXT.encode("ascii")
            if os.write(master, probe) != len(probe):
                raise SafeError("input_failed")
            phases.append(pump(master, proc, 0.5, 2.5))
            if not all(phases[:3]) or proc.poll() is not None:
                raise SafeError("missing_redraw")
            return phases
    finally:
        if not remove_tree(tmp):
            raise SafeError("cleanup_failed")


ICHOR = ROOT / "build" / "ichor"
FEED = ROOT / "build" / "ichor-feed"
REFERENCE = ROOT / "benchmarks/vt100/target/release/ichor-vt100-reference"
CLI = [str(ICHOR), "--cols", str(COLS), "--rows", str(ROWS)]
META = ("cols", "rows", "cursor_x", "cursor_y", "cursor_visible", "alternate", "history_rows")


def execute(command, data):
    result = subprocess.run(command, input=data, capture_output=True, timeout=15)
    if result.returncode:
        raise SafeError("replay_failed")
    return result


def screen(frame):
    text = [""] * frame["rows"]
    for row in frame["lines"]:
        text[row["y"]] = row["text"].rstrip(" ")
    return {k: frame[k] for k in META}, text


def session(phases, resize):
    # The same transcript is read as full frames and as revision-based updates.
    # Retain phase boundaries for real resizes. The fixed-size run is for
    # comparison with the standalone 120x32 replay binaries.
    requests, indices = [], []
    revision, since = 1, 0
    sizes = (1, 5, 13, 37, 101, 503, 2003, 8009)
    for phase, data in enumerate(phases):
        if resize and phase in (1, 2):
            cols, rows = (MID_COLS, MID_ROWS) if phase == 1 else (COLS, ROWS)
            requests.append(dict(op="resize", cols=cols, rows=rows))
            revision += 1
        text = data.decode("utf-8")
        pos = 0
        while pos < len(text):
            step = sizes[len(requests) % len(sizes)]
            requests.append(dict(op="feed", text=text[pos:pos + step]))
            pos += step
            revision += 1
        indices.append((len(requests), since, revision))
        requests += [dict(op="frame", since=since), dict(op="frame")]
        since = revision
    payload = b"".join(json.dumps(item, ensure_ascii=False).encode() + b"\n" for item in requests)
    output = execute(CLI + ["--session"], payload).stdout
    replies = [json.loads(line) for line in output.splitlines()]
    if len(replies) != len(requests) or any("error" in item for item in replies):
        raise SafeError("session_request_failed")
    lines, frames = [], []
    for index, since, rev in indices:
        update, full = replies[index:index+2]
        expected, text = screen(full)
        if (update["base"] not in (0, since) or update["revision"] != rev
                or full["revision"] != rev or any(update[k] != expected[k] for k in META)):
            raise SafeError("session_revision")
        if update["base"] == 0:
            lines = [""] * update["rows"]
        for row in update["lines"]:
            lines[row["y"]] = row["text"].rstrip(" ")
        if lines != text:
            raise SafeError("session_delta")
        frames.append((expected, text))
    return frames


def check_fragmented(ichor, data, base):
    try:
        proc = subprocess.Popen(
            [ichor, "--cols", str(COLS), "--rows", str(ROWS), "--json"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
    except OSError:
        return {"match": False, "error": "exec"}
    sizes = (1, 2, 3, 5, 8, 13, 21, 34, 55, 89, 144, 233, 377, 610, 987, 1597)
    try:
        pos, index = 0, 0
        while pos < len(data):
            step = sizes[index % len(sizes)]
            index += 1
            proc.stdin.write(data[pos:pos + step])
            proc.stdin.flush()
            pos += step
            time.sleep(0.0002)
        proc.stdin.close()
        out = proc.stdout.read()
        rc = proc.wait(timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        proc.kill()
        try:
            proc.wait(timeout=2)
        except Exception:
            pass
        return {"match": False, "error": "replay"}
    if rc != 0:
        return {"match": False, "error": "exit"}
    try:
        frame = json.loads(out.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        return {"match": False, "error": "json"}
    return {"match": base == screen(frame), "chunks": index}


def check(name, options):
    phases = capture(name, options)
    data = b"".join(phases)
    base = screen(json.loads(execute(CLI + ["--json"], data).stdout))
    replay = execute([str(FEED)], data)
    fragmented = check_fragmented(str(ICHOR), data, base)
    fixed = session([data], resize=False)[-1]
    frames = session(phases, resize=True)
    meta, lines = frames[-1]
    matches = {
        "fragmented": fragmented["match"],
        "session": fixed == base,
        "feed": screen(json.loads(replay.stdout)) == base,
    }
    if REFERENCE.is_file():
        reference = screen(json.loads(execute([str(REFERENCE)], data).stdout))
        matches["vt100"] = reference == base
    visible = any(TEST_TEXT in line for line in lines)
    redraw = frames[0] != frames[1] and frames[1] != frames[2]
    return {
        "ok": all(matches.values()) and any(lines) and redraw and (name != "opencode" or visible),
        "flags": list(options["flags"]), "network": options["network"],
        "bytes_by_phase": [len(phase) for phase in phases], "probe_visible": visible,
        "feed_ns": int(replay.stderr), "nonempty_rows": sum(bool(line) for line in lines),
        "fixed_frame_matches": matches, "resize_delta_matches": len(frames),
        "redraw": redraw, "final": meta,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--only", choices=[name for name, _ in AGENTS], action="append")
    parser.add_argument("--save", type=Path, help="write aggregate JSON")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    if platform.system() != "Darwin" or not os.access(SANDBOX_EXEC, os.X_OK):
        parser.error("macOS with sandbox-exec required")
    if not all(os.access(binary, os.X_OK) for binary in (ICHOR, FEED)):
        parser.error("run make all build/ichor-feed first")
    agents = {}
    for name, spec in AGENTS:
        if args.only and name not in args.only:
            continue
        try:
            agents[name] = check(name, spec)
        except SafeError as exc:
            agents[name] = {"ok": False, "error": exc.code}
        except (OSError, subprocess.SubprocessError, ValueError, KeyError, IndexError) as exc:
            # Never copy a child's stderr, stdout or exception message to the report.
            agents[name] = {"ok": False, "error": type(exc).__name__}
    ok = all(item["ok"] for item in agents.values())
    report = {"version": 1, "ok": ok, "system": platform.system() + " " + platform.machine(),
              "phases": ["startup 120x32", "resize 112x30", "resize 120x32", "type without submit"],
              "agents": agents}
    text = json.dumps(report, indent=2) + "\n"
    if args.save:
        args.save.write_text(text)
    if args.json:
        print(text, end="")
    else:
        for name, item in agents.items():
            print(name, "PASS" if item["ok"] else "FAIL", item.get("error", ""), item.get("fixed_frame_matches", ""))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
