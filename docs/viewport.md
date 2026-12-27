# ICHOR 0.12 · Editing and scrolling

A build log often scrolls under a fixed header and above an unsent prompt.
The parser now moves the row buffers between those margins and clears the
vacated strip. The two stationary lines keep their styles, clusters and
positions. Insert and delete move only the occupied part of a line. Deleting
two cells at the start of `abc京Z` on a six-column screen now leaves `c京Z`.

## Reader contract

The existing `ichor_snapshot` returns rows in screen order. The new
`ichor_viewport_snapshot` lets a renderer keep a ring of cells when either the
live screen or its view into history moves. See the [C test](../tests/viewport_ring.c)
for a complete reader with two independent views.

1. Follow [the embedding rules](lab.md#embedding). Keep one zero-initialized
   `ichor_IchorViewport` with each caller-owned cell buffer, bound to one
   terminal. Start over at zero whenever you replace the buffer or handle.
2. Request an offset in rows above the live bottom, up to `history_rows`.
   Provide space for at least `cols * rows` cells and `rows` dirty bytes.
   A zero return means the read failed. Check dimensions and history bounds
   before retrying. Use the matching generated header and archive.
3. On success, read logical row `y` from slot `(state.top + y) % view.rows`.
   The dirty mask remains in **logical** order. A zero byte means the
   **slot** still holds its previous cells. The slot may have moved on screen.
   Reposition cached tiles and apply cursor and selection in logical coordinates.
   Cluster tails are available through the existing cluster API.
4. A resize, reset, buffer switch or loss of overlap forces a new snapshot.
   The reader never acknowledges another reader's damage. If you discard a
   partially built frame, clear the reader state before the next submission.

Metal also checks up to two damaged rows when an application rewrites an
unchanged status. A changed cell, a marked cluster, a visible cursor move or
full-screen damage takes the normal rendering path.

## Measurements

One Apple M1 Pro, macOS arm64, Blood 0.0.23 release defaults. The baseline
is [0.11 at 7f94f50](https://github.com/Neky777/ichor/tree/7f94f507c08db53cfff1fe12e651144093bccc5b).
The [samples](../benchmarks/results/m1-pro-012.json) include all six standard
workloads. Feed times are medians of 15 alternating runs after one warmup,
100,000 updates per run on a 120 × 32 grid. Each edit update resets the
line and makes two shifts. The harness verifies the final screen, cursor,
modes exposed in the replay and history length.

| In-memory feed | 0.11 (ms) | 0.12 (ms) |
| --- | ---: | ---: |
| Scroll 30 rows between fixed margins | 278.45 | 23.19 |
| Same region with styles and mixed scripts | 337.91 | 33.08 |
| Delete, 24 occupied columns | 37.28 | 10.15 |
| Insert, 24 occupied columns | 40.32 | 11.59 |
| Delete, 110 occupied columns | 27.91 | 24.22 |
| Insert, 110 occupied columns | 30.71 | 26.43 |
| Mixed script stream | 22.26 | 21.42 |
| Synthetic agent | 32.00 | 30.02 |

The [offscreen Metal harness](../benchmarks/metal_grid.mm) measures CPU time
on the submitting thread after feeding a 120 × 36 grid. Each cell below is
the median of four run medians, 20 warmups and 300 samples per run. The
status cases include the decision to draw.

| CPU time per update | 0.11 (µs) | 0.12 (µs) |
| --- | ---: | ---: |
| Scroll live output | 42.16 | 14.56 |
| Scroll with a ten-row history offset | 50.77 | 13.98 |
| Full repaint | 40.56 | 38.08 |
| Identical two-line status | 14.62 | 1.96 |
| Changing two-line status | 14.62 | 15.62 |

The repeated status submitted zero of 300 frames after warmup. The changing
status submitted all 300 with an extra microsecond of CPU time here. GPU
execution for live scrolling stayed around 187 µs. Neither benchmark measures
keypress latency, presentation or the speed of a complete application.

## Reproduce

Start from this revision on a supported Mac with Blood 0.0.23 on PATH.
Use an empty scratch directory for the reference sources. Compile the same
Metal harness against each revision.

```sh
old=$(mktemp -d)
git archive 7f94f507c08db53cfff1fe12e651144093bccc5b | tar -x -C "$old"
cp benchmarks/metal_grid.mm "$old/benchmarks/metal_grid.mm"
make -C "$old" build/ichor-feed bench-metal
make check test native-test metal-check build/ichor-feed bench-metal
for suite in --regions --edits ""; do
  python3 scripts/bench.py build/ichor-feed --memory --lines 100000 --runs 15 \
    --baseline "base=$old/build/ichor-feed" $suite
done
for tree in "$old" . . "$old" "$old" . . "$old"; do
  "$tree/build/metal-grid-bench"
done
```

`native-test` checks history rollover, row identity, exact masks, edits
against an eager cell model and two readers at different offsets.
`metal-check` compares incremental frames to fresh renders pixel by pixel.
