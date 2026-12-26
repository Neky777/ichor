#!/usr/bin/env python3
"""Alternate before/after PTY load trials with real throughput and latency splits."""

import argparse
import hashlib
import json
import os
import platform
import statistics
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_CURRENT = ROOT / "build"
DEFAULT_BUILD = ROOT / "build" / "latency"
SAMPLES = 160


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def compile_load(cc, directory, output):
    header = directory / "ichor.h"
    library = directory / "libichor.a"
    for path in (header, library):
        if not path.is_file():
            raise RuntimeError(f"missing {path}")
    command = [
        cc, "-std=gnu11", "-O3", "-Wall", "-Wextra", "-pthread",
        f"-I{directory}", str(ROOT / "benchmarks" / "load.c"), str(library),
        "-lutil", "-o", str(output),
    ]
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(f"compile failed: {' '.join(command)}\n{result.stderr}")


def describe(directory):
    header = directory / "ichor.h"
    library = directory / "libichor.a"
    return {
        "libichor_sha256": sha256(library),
        "ichor_h_sha256": sha256(header),
    }


def run_trial(binary, sessions, legacy, timeout, paced):
    command = [str(binary), str(sessions)]
    if paced:
        command.append("--paced")
    if legacy:
        command.append("--baseline")
    result = subprocess.run(command, capture_output=True, text=True, timeout=timeout)
    if result.returncode:
        raise RuntimeError(f"{' '.join(command)} failed ({result.returncode}): {result.stderr.strip()}")
    try:
        data = json.loads(result.stdout)
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"{' '.join(command)} returned invalid JSON: {result.stdout!r}") from exc
    expected_mode = "baseline" if legacy else "fixed"
    if data.get("sessions") != sessions:
        raise RuntimeError(f"wrong session count: {data!r}")
    if data.get("samples") != SAMPLES or data.get("keys_verified") != SAMPLES:
        raise RuntimeError(f"incomplete key verification: {data!r}")
    if data.get("mode") != expected_mode:
        raise RuntimeError(f"wrong harness mode: {data!r}")
    if not data.get("elapsed_s", 0) > 0 or data.get("background_bytes", 0) < 0:
        raise RuntimeError(f"invalid throughput counters: {data!r}")
    if paced and data.get("paced_bytes_per_second") != (sessions - 1) * 80_000:
        raise RuntimeError("mismatched background rate")
    return data


def metric_range(values):
    return min(values), statistics.median(values), max(values)


def series_summary(trials):
    def values(getter):
        return [getter(t) for t in trials]

    throughput = metric_range(values(lambda t: t["background_MB_s"]))
    summary = {
        "trials": len(trials),
        "throughput_MB_s": {
            "min": throughput[0], "median": throughput[1], "max": throughput[2],
        },
    }
    for name, field_name in [
        ("total", None),
        ("pre_echo", "pre_echo_ms"),
        ("post_echo", "post_echo_ms"),
    ]:
        entry = {}
        for key in ("p50", "p95", "p99", "max"):
            if field_name is None:
                samples = [t[f"{key}_ms"] for t in trials]
            else:
                samples = [t[field_name][key] for t in trials]
            lo, med, hi = metric_range(samples)
            entry[key] = {"min": lo, "median": med, "worst": hi}
        summary[name] = entry
    return summary


