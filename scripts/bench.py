"""Measure complete local replay into a final JSON frame, with correctness checks."""

import argparse
import json
import platform
import statistics
import subprocess
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", nargs="?", default="build/ichor")
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--lines", type=int, default=100_000)
    args = parser.parse_args()
    if not (1 <= args.runs <= 25 and 2000 <= args.lines <= 1_000_000):
        parser.error("choose 1–25 runs and 2000–1000000 lines")
    print(platform.system(), platform.release(), platform.machine())
    row = b"\x1b[32m" + b"x" * 96 + b"\x1b[0m\r\n"
    payload = row * args.lines + b"done"
    command = [args.binary, "--cols", "120", "--rows", "32", "--json"]
    samples = []
    for i in range(args.runs + 1):
        start = time.perf_counter()
        result = subprocess.run(command, input=payload, capture_output=True, check=True, timeout=60)
        elapsed = time.perf_counter() - start
        frame = json.loads(result.stdout)
        if (frame["history_rows"] != 1200 or frame["cursor_y"] != 31 or
                [line["text"] for line in frame["lines"]] != ["x" * 96] * 31 + ["done"]):
            raise RuntimeError("unexpected final screen")
        if i:
            samples.append(elapsed)
    median = statistics.median(samples)
    print(f"{len(payload):,} bytes, {args.lines:,} lines, {args.runs} measured runs after warmup")
    print(f"median {median*1000:.1f} ms, {len(payload) / median / 1_000_000:.1f} MB/s")


if __name__ == "__main__":
    main()
