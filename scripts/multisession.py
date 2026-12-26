#!/usr/bin/env python3
"""Run independent ICHOR terminals receiving concurrent synthetic agent output.

The C harness is compiled into a private temporary directory against the existing
build/libichor.a and build/ichor.h. All child processes, scratch files and
optional scripts/bench.py runs stay inside that directory and it is removed on
exit. No repository files are modified.
"""

import argparse
import hashlib
import json
import math
import os
import platform
import shutil
import statistics
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "benchmarks" / "multisession.c"
BUILD = ROOT / "build"
HEADER = BUILD / "ichor.h"
LIBRARY = BUILD / "libichor.a"
FEED_BINARY = BUILD / "ichor-feed"
LATENCY_KEYS = ("p50", "p95", "p99", "max")


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def compile_harness(directory, cc):
    for path in (SOURCE, HEADER, LIBRARY):
        if not path.is_file():
            raise RuntimeError(f"missing {path.relative_to(ROOT)}")
    output = directory / "multisession"
    command = [
        cc, "-std=gnu11", "-O3", "-Wall", "-Wextra", "-pthread",
        f"-I{BUILD}", str(SOURCE), str(LIBRARY), "-lutil", "-o", str(output),
    ]
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError("compile failed:\n" + " ".join(command) + "\n" + result.stderr)
    return output


def finite_nonnegative(value):
    return (isinstance(value, (int, float)) and not isinstance(value, bool)
            and math.isfinite(value) and value >= 0)


def positive(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and value > 0


def validate_latency(entry, where):
    if not isinstance(entry, dict):
        raise RuntimeError(f"missing latency object: {where}")
    for key in LATENCY_KEYS:
        if not finite_nonnegative(entry.get(key)):
            raise RuntimeError(f"invalid latency {key} at {where}: {entry.get(key)!r}")
    if not (entry["p50"] <= entry["p95"] <= entry["p99"] <= entry["max"]):
        raise RuntimeError(f"non-monotonic latency at {where}: {entry!r}")


def validate_run(data, sessions):
    if not isinstance(data, dict) or data.get("version") != 1:
        raise RuntimeError("harness did not return version 1 JSON")
    if data.get("ok") is not True:
        raise RuntimeError("harness reported ok=false")
    if data.get("sessions") != sessions:
        raise RuntimeError(f"wrong session count: {data.get('sessions')!r}")
    geometry = data.get("geometry") or {}
    if (geometry.get("cols"), geometry.get("rows"), geometry.get("history")) != (120, 32, 1200):
        raise RuntimeError(f"wrong geometry: {geometry!r}")
    workload = data.get("workload") or {}
    probes = workload.get("probes_per_session")
    if not isinstance(probes, int) or probes <= 0:
        raise RuntimeError(f"invalid probes_per_session: {probes!r}")
    if not positive(data.get("elapsed_s")) or not positive(data.get("bytes")):
        raise RuntimeError("missing elapsed or byte counters")
    expected_rate = data["bytes"] / data["elapsed_s"] / 1e6
    if not positive(data.get("throughput_MB_s")) or abs(data["throughput_MB_s"] - expected_rate) > max(
            0.01, expected_rate * 0.002):
        raise RuntimeError(f"inconsistent throughput: {data.get('throughput_MB_s')!r} vs {expected_rate:.4f}")
    validate_latency(data.get("latency_ms"), f"{sessions}-session aggregate")

    process = data.get("process") or {}
    for key in ("cpu_ms", "user_ms", "system_ms", "cpu_percent"):
        if not finite_nonnegative(process.get(key)):
            raise RuntimeError(f"invalid process field {key}: {process.get(key)!r}")
    for key in ("prefill_peak_rss_bytes", "peak_rss_bytes"):
        value = process.get(key)
        if not isinstance(value, int) or value <= 0:
            raise RuntimeError(f"invalid process field {key}: {value!r}")
    if process["peak_rss_bytes"] < process["prefill_peak_rss_bytes"]:
        raise RuntimeError("peak RSS fell below prefill RSS")
    expected_cpu = process["cpu_ms"] / (data["elapsed_s"] * 1000.0) * 100.0
    if abs(process["cpu_percent"] - expected_cpu) > max(0.05, expected_cpu * 0.01):
        raise RuntimeError("inconsistent CPU percentage")

    results = data.get("session_results")
    if not isinstance(results, list) or len(results) != sessions:
        raise RuntimeError(f"expected {sessions} session results, got {type(results).__name__}")
    seen = set()
    for item in results:
        index = item.get("session")
        if not isinstance(index, int) or not (1 <= index <= sessions) or index in seen:
            raise RuntimeError(f"invalid session index: {index!r}")
        seen.add(index)
        if item.get("verified") is not True:
            raise RuntimeError(f"session {index} was not verified: {item.get('error')!r}")
        if item.get("error"):
            raise RuntimeError(f"session {index} has error: {item['error']!r}")
        if item.get("probes_verified") != probes:
            raise RuntimeError(f"session {index} verified {item.get('probes_verified')!r}/{probes} probes")
        if not positive(item.get("bytes")) or not positive(item.get("throughput_MB_s")):
            raise RuntimeError(f"session {index} has invalid byte counters")
        validate_latency(item.get("latency_ms"), f"session {index}")
    if seen != set(range(1, sessions + 1)):
        raise RuntimeError("session result indices are incomplete")


def run_harness(binary, sessions, timeout, env, cwd):
    command = [str(binary), str(sessions), "--timeout", str(timeout)]
    try:
        result = subprocess.run(command, capture_output=True, text=True, timeout=timeout + 5,
                                cwd=str(cwd), env=env)
    except subprocess.TimeoutExpired as exc:
        raise RuntimeError(f"harness timed out for {sessions} sessions") from exc
    if result.returncode:
        detail = result.stderr.strip()
        if not detail and result.stdout.strip():
            try:
                payload = json.loads(result.stdout)
                errors = [
                    f"{item.get('session')}:{item.get('error')}"
                    for item in payload.get("session_results", [])
                    if item.get("verified") is not True
                ]
                detail = "unverified sessions: " + ", ".join(errors[:5]) if errors else result.stdout[:300]
            except (json.JSONDecodeError, AttributeError):
                detail = result.stdout[:300]
        raise RuntimeError(
            f"harness failed for {sessions} sessions (rc {result.returncode}): {detail}"
        )
    try:
        data = json.loads(result.stdout)
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"harness returned invalid JSON: {result.stdout!r}") from exc
    validate_run(data, sessions)
    return data