def fmt(value):
    return f"{value:7.3f}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--baseline", metavar="DIR", help="optional different library for the legacy run (defaults to --current)",
    )
    parser.add_argument(
        "--current", default=str(DEFAULT_CURRENT), metavar="DIR",
        help=f"current library directory (default: {DEFAULT_CURRENT})",
    )
    parser.add_argument("--paced", action="store_true", help="offer 80,000 bytes/s per background PTY in both runs")
    parser.add_argument("--trials", type=int, default=5, help="number of alternating trials per series (default: 5)")
    parser.add_argument("--sessions", type=int, default=100, help="PTYs per trial (default: 100)")
    parser.add_argument("--build-dir", default=str(DEFAULT_BUILD), help="scratch directory for compiled binaries")
    parser.add_argument("--cc", default=os.environ.get("CC", "cc"), help="C compiler command (default: cc)")
    parser.add_argument("--timeout", type=float, default=60.0, help="seconds allowed per trial")
    parser.add_argument("--save", help="write machine-readable trial data as JSON")
    args = parser.parse_args()
    if not (1 <= args.trials <= 25):
        parser.error("--trials must be between 1 and 25")
    if not (1 <= args.sessions <= 100):
        parser.error("--sessions must be between 1 and 100")

    baseline_dir = Path(args.baseline or args.current).expanduser().resolve()
    current_dir = Path(args.current).expanduser().resolve()
    if not baseline_dir.is_dir():
        parser.error(f"baseline directory does not exist: {baseline_dir}")
    if not current_dir.is_dir():
        parser.error(f"current directory does not exist: {current_dir}")
    if not (60.0 >= args.timeout > 0):
        parser.error("--timeout must be positive and at most 60 seconds")

    build_dir = Path(args.build_dir).expanduser().resolve()
    build_dir.mkdir(parents=True, exist_ok=True)
    before_binary = build_dir / "before-load"
    after_binary = build_dir / "after-load"
    compile_load(args.cc, current_dir, after_binary)
    if baseline_dir == current_dir:
        before_binary = after_binary
    else:
        compile_load(args.cc, baseline_dir, before_binary)
    artifacts = {"before": describe(baseline_dir), "after": describe(current_dir)}

    system = " ".join((platform.system(), platform.release(), platform.machine()))
    print(f"{system} | {args.sessions} PTYs | {args.trials} alternating trials/series | {SAMPLES} keys/trial, all verified")
    print("before: baseline library + legacy harness (combined producer, 1 ms polls)")
    print("after:  current library + fixed harness (separate blocking echo, foreground priority)")
    print(f"before lib sha256 {artifacts['before']['libichor_sha256'][:16]}  after lib sha256 {artifacts['after']['libichor_sha256'][:16]}")
    print()
    print(f"{'trial':>5} {'series':8} {'MB/s':>7} {'total p50':>9} {'p95':>8} {'p99':>8} {'max':>8} | "
          f"{'pre p95':>8} {'p99':>8} {'max':>8} | {'post p95':>8} {'p99':>8} {'max':>8}")

    results = {"system": system, "sessions": args.sessions, "samples": SAMPLES, "artifact": artifacts, "before": [], "after": []}
    order = ["before", "after"]
    for round_index in range(args.trials):
        for series in order:
            legacy = series == "before"
            binary = before_binary if legacy else after_binary
            data = run_trial(binary, args.sessions, legacy, args.timeout, args.paced)
            results[series].append(data)
            pre = data["pre_echo_ms"]
            post = data["post_echo_ms"]
            print(
                f"{round_index + 1:5d} {series:8} {data['background_MB_s']:7.2f} "
                f"{fmt(data['p50_ms'])} {fmt(data['p95_ms'])} {fmt(data['p99_ms'])} {fmt(data['max_ms'])} | "
                f"{fmt(pre['p95'])} {fmt(pre['p99'])} {fmt(pre['max'])} | "
                f"{fmt(post['p95'])} {fmt(post['p99'])} {fmt(post['max'])}",
                flush=True,
            )
        order = order[1:] + order[:1]

    summaries = {series: series_summary(results[series]) for series in ("before", "after")}
    results["summary"] = summaries
    print()
    print("Summary (all trials kept; median and worst across trial percentiles, no tail trimmed)")
    for series in ("before", "after"):
        s = summaries[series]
        total = s["total"]
        pre = s["pre_echo"]
        post = s["post_echo"]
        print(
            f"{series:8} MB/s median {s['throughput_MB_s']['median']:.2f} "
            f"[{s['throughput_MB_s']['min']:.2f}..{s['throughput_MB_s']['max']:.2f}] | "
            f"total p95 {total['p95']['median']:.3f} (worst {total['p95']['worst']:.3f}) "
            f"p99 {total['p99']['median']:.3f} (worst {total['p99']['worst']:.3f}) "
            f"max worst {total['max']['worst']:.3f} | "
            f"pre p95 {pre['p95']['median']:.3f} p99 {pre['p99']['median']:.3f} max worst {pre['max']['worst']:.3f} | "
            f"post p95 {post['p95']['median']:.3f} p99 {post['p99']['median']:.3f} max worst {post['max']['worst']:.3f}"
        )
    b, a = summaries["before"], summaries["after"]
    def ratio(x, y):
        return f"{y / x:.2f}x" if x else "n/a"
    print(
        f"after/before: throughput {ratio(b['throughput_MB_s']['median'], a['throughput_MB_s']['median'])}, "
        f"p95 {ratio(b['total']['p95']['median'], a['total']['p95']['median'])}, "
        f"p99 {ratio(b['total']['p99']['median'], a['total']['p99']['median'])}, "
        f"max worst {ratio(b['total']['max']['worst'], a['total']['max']['worst'])}"
    )

    if args.save:
        out_path = Path(args.save).expanduser()
        out_path.parent.mkdir(parents=True, exist_ok=True)
        with open(out_path, "w", encoding="utf-8") as handle:
            json.dump(results, handle, indent=2)
            handle.write("\n")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (RuntimeError, subprocess.TimeoutExpired) as exc:
        print(f"latency: {exc}", file=sys.stderr)
        sys.exit(1)
