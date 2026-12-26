# ICHOR 0.8 · NEKYIA Alpha 26–35

All results below are from one Apple M1 Pro Mac. Feed, memory and presentation measurements describe different operations. They cannot be combined into a terminal ranking.

## Terminal core replay

The [replay script](../scripts/bench.py) generates six 100,000-update streams. The new agent workload mixes status rewrites, tool messages, ANSI styling, cursor visibility, Latin, Cyrillic and CJK text. It contains no private terminal captures. Data enters each adapter in 16 KiB chunks. An adapter must reproduce the expected final visible text, dimensions, cursor, screen and history count. The check does not validate every intermediate attribute or glyph.

Each number is the median in milliseconds after one warmup and five timed runs per engine, rotating the order. Lower is faster. These are in-memory feed times. Rendering, PTY traffic, process startup and model generation are outside this timer. Binding overhead and supported features differ. The run took place on a development machine with background work. Small differences such as mixed text need more samples.

| Workload | ICHOR | libghostty-vt 1.1.0 | alacritty_terminal 0.26.0 | kitty 0.51.1 |
| --- | ---: | ---: | ---: | ---: |
| Scrolling | 8.75 | 11.09 | 69.08 | 50.96 |
| Cyrillic | 20.20 | 28.25 | 70.66 | 98.05 |
| Mixed text | 34.54 | 35.85 | 84.36 | 113.58 |
| Progress | 12.04 | 21.33 | 42.40 | 38.85 |
| Repaint | 32.52 | 40.98 | 76.07 | 91.89 |
| Agent | 33.59 | 48.44 | 82.54 | 101.39 |

[Individual samples](../benchmarks/results/m1-pro-08-feed.json) · [Ghostty adapter](../benchmarks/ghostty/) · [Alacritty adapter](../benchmarks/alacritty/) · [kitty adapter](../benchmarks/kitty/)

Build the adapters as described in their directories, then run the following from the checkout.

```sh
make build/ichor-feed
python3 scripts/bench.py build/ichor-feed --memory --lines 100000 --runs 5 \
  --engine ghostty=.work/ghostty/ichor-ghostty \
  --engine alacritty=.work/alacritty/target/release/ichor-alacritty-reference \
  --engine kitty=benchmarks/kitty/ichor-kitty-reference --save build/engines.json
```

## History and height changes

Rows at least 32 columns wide can now retain a compact prefix through three quarters of the width. History still has a hard cell budget. When width stays fixed, retained rows transfer their existing buffers into the resized ring. Width changes still reflow primary text.

Median of three separate processes per case against 0.6 (26431e3) and 0.8, using the same [C driver](../benchmarks/history.c). Twelve grids receive 12,000 lines each and retain 10,000. The driver checks sampled rows across the ring. The resize timer covers 20 height changes between 32 and 31 rows in each grid after feeding the lines. RSS is the process high-water mark across the entire run.

| Case | 0.6 peak MiB | 0.8 peak MiB | 0.6 CPU ms | 0.8 CPU ms |
| --- | ---: | ---: | ---: | ---: |
| 24 characters at 48 columns | 40.78 | 27.14 | 17.15 | 15.68 |
| 80 characters at 120 columns | 90.42 | 66.72 | 26.46 | 25.05 |
| Resize at 160 columns | 61.03 | 45.83 | 130.15 | 27.05 |

```sh
make library
cc -O3 -std=c11 -Ibuild benchmarks/history.c build/libichor.a -o build/history
for mode in narrow medium resize; do build/history "$mode"; done
```

## Echo during sustained output

The view remembers a revision and cursor for up to 50 ms after input. A cursor movement or a change on that row may trigger one early draw per display interval. Unrelated output keeps the pending opportunity. The hint never changes grid contents or stores keystrokes. Other updates to the same row can also consume it.

On a 120 Hz display, one run each of `make presentation` and `make cadence` produced the following results. Presentation measures a synthetic insert through the local PTY to a presented drawable. Cadence updates the screen continuously. Both are direct view tests, separate from NEKYIA's holder and socket path.

| Case | 0.6 median / p95 ms | 0.8 median / p95 ms |
| --- | ---: | ---: |
| Quiet echo, 60 samples | 21.65 / 25.07 | 21.68 / 25.33 |
| Continuous updates, 36 keys | 31.63 / 32.20 | 31.16 / 31.44 |

Both sustained runs reached 120 frames per second, with zero frames during the idle sample. The changes are smaller than one refresh interval. This does not establish a perceptible latency improvement or meet the 16 ms goal. The dormancy test separately checks that an unrelated repaint does not consume the early draw.
