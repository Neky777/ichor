# ICHOR 0.1 replay performance

These are historical measurements. See [Terminal Lab](lab.md) for the 0.2 comparison and its reproduction steps.

On one Apple M1 Pro, ICHOR processed five synthetic output streams **3.50× to 10.93× as fast as** the vt100 0.18.1 adapter when both inputs were already in memory. For the two CLI programs, including startup, input and final JSON output, the speed ratio was **3.11× to 8.27×**. Peak process memory was similar on the long ASCII replay.

The reference uses the Rust parser from NEKYIA's PTY engine. These measurements cover the common operations exercised here. The parsers have different feature coverage. They do not rank graphical terminals or measure SwiftTerm, GPU rendering, key-to-screen latency, remote transport, idle wakeups or a running NEKYIA session.

## In-memory processing

Median wall time in milliseconds. Each row has 100,000 updates. The last column divides the reference median by the optimized ICHOR median. [Individual runs](../benchmarks/results/m1-pro-feed.json)

| Workload | Previous on 0.0.19 | Previous on 0.0.23 | ICHOR on 0.0.23 | vt100 0.18.1 | Speed ratio |
| --- | ---: | ---: | ---: | ---: | ---: |
| Colored ASCII scrolling | 20.25 | 21.61 | 13.93 | 152.34 | 10.93× |
| Russian output | 179.62 | 173.48 | 27.30 | 159.03 | 5.83× |
| Mixed scripts and symbols | 162.32 | 159.14 | 36.09 | 154.49 | 4.28× |
| Progress line | 18.19 | 18.92 | 12.28 | 60.17 | 4.90× |
| Terminal UI repaint | 133.75 | 131.33 | 35.50 | 124.25 | 3.50× |

Both previous builds use [317ea32](https://github.com/Neky777/ichor/commit/317ea322329a23103b2c23f3b9418aa40bc6ce91). Switching compilers alone was slightly slower for ASCII and progress and slightly faster on the other three loads. With Blood 0.0.23 held constant, changing the engine improved throughput by 1.54× to 6.35×.

ICHOR batches one-column ASCII and canonical two- and three-byte UTF-8 scalars. The streaming parser handles partial or invalid sequences, combining marks and wide glyphs. A cleared row keeps the background of its blank suffix. Overwriting a recycled line no longer requires writing every blank cell first. The row still reserves cell storage.

## Complete replay

Median milliseconds from launch through the final JSON frame and exit. CPU columns measure user plus system CPU time in each child process. [Individual runs, including both earlier builds](../benchmarks/results/m1-pro-process.json)

| Workload | ICHOR wall | vt100 wall | Speed ratio | ICHOR CPU | vt100 CPU |
| --- | ---: | ---: | ---: | ---: | ---: |
| Colored ASCII scrolling | 19.25 | 159.22 | 8.27× | 17.42 | 156.46 |
| Russian output | 32.88 | 164.49 | 5.00× | 30.88 | 161.63 |
| Mixed scripts and symbols | 42.51 | 160.44 | 3.77× | 40.57 | 158.17 |
| Progress line | 16.17 | 65.00 | 4.02× | 14.45 | 63.09 |
| Terminal UI repaint | 42.14 | 131.01 | 3.11× | 40.33 | 128.79 |

A separate macOS `/usr/bin/time -l` run of the same CLI commands on the ASCII stream gave a median maximum resident set size of **6.92 MiB** for ICHOR and **6.98 MiB** for the reference. Seven measured launches followed one warmup, alternating order. These figures include the entire short-lived process. The small difference provides little evidence of an advantage in memory usage.

## Method

- Apple M1 Pro, 16 GiB, macOS 27.0.1, arm64, Python 3.9.6. Measured on 2026-12-26. Blood 0.0.19 (`54f5e63e`) and 0.0.23 (`d1b78d0b`), rustc 1.100.1. Release builds throughout.
- A fresh terminal has 120 columns, 32 rows and a history limit of 1,200 rows. Each executable runs once for warmup and seven times for measurement. The order rotates each round. Ratios use unrounded medians.
- The [driver](../scripts/bench.py) writes each stream to a temporary file once and rewinds it before every run. Earlier experiments fed stdin through Python while capturing output. On this host the Python pipe writer could dominate elapsed time. Compare earlier sources using this driver.
- The [Blood timing entry point](../benchmarks/feed.blood.in) and [Rust reference](../benchmarks/vt100/src/main.rs) preload the bytes and create the terminal before starting their clocks. They process 16 KiB chunks, stop timing after input processing, then emit a frame for verification. The production executable contains no benchmark clock.
- Three workloads repeat colored lines and scroll through the history limit. Progress repeatedly erases and rewrites the same line. Repaint cycles through all 32 rows with changing numbers, paths, box drawing and multilingual text. The driver checks every final screen row, cursor coordinates and visibility, dimensions, alternate-screen state and history length. It does not compare every intermediate frame, cell attribute or history entry.
- The workload runs use synthetic data only. Live agent captures, input latency under load, sustained memory per session and Linux measurements remain open.

## Reproduce

Use the compiler from the [build instructions](../README.md#try-it). The optional reference needs Cargo with Rust 2024 support. Rust dependencies are confined to the benchmark folder.

```sh
make bench
make compare
```

To retain samples and include an earlier ICHOR executable, supply a binary of the same type for each mode. The following example compares against the previous source using Blood 0.0.23. Substitute the older compiler path in both baseline build commands for `base19`.

```sh
make build/ichor build/ichor-feed
cargo build --release --locked --target-dir benchmarks/vt100/target --manifest-path benchmarks/vt100/Cargo.toml
ref=benchmarks/vt100/target/release/ichor-vt100-reference
compiler="${BLOOD:-$(command -v blood)}"
"$compiler" --version
base=$(mktemp -d)
git archive 317ea32 | tar -x -C "$base"
mkdir -p "$base/benchmarks"
cp benchmarks/feed.blood.in "$base/benchmarks/"
cp scripts/build-feed.sh "$base/scripts/"
(
    cd "$base" || exit 1
    "$compiler" build --release -o process
    sh scripts/build-feed.sh "$compiler" feed
)
python3 scripts/bench.py --reference "$ref" --baseline "base23=$base/process" --save build/process.json
python3 scripts/bench.py --memory --reference "$ref" --baseline "base23=$base/feed" --save build/feed.json
```
