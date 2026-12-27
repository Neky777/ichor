# ICHOR 0.11 · Terminal replay

How much time does each engine spend processing the same bytes? The agent
workload replays 100,000 status updates with 25,000 simulated tool results.
It mixes cursor movement, ANSI colors, rewrites and multilingual text.
All 12,150,029 bytes are synthetic.

![Median processing time for 100,000 synthetic agent updates. The first row of the table gives the exact values.](agent-replay.svg)

## Results

Median milliseconds per 100,000 updates on one Apple M1 Pro. Lower is faster.
The chart shows one build per engine, using the standard Blood release build
for ICHOR. The second timing column uses the same ICHOR sources
compiled by TALOS without profile feedback.

| Workload | ICHOR · Blood | ICHOR · TALOS | libghostty-vt | alacritty_terminal | kitty Screen |
| --- | ---: | ---: | ---: | ---: | ---: |
| Agent output | 31.648 | 31.618 | 46.075 | 78.616 | 95.135 |
| ASCII scrolling | 7.390 | 7.403 | 10.026 | 59.993 | 43.604 |
| Cyrillic | 18.278 | 12.989 | 24.662 | 57.471 | 82.938 |
| Mixed Unicode | 22.049 | 15.723 | 27.660 | 64.929 | 83.201 |
| Progress line | 10.811 | 9.542 | 18.124 | 37.580 | 31.254 |
| TUI repaint | 29.859 | 25.908 | 37.148 | 68.036 | 85.556 |

[All 450 timed samples](../benchmarks/results/m1-pro-011-feed.json) ·
[Workload generator and checks](../scripts/bench.py) ·
[ICHOR timer](../benchmarks/feed.blood.in)

On agent output, the two ICHOR medians differ by 0.030 ms. Their sample
ranges overlap. The larger changes are in Cyrillic and mixed Unicode.
The [TALOS library study](https://github.com/Neky777/talos/blob/main/bench/flow.md)
uses a different revision, entry point, workload mix and compiler profiles.

## What the timer covers

The adapter preloads the stream and initializes a 120 × 32 grid with 1,200
logical history rows. It times feeding 16 KiB chunks into the terminal core.
Process startup, file loading, final snapshot extraction, PTY traffic,
graphics, display presentation and model generation fall outside this timer.
These results describe parsing and screen updates. They cannot establish
how quickly a keypress becomes visible in a terminal app.

Each case runs in fresh processes. The driver warms up each build once,
then rotates the order of the five builds across 15 timed rounds. Each
build occupies every position three times. Each replay must match the
expected final visible text, dimensions, cursor coordinates and visibility,
active screen and logical history count. The check covers the final state
only. Styles, intermediate frames and retained history contents can differ.

## Versions and differences

Recorded on 28 December 2026 on Apple M1 Pro, macOS 27.0.1 arm64, with
Python 3.9.6, Apple Clang 21 and rustc 1.100.1. Machine load and thermal
conditions can change the timings.

- [ICHOR 0.11.0-dev](https://github.com/Neky777/ichor/tree/513ce1cfa3fa24861aed5ec33cddde74ac108ec5) uses Blood 0.0.23 (`d1b78d0b`) release defaults.
- [TALOS 0.4.0-rc1](https://github.com/Neky777/talos/tree/7963c5e75cd04de8c940f4ae612bceb12e1c60e7) compiles the same benchmark entry point with LLVM 23.1.5. Neither ICHOR build trained on the replays.
- [libghostty-vt 1.1.0](../benchmarks/ghostty) uses the ReleaseFast SIMD library. The adapter allows 1,595 physical history rows to account for page eviction and exposes the last 1,200.
- [alacritty_terminal 0.26.0](../benchmarks/alacritty) uses its VTE processor and a listener that discards events.
- [kitty 0.51.1](../benchmarks/kitty) uses the native Screen through kitty's Python test API. The timed path includes Python dispatch and input buffer copies. The desktop application has a different input loop.

## Reproduce

Use an Apple silicon Mac. Start in a clean ICHOR checkout with Blood on
your `PATH`. Follow the adapter links above to prepare all three references.
For the optional second build, follow the [TALOS setup](https://github.com/Neky777/talos#build-a-program)
and put the TALOS checkout next to ICHOR.

```sh
make build/ichor-feed
(
  set -eu
  src="$(mktemp -d)"
  trap 'rm -rf "$src"' EXIT
  for file in *.blood; do
    case "$file" in main.blood|*_tests.blood|session.blood) continue ;; esac
    cp "$file" "$src/"
  done
  cp benchmarks/feed.blood.in "$src/main.blood"
  ../talos/talos build "$src" -o build/ichor-talos-feed
)

python3 scripts/bench.py build/ichor-feed --memory \
  --baseline talos=build/ichor-talos-feed \
  --engine ghostty=.work/ghostty/ichor-ghostty \
  --engine alacritty=.work/alacritty/target/release/ichor-alacritty-reference \
  --engine kitty=benchmarks/kitty/ichor-kitty-reference \
  --runs 15 --lines 100000 --save build/replay.json
```

To run without TALOS, omit the parenthesized block and the `--baseline` line.
Run `python3 scripts/replay-chart.py` to regenerate the chart and print
the table from the archived samples. Local runs stay in `build/`.