def range_summary(values):
    return {"min": min(values), "median": statistics.median(values), "max": max(values)}


def summarize_trials(trials, probes):
    latencies = {key: [trial["latency_ms"][key] for trial in trials] for key in LATENCY_KEYS}
    per_session_p95 = [item["latency_ms"]["p95"] for trial in trials for item in trial["session_results"]]
    per_session_throughput = [
        item["throughput_MB_s"] for trial in trials for item in trial["session_results"]
    ]
    elapsed = [trial["elapsed_s"] for trial in trials]
    throughput = [trial["throughput_MB_s"] for trial in trials]
    cpu_ms = [trial["process"]["cpu_ms"] for trial in trials]
    cpu_percent = [trial["process"]["cpu_percent"] for trial in trials]
    prefill_rss = [trial["process"]["prefill_peak_rss_bytes"] for trial in trials]
    peak_rss = [trial["process"]["peak_rss_bytes"] for trial in trials]
    verified = sum(
        1 for trial in trials for item in trial["session_results"] if item["verified"] is True
    )
    expected = sum(trial["sessions"] for trial in trials)
    return {
        "trials": len(trials),
        "probes_per_session": probes,
        "verified_sessions": verified,
        "expected_sessions": expected,
        "elapsed_s": range_summary(elapsed),
        "throughput_MB_s": range_summary(throughput),
        "latency_ms": {
            key: {"median": statistics.median(values), "worst": max(values)}
            for key, values in latencies.items()
        },
        "process": {
            "cpu_ms": range_summary(cpu_ms),
            "cpu_percent": {"median": statistics.median(cpu_percent)},
            "prefill_peak_rss_bytes": {
                "median": statistics.median(prefill_rss), "max": max(prefill_rss)
            },
            "peak_rss_bytes": {"median": statistics.median(peak_rss), "max": max(peak_rss)},
        },
        "per_session": {
            "p95_ms": range_summary(per_session_p95),
            "throughput_MB_s": range_summary(per_session_throughput),
        },
    }


