# ICHOR 0.10 · Rendering and retained history

The macOS renderer grows a glyph atlas from 256 slots up to 4,096. The instance buffer uses 16 bytes per tile. Masks and color glyphs share one texture. The view checks visible changes before scheduling a draw for parser input. Selection, focus, layout, presentation and echo keep their own invalidation paths. Hidden panes can retire the surface and resume from the live grid.

## Reproduce the offscreen test

On an Apple silicon Mac with Metal and the [build prerequisites](../README.md), run `make bench-metal`. The [fixture](../benchmarks/metal_grid.mm) renders a 120 × 36 grid at 2× with Latin, Cyrillic and CJK text. Each workload warms up for 20 iterations and samples 300 frames. Every iteration waits for its GPU command to finish. For a renderer comparison, link the same headless library on both sides and compile the same fixture against each renderer. Keep competing builds off the machine.

The table shows thread CPU time in microseconds inside the render call, including encoding and submission. Each cell is the median of three per-run medians on one Apple M1 Pro. We alternated the order of the two builds. Both used the same 0.9 headless library to isolate the renderer change.

| Workload | 0.9 (`b04d449`) | 0.10 renderer |
| --- | ---: | ---: |
| Cursor motion | 18.00 | 14.50 |
| Progress update | 16.75 | 14.46 |
| Scrolling | 64.96 | 41.67 |
| Repainting | 63.75 | 40.75 |
| Reading history | 69.75 | 58.92 |

The Metal device reported **7,143,424 → 1,540,096 bytes** after subtracting its initial allocation and the render target. More distinct glyphs require a larger atlas. In a separate control-only workload the view submitted zero draws over 100 updates, down from 100. The terminal continued parsing input.

The timing excludes input delivery, presentation and the wait for GPU completion. One of the three 0.10 runs had a slower cursor median than any 0.9 run. These measurements describe this fixture on one machine. They cannot establish end-to-end latency, application RSS or battery life.

## Retained rows

The Blood core reuses repeated styles in small palettes. On entry to history it discards stale style and cluster records left behind by redraws. Empty archived rows can give their buffer back to the viewport. Plain and indexed text usually needs no extra work. A row with many distinct styles can take more CPU to compact. The C layout and the number of retained rows stay unchanged.

Run `make check test native-test metal-check` for archived cell and cluster checks, native reads, atlas growth, color output, redraw scheduling and view retirement.
