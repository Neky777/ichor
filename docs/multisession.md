# Headless multi-session ICHOR benchmark

A reproducible test for **1, 10 and 30 concurrently active, independent ICHOR
terminals** driven by a synthetic agent CLI mixed output stream. Rendering is
excluded. The test reports throughput, update latency, process CPU and peak
RSS, and verifies every session's updates and final visible frame.

For a measured run, see [Alpha 17 results](alpha17.md#independent-ptys).
Run the command on the target core. The driver records the SHA-256 hashes of
`build/libichor.a` and `build/ichor.h` so results stay tied to the exact
artifact that was tested.

## Files

- [`benchmarks/multisession.c`](../benchmarks/multisession.c) — C harness linked
  against the existing `build/libichor.a` using `build/ichor.h`.
- [`scripts/multisession.py`](../scripts/multisession.py) — driver. Compiles the
  harness into a private `0700` temporary directory, runs warmups and trials,
  validates every harness result and removes the temporary directory on exit.
  It never rebuilds or modifies `build/`, `.work/` or source files.

## Reproduce

Prerequisites: an existing `build/libichor.a` and `build/ichor.h` for the core
under test, a C11 compiler (`cc` by default, override with `--cc`), Python 3 and
POSIX PTY support (`-lutil`). No network access, package installation or GUI is
used.

Short run (1 warmup + 3 measured trials for `1 10 30`, one table):

```sh
python3 scripts/multisession.py
```

Shortest smoke run (no warmup, one trial per count):

```sh
python3 scripts/multisession.py --trials 1 --warmup 0
```

Optional full JSON report on stdout, or saved to a path you choose:

```sh
python3 scripts/multisession.py --json
python3 scripts/multisession.py --trials 5 --warmup 1 --save /path/to/report.json
```

The driver creates its own private temporary directory (`ichor-multisession-*`
under the system temporary directory, mode `0700`), puts the compiled harness
and all child `TMPDIR` scratch data there, and deletes it on exit. `--save`
writes only the requested JSON report; without it nothing persists outside the
temporary directory.

### Optional `scripts/bench.py` comparison

The local Ghostty VT, Alacritty and kitty adapters are single-terminal,
in-memory stdin consumers. They cannot run 10 or 30 concurrent terminals and
have no PTY, update-latency or process-memory interface. The optional
`--compare` leg therefore runs the unmodified `scripts/bench.py --memory` over
its fixed five replay workloads (`scroll`, `russian`, `mixed`, `progress`,
`repaint`) with ICHOR `build/ichor-feed` and every available local adapter:

```sh
python3 scripts/multisession.py --compare
# keep a comparison quick:
python3 scripts/multisession.py --trials 1 --warmup 0 --sessions 1 \
  --compare --compare-runs 1 --compare-lines 2000
```

Local adapters are used when present and executable:
`.work/ghostty/ichor-ghostty`,
`.work/alacritty/target/release/ichor-alacritty-reference` and
`benchmarks/kitty/ichor-kitty-reference` (with kitty's local executable or
`ICHOR_KITTY_EXE`). The comparison is a separate single-session, in-memory
parser replay on `scripts/bench.py`'s fixed workloads, including its `mixed`
Unicode case. It is **not** the multi-session agent CLI PTY workload and must
not be presented as a 10/30-session or latency comparison. The driver keeps the
bench.py subprocess and its output inside the private temporary directory and
sets `PYTHONDONTWRITEBYTECODE=1` and `TMPDIR` for its children.

## Workload

- Geometry: 120 columns × 32 rows, history capacity 1,200 rows.
- Each session has its own PTY pair in raw mode, its own ICHOR handle
  (`ichor_create`), its own view/cell buffer and dirty-row buffer. There is no
  shared terminal state; session IDs `S01`…`S30` appear in probe footers and in
  the final frame so cross-wired results fail verification.
- Before timing, each handle is prefilled with 1,300 synthetic mixed log lines
  (filling the history ring to 1,200 rows) and a full snapshot is checked. The
  prefill buffer is freed before measuring prefill peak RSS.
- Active phase: one producer thread per session starts at a common gate and
  writes through its PTY slave. The stream uses a scroll region for rows 1–30
  and a fixed two-row footer (rows 31–32). Each session receives 5 passes of 48
  shared ~4 KiB chunks (mixed ANSI SGR colours, Cyrillic, CJK, combining marks,
  box drawing, check marks, diff lines, tool logs, carriage-return/erase-line
  progress updates and multi-row status repaints), 240 footer probes, and a
  final deterministic 32-row report. About 1.05 MB per session crosses the PTY.
- A single main thread polls all master descriptors, reads up to 8 KiB per
  session per turn, calls `ichor_feed`, takes an incremental
  `ichor_snapshot`, and records verified probes. No real agent, shell, model,
  network or renderer is involved; all bytes are synthetic.

## What is measured

- **Throughput**: aggregate bytes fed through all PTYs divided by wall time
  from the start gate to the last session's final verification (decimal MB/s,
  10^6 bytes/s). Per-session throughput is also reported. This includes PTY
  transfer, producer threads, parsing, snapshots and verification. Compilation,
  process launch and prefill setup are outside the timed window.