def bench_adapters():
    candidates = [
        ("ghostty", ROOT / ".work" / "ghostty" / "ichor-ghostty", None),
        ("alacritty", ROOT / ".work" / "alacritty" / "target" / "release"
         / "ichor-alacritty-reference", None),
        ("kitty", ROOT / "benchmarks" / "kitty" / "ichor-kitty-reference",
         Path(os.environ.get(
             "ICHOR_KITTY_EXE",
             str(ROOT / ".work" / "kitty" / "vendor" / "kitty.app" / "Contents" / "MacOS" / "kitty"),
         ))),
    ]
    selected = []
    for label, path, required in candidates:
        if not (path.is_file() and os.access(path, os.X_OK)):
            continue
        if required is not None and not (required.is_file() and os.access(required, os.X_OK)):
            continue
        selected.append((label, path))
    return selected


def run_comparison(directory, env, runs, lines):
    if not (FEED_BINARY.is_file() and os.access(FEED_BINARY, os.X_OK)):
        raise RuntimeError("build/ichor-feed is required for --compare")
    adapters = bench_adapters()
    if not adapters:
        raise RuntimeError("no local ghostty/alacritty/kitty adapters are available for --compare")
    bench_save = directory / "bench.json"
    command = [
        sys.executable, str(ROOT / "scripts" / "bench.py"), str(FEED_BINARY),
        "--memory", "--runs", str(runs), "--lines", str(lines),
    ]
    for label, path in adapters:
        command += ["--engine", f"{label}={path}"]
    command += ["--save", str(bench_save)]
    result = subprocess.run(command, capture_output=True, text=True, timeout=300,
                            cwd=str(ROOT), env=env)
    if result.returncode:
        raise RuntimeError(
            "scripts/bench.py comparison failed:\n" + result.stdout + "\n" + result.stderr
        )
    data = json.loads(bench_save.read_text(encoding="utf-8"))
    cases = {}
    for name, entry in data.get("cases", {}).items():
        cases[name] = {
            "bytes": entry["bytes"],
            "median_ms": {
                label: statistics.median(samples)
                for label, samples in entry["milliseconds"].items()
            },
        }
    return {
        "scope": "single-session in-memory replay via scripts/bench.py; not multi-session",
        "runs": runs,
        "lines": lines,
        "system": data.get("system"),
        "engines": ["ichor"] + [label for label, _ in adapters],
        "cases": cases,
        "stdout": result.stdout,
    }


