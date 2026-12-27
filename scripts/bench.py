"""Replay identical terminal output and check each final frame before reporting."""

import argparse
import json
import platform
import resource
import statistics
import subprocess
import tempfile
import time
import unicodedata


def cell_width(text):
    return sum(2 if unicodedata.east_asian_width(ch) in "WF" else 1 for ch in text)


def workloads(n):
    for name, colored, suffix in [
        ("scroll", "x" * 96, ""),
        ("russian", "Готово", " Проверяем запуск сервера и обновление статуса задачи"),
        ("mixed", "✓", " Принято задание · Проверяем запуск сервера | 京都 | ✓ Сборка 42"),
    ]:
        row = f"\x1b[32m{colored}\x1b[0m{suffix}\r\n".encode()
        yield name, row * n + b"done", [colored + suffix] * 31 + ["done"], 4, 31, 1200
    updates = (f"\r\x1b[2K\x1b[36mBuilding {i:06d} of {n}\x1b[0m  [{i % 101:3d}%]\x1b[1G".encode()
               for i in range(n))
    progress = b"Agent\r\n" + b"".join(updates) + b"\r\x1b[2Kdone"
    yield "progress", progress, ["Agent", "done"] + [""] * 30, 4, 1, 0
    del progress

    screen = [""] * 32
    repaint = bytearray()
    for i in range(n):
        y = i % 32
        bar = "━" * (i % 25) + "─" * (24 - i % 25)
        text = f" {i:06d} │ src/task_{i % 89:02d}.rs │ {bar} │ Сборка 京都"
        screen[y] = "│ ✓" + text
        repaint.extend(f"\x1b[{y+1};1H\x1b[2K│ \x1b[32m✓\x1b[0m{text}".encode())
    yield "repaint", repaint, screen, 68, (n - 1) % 32, 0

    # Synthetic agent transcript: spinner/status rewrites with explicit cursor
    # addressing and cursor hide/show, coloured tool-result lines committed to
    # scrollback with mixed Latin/Cyrillic/CJK text, and variable-length byte
    # bursts. Dense multi-byte text and CSI sequences make the harness's 16 KiB
    # chunks split tokens and escape sequences across chunk boundaries.
    transcripts = [
        "Read crates/engine/src/session.rs · строки 40–96 · 京都",
        "Run cargo test --workspace · 42 passed · Проверка сборки",
        "Edit docs/notes.md · добавлено 12 строк · 确认 правок",
        "Build ichor-feed · release · 0 warnings · 京都 · 42 ms",
        "Search \"benchmark\" · найдено 7 совпадений · 検索結果",
        "Bash git status --short · рабочее дерево чисто · 完了",
    ]
    agent = bytearray()
    committed_lines = []
    for i in range(n):
        row = min(len(committed_lines), 31)
        spinner = "|/-\\"[i % 4]
        agent.extend(f"\x1b[{row+1};1H\x1b[?25l\x1b[2K\x1b[36m{spinner}\x1b[0m"
                     f" Агент · шаг {i:05d} · 京都 · \x1b[1m{i % 101:3d}%\x1b[0m"
                     " · streaming".encode())
        if i % 4 == 3:
            body = transcripts[(i // 4) % len(transcripts)]
            committed_lines.append(f"✓ {body} · {i:05d}")
            agent.extend(f"\r\x1b[2K\x1b[?25h\x1b[32m✓\x1b[0m {body} · "
                         f"\x1b[2m{i:05d}\x1b[0m\r\n".encode())
    bottom = min(len(committed_lines), 31)
    final = f"✓ Готово · {n:06d} шагов · 京都"
    agent.extend(f"\x1b[{bottom+1};1H\x1b[?25h\x1b[2K\x1b[32m✓\x1b[0m"
                 f" Готово · {n:06d} шагов · 京都".encode())
    visible = committed_lines[len(committed_lines) - bottom:]
    history = min(1200, max(0, len(committed_lines) - 31))
    screen = visible + [final] + [""] * (31 - bottom)
    yield "agent", agent, screen, cell_width(final), bottom, history


def region_workloads(n):
    """Hold a header and draft still while the 30 log rows between them scroll."""
    setup = b"worker\x1b[32;1H> draft\x1b[2;31r\x1b[31;1H"
    for name, color, suffix in [
        ("region", "", "x" * 90),
        ("region-style", "\x1b[1;36m", "✓ built 京都 · сборка " + "y" * 60),
    ]:
        def line(i):
            return f"{i % 64:02d} {suffix}"
        block = b"".join(f"\r\n{color}{line(i)}\x1b[0m".encode() for i in range(64))
        data = setup + block * (n // 64) + block[:len(block) // 64 * (n % 64)]
        frame = ["worker"] + [line(i) for i in range(n - 30, n)] + ["> draft"]
        yield name, data, frame, cell_width(frame[-2]), 30, 0


def edit_workloads(n):
    """Exercise overlapping shifts on both a short prompt and a full line."""
    for size in (24, 110):
        initial = ("0123456789" * 11)[:size]
        for insert in (False, True):
            op = "@" if insert else "P"
            kind = "insert" if insert else "delete"
            data = f"\r\x1b[2K{initial}\x1b[3G\x1b[5{op}\x1b[19G\x1b[3{op}".encode() * n
            line = initial.ljust(120)
            for i, count in ((2, 5), (18, 3)):
                if insert:
                    line = line[:i] + " " * count + line[i:-count]
                else:
                    line = line[:i] + line[i+count:] + " " * count
            yield f"{kind}-{size}", data, [line.rstrip()] + [""] * 31, 18, 0, 0


def child_cpu():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return (usage.ru_utime + usage.ru_stime) * 1000


def run(command, source, memory, expected):
    source.seek(0)
    cpu_start = child_cpu()
    start = time.perf_counter_ns()
    result = subprocess.run(command, stdin=source, capture_output=True, check=True, timeout=60)
    elapsed = time.perf_counter_ns() - start
    cpu_ms = child_cpu() - cpu_start
    frame = json.loads(result.stdout)
    if any(frame.get(key) != value for key, value in expected.items()):
        raise RuntimeError(f"wrong final frame from {command[0]}: {frame!r}")
    return (int(result.stderr) if memory else elapsed) / 1_000_000, cpu_ms


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", nargs="?")
    parser.add_argument("--baseline", action="append", default=[], metavar="NAME=PATH")
    parser.add_argument("--engine", action="append", default=[], metavar="NAME=PATH",
                        help="additional headless adapter accepting --memory")
    parser.add_argument("--reference", help="path to the locked vt100 adapter")
    corpus = parser.add_mutually_exclusive_group()
    corpus.add_argument("--regions", action="store_true", help="scroll logs above a fixed draft")
    corpus.add_argument("--edits", action="store_true", help="insert and delete cells on short and dense rows")
    parser.add_argument("--memory", action="store_true", help="use feed-only benchmark binaries")
    parser.add_argument("--runs", type=int, default=7)
    parser.add_argument("--lines", type=int, default=100_000)
    parser.add_argument("--save", help="write individual samples as JSON")
    args = parser.parse_args()
    if not (1 <= args.runs <= 25 and 2000 <= args.lines <= 1_000_000):
        parser.error("choose 1–25 runs and 2000–1000000 lines")
    flags = [] if args.memory else ["--cols", "120", "--rows", "32", "--history", "1200", "--json"]
    current = args.binary or ("build/ichor-feed" if args.memory else "build/ichor")
    commands = {"ichor": [current, *flags]}
    for spec in args.baseline:
        label, _, path = spec.partition("=")
        if not label or not path or label in commands or label == "vt100":
            parser.error("each baseline needs a unique NAME=PATH")
        commands[label] = [path, *flags]
    for spec in args.engine:
        label, _, path = spec.partition("=")
        if not args.memory or not label or not path or label in commands or label == "vt100":
            parser.error("each engine needs --memory and a unique NAME=PATH")
        commands[label] = [path, "--memory"]
    if args.reference:
        commands["vt100"] = [args.reference] + (["--memory"] if args.memory else [])

    scope = "feed" if args.memory else "process"
    system = " ".join((platform.system(), platform.release(), platform.machine()))
    results = {"system": system, "scope": scope, "lines": args.lines, "cases": {}}
    print(f"{system} | {scope} | {args.lines:,} updates | 1 warmup + {args.runs} runs per binary")
    print(f"{'case':12} {'bytes':>12}", *(f"{label:>11}" for label in commands), "  median ms")
    corpus = region_workloads if args.regions else edit_workloads if args.edits else workloads
    for name, payload, lines, x, y, history in corpus(args.lines):
        expected = {
            "cols": 120, "rows": 32, "cursor_visible": True, "alternate": False,
            "cursor_x": x, "cursor_y": y,
            "history_rows": history,
            "lines": [{"y": y, "text": text} for y, text in enumerate(lines)],
        }
        samples = {label: [] for label in commands}
        cpu = {label: [] for label in commands}
        # Prepare one file outside the timer. Feeding stdin from Python in
        # tiny pipe writes can otherwise dominate the cost of fast replays.
        with tempfile.TemporaryFile() as source:
            source.write(payload)
            source.flush()
            labels = list(commands)
            for i in range(args.runs + 1):
                for label in labels:
                    elapsed, used_cpu = run(commands[label], source, args.memory, expected)
                    if i:
                        samples[label].append(elapsed)
                        cpu[label].append(used_cpu)
                labels = labels[1:] + labels[:1]
        results["cases"][name] = {"bytes": len(payload), "milliseconds": samples}
        if not args.memory:
            results["cases"][name]["process_cpu_ms"] = cpu
        print(f"{name:12} {len(payload):12,}", *(f"{statistics.median(s):11.2f}" for s in samples.values()),
              flush=True)
    if args.save:
        with open(args.save, "w", encoding="utf-8") as out:
            json.dump(results, out, indent=2)
            out.write("\n")


if __name__ == "__main__":
    main()