- **Update latency**: 240 probes per session. Each probe redraws the fixed
  footer with string-formatted expected lines containing the session ID, probe
  number and progress bar. The producer timestamps immediately before writing
  the probe to the PTY; the reader verifies both footer rows (and dirty rows)
  in the incremental snapshot. Latency is timestamp-to-verified-snapshot, so it
  includes PTY buffering/backpressure, scheduling, `ichor_feed`,
  `ichor_snapshot` and verification. It excludes rendering, display scanout and
  keyboard input. Percentiles use nearest-rank over each trial's samples;
  the driver keeps every trial and reports median and worst across trials plus
  per-session p95 and throughput ranges in JSON.
- **CPU**: `getrusage(RUSAGE_SELF)` user+system CPU delta over the active timed
  phase, covering all harness threads (PTY writers plus the main feed/snapshot
  thread), divided by wall time for CPU percentage. It is process CPU for the
  harness and includes PTY, producer-formatting and verification overhead, not
  an isolated parser measurement. Prefill setup CPU is excluded.
- **Memory**: `ru_maxrss` peak RSS (bytes on macOS; kB converted to bytes on
  Linux) after prefill setup (`prefill_peak_rss_bytes`) and at the end of the
  active phase (`peak_rss_bytes`). It covers the whole harness process: ICHOR
  handles, prefilled history, shared workload templates, per-session views,
  PTY descriptors, thread stacks and libc/runtime overhead. It is not an
  isolated per-handle allocation figure; subtracting the 1-session value is at
  best a rough incremental estimate and is not reported as exact.

## What is verified

For every session on every trial:

1. Prefill snapshot exists and reports 1,200 history rows.
2. Each of the 240 probe footers matches the independently formatted expected
   two-line text (session ID, probe number, progress bar) and updates the
   expected dirty footer rows before the probe is counted.
3. After the producer receives acknowledgement of the final probe and writes
   the final report, `ichor_finish` and a full `since=0` snapshot are taken.
   All 32 visible rows are compared against independently constructed expected
   UTF-8 rows. Dimensions, cursor position (x=23, y=24), cursor visibility,
   primary screen, history count 1,200, and selected styles (bold green title,
   cyan check row, truecolour status foreground, bold final token) are checked.
4. The driver rejects the run unless the JSON is well-formed, `ok` is true,
   every session result has `verified: true`, `probes_verified == 240`, unique
   session indices, finite non-negative latency percentiles, consistent
   throughput/CPU arithmetic and valid RSS counters. Any failure, timeout or
   crash exits non-zero with diagnostics.

## Boundaries and caveats

- Synthetic output is not a capture of a real agent CLI. It excludes real tool
  execution, model latency, terminal input/key echo, keyboard protocols,
  alternate-screen TUIs (the final state is primary screen), hyperlinks/OSC,
  selection, resizing/reflow and scrollback queries during the timed phase.
- All terminals live in one harness process and one main service thread, with
  one producer thread per PTY. This measures an embedding-style multi-handle
  process, not N separate processes, a GUI application, the NEKYIA holder,
  remote sessions or Metal rendering.
- Prefill fills history before timing; active-phase logs use a scroll region
  and the final state must still report the 1,200-row history cap. Workload
  bytes and setup are intentionally synthetic and repeatable.
- CPU and latency include OS scheduling and PTY overhead and are sensitive to
  machine load; run one test at a time on an idle machine, avoid parallel
  benchmarks, and treat medians/ranges across alternating trials as the result.
  No CPU pinning, QoS override or system setting is changed.
- `--compare` covers only single-session in-memory replay through
  `scripts/bench.py`'s fixed workloads. Cross-engine parser features differ and
  the adapters do not implement identical terminal subsets or memory layouts.
