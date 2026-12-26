# ICHOR 0.5 · NEKYIA Alpha 18–21

## Display and input

An idle visible pane can submit a drawable directly following keyboard input. For bursts, a display link tracks the current screen and coalesces PTY updates before presenting. It pauses when the pane goes quiet. The renderer uses two drawables, bounds GPU work in flight and retries a temporary drawable miss up to three times. The host can switch to the compatibility renderer on a persistent failure. On attachment, the first drawable is submitted after layout even if another window covers the pane. This lets the host complete its renderer handoff without waiting for a display tick. Subsequently, covered panes continue to ingest bytes and redraw on return.

The measurements below use the same M1 Pro, 120 Hz display, macOS arm64 and Blood 0.0.23. The starting checkout was [0.4 at c7b2dec](https://github.com/Neky777/ichor/commit/c7b2dec746f8c829fde4e20ebd0212690c8da754). Both runs used the same probe sources. These are single samples, and display scheduling varies.

| Path | 0.4 | 0.5 |
| --- | ---: | ---: |
| Quiet echo, median / p95 | 21.93 / 25.42 ms | 21.24 / 24.91 ms |
| Echo during row updates, median / p95 | 48.84 / 49.04 ms | 31.26 / 40.67 ms |
| Presented frames per second under load | 120.0 | 119.6 |
| Frame interval p95 / longest | 8.33 / 8.34 ms | 8.33 / 16.67 ms |
| Updates delivered including warmup | 522 | 657 |
| Presentations in one idle second | 0 | 0 |

- On a visible Mac desktop run `make presentation` and then `make cadence` separately. Each opens a temporary nonactivating panel. They time a committed character from AppKit through a real kernel PTY echo to the drawable's Core Animation presentation timestamp. Physical key travel, input devices, NEKYIA transport, shell work and display scanout are excluded.
- [presentation.mm](../benchmarks/presentation.mm) takes 60 valid samples after warmup. It skipped three invalid timestamps on 0.4 and two on 0.5.
- [cadence.mm](../benchmarks/cadence.mm) requests 240 updates per second on the main queue. A busy queue can coalesce timer events. An 84 × 21 grid receives ANSI row changes below the keyboard echo. The probe counts presented frames in a 2.5-second window and checks the final update. Both runs recorded 36 timed echoes. The baseline missed two presentation timestamps and the updated build missed one. A dropped drawable leaves a key pending until a later frame contains its echo. The final run overlapped a desktop build. An earlier 0.5 run before the covered-window startup fix recorded 27.11 / 40.71 ms under load at 119.6 fps, illustrating run-to-run variation. A single run cannot establish a guaranteed refresh rate or a whole-app speedup.
- [Parser ownership](ownership.md) compares in-process work, resident memory and two-process delivery. Alpha 21 keeps the desktop byte stream and removes an intermediate packet array from its ICHOR path.

## Search the terminal

Press **⌘F** to search the current screen and its retained scrollback. **Return** or **⌘G** moves forward. **⇧Return** or **⇧⌘G** moves back. **Aa** toggles case matching. **Esc** returns keyboard focus and restores the reading position while that screen and position are still available. Switching buffers or resizing can invalidate that anchor.

Each pane tracks its own query and highlights independently of text selection. Search joins soft wraps, respects hard line boundaries and matches whole composed glyphs. Concealed text and cells with explicitly equal foreground and background break the match. Search runs in short batches on the owning thread. Its history index is discarded when the panel closes. The alternate screen only has the text retained by that buffer.

Additional combining marks include Cyrillic, Sinhala and Hebrew characters. U+1F260 through U+1F265 take two cells. Width remains a curated approximation. `make metal-check` includes the field editor, find index and keyboard and mouse fixtures.

## Headless readers

- `ichor_changes(handle, since, view, mask, rows)` returns the current revision and writes one byte per visible row. A nonzero byte marks a change. Pass at least as many bytes as there are rows. A zero return means failure. Read selected rows with `ichor_read_row` at `view.history_rows + y` on the same thread before further input or a resize. Verify each revision. The reader can reuse one row of cells. The existing `ichor_snapshot` interface is unchanged.
- `ichor_command_events(handle, after, out, len)` returns the latest sequence and writes the newest available `min(len, 32, latest - after)` marks in ascending order. If `after` exceeds the latest sequence, use zero as the starting cursor. Zero is also returned for no events or an invalid handle. A terminal reset preserves the sequence and retained events. A new handle starts a new sequence.
- Accepted OSC 133 A, B, C and paired D markers use the [existing mark encoding](alpha17.md). The exit status belongs to D only. An incomplete or invalid status produces a finished event without a code. These markers are untrusted hints from the PTY. Reads never consume events or initiate actions. [NEKYIA worker access](https://github.com/Neky777/nekyia-2.0/blob/main/docs/agents.md#read-a-range-and-command-events) documents cursors, clipping and lost events.
