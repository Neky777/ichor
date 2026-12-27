# Terminal Lab · ICHOR 0.2.0-dev

These historical results use the [0.2 sources](https://github.com/Neky777/ichor/tree/20aaf7c70e30c69574c030a339f212689b07286f). See [0.3](interaction.md) for the updated PTY harness and CLI replay.

On this M1 Pro, the process holding 100 prefilled PTYs used **90.6 MiB** of peak resident memory, down from **493.3 MiB**. In five synthetic feeds, ICHOR processed the same input **1.26–2.06×** as fast as the next fastest adapter, libghostty-vt. The comparison covers a small common subset of terminal behavior. It cannot establish which complete application feels fastest.

![Measured results displayed in ICHOR's own Metal renderer](lab.png)

[Replay samples](../benchmarks/results/m1-pro-02-feed.json) · [Memory samples and latency percentiles](../benchmarks/results/m1-pro-02-load.json) · [0.1 source](https://github.com/Neky777/ichor/tree/cd0d0e2277c66b5339721e40a96b719b5c46c47a)

Measured on 2026-12-27 with an Apple M1 Pro, 16 GiB of RAM and macOS 27.0.1 arm64. Both ICHOR builds used Blood 0.0.23 in release mode. The harness used Python 3.9.6. Rust adapters used rustc 1.100.1 in release mode. Every input was generated locally.

## Headless replay

Median milliseconds per 100,000 updates. Lower is better.

| Workload | ICHOR 0.2 | ICHOR 0.1 | Ghostty VT | Alacritty | kitty | vt100 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Colored ASCII scroll | 7.41 | 13.70 | 10.54 | 61.68 | 45.86 | 153.34 |
| Russian output | 15.18 | 27.28 | 25.91 | 62.75 | 86.66 | 159.70 |
| Mixed Unicode | 21.19 | 36.71 | 28.77 | 68.18 | 86.56 | 155.83 |
| Progress overwrite | 9.01 | 12.35 | 18.60 | 38.62 | 31.86 | 60.48 |
| Terminal UI redraw | 30.32 | 35.88 | 38.13 | 69.96 | 88.47 | 125.49 |

The [driver](../scripts/bench.py) uses one warmup and seven timed samples per case and adapter. Every sample runs in a fresh process. Order rotates after each round. Each adapter creates a 120 × 32 terminal and preloads the input. Its timer covers feeding the bytes in 16 KiB chunks. Startup, input loading, snapshot extraction, JSON encoding, PTY I/O and rendering are outside the timer.

The driver rejects any result with different final row text, grid size, cursor position or visibility, active screen or logical history length. It does not compare intermediate frames, attributes, scrollback contents or unsupported VT features. The workloads feature repeated text, which favors batching. They include few style changes per line.

- [libghostty-vt 1.1.0](../benchmarks/ghostty) used the macOS ReleaseFast SIMD build. Page eviction can remove 396 lines at this geometry. Its adapter allows up to 1,595 physical lines to expose the last 1,200, and reports both counts. That storage policy differs from an exact ring.
- [alacritty_terminal 0.26.0](../benchmarks/alacritty) runs its VTE processor with an empty event listener.
- [kitty 0.51.1](../benchmarks/kitty) uses the release binary's native Screen through the embedded Python test API. Its time includes Python dispatch and input-buffer copies. The normal application uses a different input loop.
- [vt100 0.18.1](../benchmarks/vt100) provides a reference for the parser used in NEKYIA. These timings exclude the rest of NEKYIA.

## Local PTYs and memory

[The load harness](../benchmarks/load.c) opens independent raw PTY pairs with one ICHOR handle per pair in a single process. It feeds 1,232 ANSI log lines directly to each core to fill a 120 × 32 screen and 1,200 lines of history. Memory columns show the median of three process peak RSS readings immediately after initialization, before the echo loop. Shells, models, graphical windows and kernel PTY buffers are outside this memory measurement.

| PTYs | 0.1 MiB | 0.2 MiB | Background MB/s | p50 ms | p95 ms | p99 ms | Max ms |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 6.97 | 2.94 | 0 | 0.121 | 0.782 | 2.597 | 3.631 |
| 50 | 247.69 | 46.38 | 5.48 | 0.151 | 2.024 | 5.347 | 6.067 |
| 100 | 493.31 | 90.56 | 10.47 | 0.163 | 1.885 | 4.835 | 20.403 |

The common cell shrank from 20 bytes to a four-byte word with a 21-bit Unicode scalar and an 11-bit style tag. Default and indexed foreground colors fit inline. RGB, background colors, flags and combining marks use [bounded per-row storage](../packed.blood). Dense truecolor changes can reduce the savings. A native snapshot still expands visible cells to 20 bytes for the client.

Latency columns cover 160 probes in one 0.2 run at each size. One producer thread echoes the key on the foreground slave and attempts a burst of up to 4 KiB per background slave every 8 ms. The table reports measured background bytes consumed per second. The reader polls the foreground first and verifies activity on every background PTY. Timing begins with the master write and ends after the echo reaches the expected cell in the incremental snapshot. The 20.403 ms maximum at 100 PTYs warrants a longer run with scheduling traces. The lower p95 at 100 than at 50 could be run-to-run noise.

## Metal preview

[The macOS renderer](../macos/MetalGrid.mm) uses a Core Text mask atlas, instanced quads and three shared instance buffers. The window requests frames on demand. The [offscreen check](../macos/Capture.mm) tests background, inverse, cursor and ink coverage for Latin, Cyrillic, CJK and a combining mark.

After eight warmup frames, 120 frames at 2160 × 1216 pixels took **0.529 ms p50, 1.575 ms p95 and 2.741 ms p99**. Each frame updates one progress line below 31 static lines. The timer starts before feeding the update and waits for the Metal command buffer to complete. This includes CPU work and submission. It excludes on-screen presentation, refresh synchronization and the compositor. The PTY and Metal tests run separately. Their percentiles cannot be added to obtain key-to-display latency.

## Embedding

`make library` produces `build/ichor.h` and `build/libichor.a`. [The C example](../tests/native.c) shows the calling convention.

1. Enter the Blood runtime on the owning thread with `blood_thread_enter()`. Zero indicates success. Create a handle with `ichor_create(cols, rows, history)` and keep its calls on that thread.
2. Pass arbitrary byte chunks to `ichor_feed`. Call `ichor_finish` at end of input. Use `ichor_resize` for geometry changes. ICHOR returns zero on a rejected call.
3. Give each reader a separate view, a row-major array of at least `cols × rows` cells and a dirty array of at least `rows` bytes. Keep all buffers disjoint. Supply revision zero to `ichor_snapshot` on first use and after replacing buffers. Save the returned revision. Subsequent calls leave unchanged rows in place and set one dirty byte per row. Cursor metadata can change without a dirty row.
4. Destroy the handle with `ichor_destroy` and leave the runtime with `blood_thread_leave()`. Clients own their arrays throughout.

The additive [viewport reader](viewport.md#reader-contract) in 0.12 also supports history and overlapping rows. It stores cells in a ring. Keep using `ichor_snapshot` if you require contiguous screen order.

## Reproduction

Use the [root build instructions](../README.md) and follow the adapter instructions for [Ghostty](../benchmarks/ghostty), [Alacritty](../benchmarks/alacritty) and [kitty](../benchmarks/kitty). From the repository root on macOS, run the relevant targets.

```sh
make check test native-test
make compare-engines
make load
make metal-check
make lab
```

`make compare-engines` writes fresh replay samples to `build/engines.json`. `make lab` renders the archived numbers so the pictured results stay tied to this report.

For the prior version, use a scratch directory and the same compiler. Build its replay binary before adding the 0.2 C bridge and export declaration for the memory comparison.

```sh
compiler="${BLOOD:-$(command -v blood)}"
"$compiler" --version
base=$(mktemp -d)
git archive cd0d0e2 | tar -x -C "$base"
(cd "$base" && mkdir -p build && sh scripts/build-feed.sh "$compiler" build/before-feed)
cp bridge.blood "$base/"
sed '/^}/i\
    ffi: Ffi { symbols: ["ichor_*"] }
' "$base/package.blood" > "$base/package.tmp"
mv "$base/package.tmp" "$base/package.blood"
(cd "$base" && "$compiler" build ichor --release --emit staticlib --emit-header ichor.h -o libichor.a)
cc -O3 -pthread -I"$base" benchmarks/load.c "$base/libichor.a" -lutil -o "$base/load"
make build/load build/ichor-feed
for count in 1 50 100; do
  for run in 1 2 3; do
    "$base/load" "$count" --memory
    build/load "$count" --memory
  done
done
cargo build --release --locked --target-dir benchmarks/vt100/target --manifest-path benchmarks/vt100/Cargo.toml
python3 scripts/bench.py --memory --baseline "v0.1=$base/build/before-feed" \
  --engine ghostty=.work/ghostty/ichor-ghostty --engine kitty=benchmarks/kitty/ichor-kitty-reference \
  --engine alacritty=.work/alacritty/target/release/ichor-alacritty-reference \
  --reference benchmarks/vt100/target/release/ichor-vt100-reference --save build/all-engines.json
```