def print_summary(report):
    artifact = report["artifact"]
    print(f"{report['system']} | 120x32, history 1200 | ICHOR multisession agent CLI workload")
    print(f"libichor.a sha256 {artifact['libichor_sha256'][:16]} "
          f"ichor.h sha256 {artifact['ichor_header_sha256'][:16]}")
    print()
    print(f"{'sessions':>8} {'trials':>6} {'throughput MB/s':>24} {'p50 ms':>8} {'p95 ms':>8} "
          f"{'p99 ms':>8} {'max ms':>8} {'CPU ms':>9} {'CPU %':>7} {'RSS MiB':>8} {'verified':>9}")
    total_verified = 0
    total_expected = 0
    for key in sorted(report["sessions"], key=int):
        item = report["sessions"][key]
        summary = item["summary"]
        thr = summary["throughput_MB_s"]
        lat = summary["latency_ms"]
        proc = summary["process"]
        prefill_mib = proc["prefill_peak_rss_bytes"]["median"] / (1024 * 1024)
        peak_mib = proc["peak_rss_bytes"]["median"] / (1024 * 1024)
        print(
            f"{int(key):>8} {summary['trials']:>6} "
            f"{thr['median']:>8.2f} [{thr['min']:>6.2f}..{thr['max']:>6.2f}] "
            f"{lat['p50']['median']:>8.3f} {lat['p95']['median']:>8.3f} "
            f"{lat['p99']['median']:>8.3f} {lat['max']['worst']:>8.3f} "
            f"{proc['cpu_ms']['median']:>9.2f} {proc['cpu_percent']['median']:>7.1f} "
            f"{prefill_mib:>4.1f}/{peak_mib:<4.1f} "
            f"{summary['verified_sessions']:>3}/{summary['expected_sessions']:<3}"
        )
        total_verified += summary["verified_sessions"]
        total_expected += summary["expected_sessions"]
    print()
    print(f"All {total_verified}/{total_expected} session runs verified: per-session footer probes, "
          "final frame, cursor, dimensions, alternate screen, history and styles.")
    print("Latency: PTY probe write -> verified incremental snapshot; rendering excluded.")
    print("RSS column: median prefill peak / median run peak for the harness process.")
    comparison = report.get("comparison")
    if comparison:
        print()
        print("scripts/bench.py single-session in-memory comparison (not multi-session):")
        if comparison.get("stdout"):
            print(comparison["stdout"].rstrip())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sessions", nargs="+", type=int, default=[1, 10, 30],
                        metavar="N", help="session counts to test (default: 1 10 30)")
    parser.add_argument("--trials", type=int, default=3,
                        help="measured trials per session count (default: 3)")
    parser.add_argument("--warmup", type=int, default=1,
                        help="discarded warmup runs per session count (default: 1)")
    parser.add_argument("--timeout", type=float, default=60.0,
                        help="per-harness-run timeout in seconds (default: 60)")
    parser.add_argument("--cc", default=os.environ.get("CC", "cc"),
                        help="C compiler command (default: cc)")
    parser.add_argument("--json", action="store_true", help="print the full JSON report")
    parser.add_argument("--save", metavar="PATH", help="write the full JSON report to PATH")
    parser.add_argument("--compare", action="store_true",
                        help="also run scripts/bench.py on local headless adapters")
    parser.add_argument("--compare-runs", type=int, default=3,
                        help="scripts/bench.py runs per engine/case (default: 3)")
    parser.add_argument("--compare-lines", type=int, default=20000,
                        help="scripts/bench.py lines per case (default: 20000)")
    args = parser.parse_args()

    counts = list(dict.fromkeys(args.sessions))
    if not counts or any(n < 1 or n > 30 for n in counts):
        parser.error("session counts must be between 1 and 30")
    if not (1 <= args.trials <= 25):
        parser.error("--trials must be between 1 and 25")
    if not (0 <= args.warmup <= 10):
        parser.error("--warmup must be between 0 and 10")
    if not (0 < args.timeout <= 300):
        parser.error("--timeout must be in (0, 300]")
    if not (1 <= args.compare_runs <= 25):
        parser.error("--compare-runs must be between 1 and 25")
    if not (2000 <= args.compare_lines <= 1_000_000):
        parser.error("--compare-lines must be between 2000 and 1000000")

    directory = Path(tempfile.mkdtemp(prefix="ichor-multisession-"))
    os.chmod(directory, 0o700)
    env = os.environ.copy()
    env["TMPDIR"] = str(directory)
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    try:
        binary = compile_harness(directory, args.cc)
        raw = {n: [] for n in counts}
        for n in counts:
            for _ in range(args.warmup):
                run_harness(binary, n, args.timeout, env, directory)
        order = list(counts)
        for _ in range(args.trials):
            for n in order:
                raw[n].append(run_harness(binary, n, args.timeout, env, directory))
            order = order[1:] + order[:1]

        report = {
            "version": 1,
            "system": " ".join((platform.system(), platform.release(), platform.machine())),
            "python": platform.python_version(),
            "artifact": {
                "libichor_sha256": sha256(LIBRARY),
                "ichor_header_sha256": sha256(HEADER),
                "harness_source": str(SOURCE.relative_to(ROOT)),
            },
            "scope": "multi-session headless PTY parse and snapshot; rendering excluded",
            "sessions": {},
        }
        for n in counts:
            probes = raw[n][0]["workload"]["probes_per_session"]
            report["sessions"][str(n)] = {
                "summary": summarize_trials(raw[n], probes),
                "trials": raw[n],
            }
        if args.compare:
            report["comparison"] = run_comparison(
                directory, env, args.compare_runs, args.compare_lines
            )
        text = json.dumps(report, indent=2, ensure_ascii=False) + "\n"
        if args.save:
            out = Path(args.save).expanduser()
            out.parent.mkdir(parents=True, exist_ok=True)
            out.write_text(text, encoding="utf-8")
        if args.json:
            print(text, end="")
        else:
            print_summary(report)
        return 0
    finally:
        shutil.rmtree(directory, ignore_errors=True)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (RuntimeError, OSError, ValueError) as exc:
        print(f"multisession: {exc}", file=sys.stderr)
        sys.exit(1)
