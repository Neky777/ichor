# Changelog

## Unreleased

- Use the host’s projected default background across the Metal grid, including empty cells and margins. Explicit SGR colors still take precedence.

## 0.13.0 · 2026-12-28

- Build with Blood 0.0.25. Transfer row ownership during resize and reuse contiguous rows when only the height changes.
- Handle short numeric CSI commands and CRLF pairs directly. Check chunk boundaries, cursor restoration, UTF-8 and hidden history.
- Keep the C header unchanged. Add [replay samples and a resize comparison](docs/engine-013.md). Standalone builds use preview number 7.

## 0.12.0-preview.6 · Standalone macOS app · 2026-12-28

- Package ICHOR for Apple silicon and macOS 26 or later in a drag-to-install DMG. The preview uses an ad hoc signature and has no Apple notarization.
- Add `make dmg`, check the compressed image after mounting it, and produce a SHA-256 checksum. GitHub Actions saves both files for review on preview tags.

- Show a six-workload replay comparison with raw samples, adapter limitations and a reproducible [agent output chart](docs/replay.md).
- Document a first session with a reproducible Metal capture and a one-row update.
- Add the Apache 2.0 license for source code, with separate terms for Aion.
- Include license and attribution files in local macOS app builds before signing.

## 0.12.0-dev · macOS Preview 6

- Recycle displaced rows when logs scroll between fixed margins. Shift only occupied cells on short insertions and deletions. Fix a deletion that dropped a character after a wide glyph.
- Borrow each row's cell buffer once when writing text. Leave incomplete UTF-8 and control bytes for the streaming parser.
- Add a [reader-owned viewport ring](docs/viewport.md) to the C API. Existing snapshots retain their contiguous layout. Metal reuses tiles across live and history scrolling, including after history fills.
- Skip redundant one- and two-line status repaints when all visible cells still match. Preserve full checks for complex clusters. A failed submission forces a fresh snapshot.
- Check independent readers, row edits against an eager model and incremental Metal frames against full redraws. Add opt-in regional scroll and line editing workloads.

## 0.11.0-dev · NEKYIA Alpha 73 · macOS Preview 5

- Give PTY echoes a short low-latency presentation window. Keep ordinary output and scrolling on the display clock. See [behavior and tradeoffs](docs/standalone.md#keyboard-echo-and-scrolling).
- Provide one-shot timings for drawable acquisition, submission, GPU completion and presentation in the macOS view.
- Use the actual grid height for trackpad motion, retain fractional reversals and isolate terminal mouse reporting from local history. Preserve retained history and selections across height-only resizes.
- Keep the Blood terminal implementation, C ABI and PTY protocol unchanged.

## macOS Preview 4 · ICHOR 0.10 · Aion

- Use the original Aion icon set in the standalone Mac app. The bundle preserves all ten icon representations supplied by the designer.
- Add [Aion artwork](brand/aion/README.md) and light and dark theme variants to the repository. The terminal core and NEKYIA integration are unchanged.

## 0.10.0-dev · NEKYIA Alpha 50 · macOS Preview 3

- Grow the Metal glyph atlas on demand, keep smaller tile buffers and reuse common glyphs. Skip redundant frames for changes that leave the visible terminal untouched.
- Compact archived styles and Unicode cluster tails after redraws. Reuse colors in small palettes and return empty row storage to the viewport.
- Add an offscreen [renderer benchmark](docs/alpha50.md) and tests for redraw scheduling, atlas growth and retained row contents. Keep the existing native interface and PTY protocol.

## 0.9.0-dev · NEKYIA Alpha 45 · macOS Preview 2

- Support custom tab stops, forward and backward tabulation, cursor mode 1048, mode queries, DECID and soft reset. Constrain scrolling regions to the grid.
- Use Unicode 17 combining marks and emoji properties. Keep skin tones with eligible bases and preserve text or emoji width when resizing narrow panes. The per-cell limit remains 16 scalars.
- Handle copy, paste and select all on Cyrillic and Latin keyboard layouts in the focused macOS view. Preserve host attachment handling. Ignore pastes that contain only discarded control characters.
- Verify split UTF-8, reflow, terminal replies, keyboard encoding, selection and Metal drawing with `make check test native-test metal-check`. The C interface and local session protocol are unchanged.

## Standalone macOS Preview 1 · ICHOR 0.8

- Build [ICHOR.app](docs/standalone.md) with `make app`. Open independent shells in native tabs and windows, choose a folder, find text and adjust text size. The app has English and Russian menus.
- Check for foreground commands across tabs before quitting. Cancel keeps the shells running. A nonzero shell exit leaves its last screen available to copy.
- Exercise isolated PTYs and the AppKit window lifecycle with `make app-check`. The embedded engine and NEKYIA integration are unchanged.

## 0.8.0-dev · NEKYIA Alpha 26–35

- During continuous output, let a cursor change or a change on the input row submit an early frame. Display only events received from the PTY. Keep display synchronization enabled.
- Store compact scrollback for more narrow and medium-width log lines. Move retained cells when only the height changes. The C ABI is unchanged.
- Add a deterministic agent-style replay and history benchmarks for narrow panes and resizing. The [measurement notes](docs/alpha35.md) include the timing boundaries, raw samples and a direct comparison with 0.6.

## 0.6.0-dev · NEKYIA Alpha 22–25

- Release Metal resources for panes hidden or covered for two seconds while preserving the parser and search. Recreate the display from the current grid when it becomes visible.
- Compact short rows in scrollback and transfer their full storage to the next writable row. See [memory measurements and limits](docs/alpha25.md).
- Draw supported emoji in color and extend variation-selector handling, combining marks and disambiguated function and keypad keys.
- Add synthetic agent CLI fixtures, a local CLI and Vim smoke script, and Metal checks for color, release and recovery. The C ABI and the explicit OSC 133 event window remain compatible.

## 0.5.0-dev · NEKYIA Alpha 18–21

- Pace active panes on the current display, coalesce bursts into a two-drawable queue and retry transient drawable misses. Keep the direct typing path when idle. Complete the first frame even when the host window starts covered.
- Add [mixed-load measurements](docs/alpha21.md) and [parser ownership experiments](docs/ownership.md).
- Search the live grid and history in native macOS panes. Navigate between highlighted occurrences, respect soft wraps and return to the previous reading position on Escape. Extend combining and wide character coverage.
- Expose a revision-based row mask through `ichor_changes` and a non-consuming 32-entry OSC 133 history through `ichor_command_events`. Keep existing snapshot and command mark ABIs.

## 0.4.0-dev · NEKYIA Alpha 14–17

- Reflow primary text and history on width changes. Keep explicit line breaks and alternate-screen coordinates. Select, copy and resolve links across wrapped rows.
- Preserve clusters, wide characters, written extents, cursor state and modes in the handoff. Expand Ctrl and modifier handling.
- Reuse clean glyph rows in Metal and prioritize the first echo on a visible idle pane. Add a [presentation probe and measured workloads](docs/alpha17.md).
- Expose bounded command hints and resume queries through the C ABI. Build headless libraries for Linux x86-64 and ARM64 with Blood 0.0.23.

## NEKYIA Alpha 13.1

- Fixed an AppKit stack overflow when horizontal or diagonal trackpad scrolling reached an embedded terminal. Kept standalone event forwarding intact.
- Prevented the same loop for unclaimed Command shortcuts. Added a forwarding host test that detects a second delivery before the stack can overflow.

## NEKYIA Alpha 11–13

- Use system font smoothing, a distinct inactive cursor and a monochrome selection. Reset fractional scrolling when direction changes.
- Handle xterm keys, Kitty disambiguation, input methods, bracketed paste, mouse and focus reports in the embedded view. Parse terminal queries and bounded OSC 0, 2 and 8 metadata in Blood.
- Read both screens on demand and hand off resolved cells and common modes on a renderer switch. Preserve the established packed-cell layout and C snapshot ABI.

## NEKYIA Alpha 10 · macOS integration

- Added host font metrics, color projection, pointer routing and first-frame confirmation for NEKYIA Alpha 10. The standalone shell retains its own input handling and palette.
- Kept glyphs aligned to whole device pixels in embedded panes and stopped scheduling draws under hidden ancestors.

## 0.3.0-dev · 2026-12-27

- Added a reusable AppKit and Metal view with scroll anchoring, selection, copy, bracketed paste, cursor modes and IME composition. The standalone terminal bounds PTY work per turn and caps pending input at 4 MiB.
- Preserved common emoji sequences and multiple combining marks through history, resize, copy and replay. Added a `cluster` query and native status, row and cluster accessors alongside the existing snapshots.
- Added an opt-in NEKYIA mirror and an isolated renderer-switching lab in the companion repository. SwiftTerm still owns input there.
- Published [isolated agent CLI replays, PTY latency and feed timings](docs/interaction.md), including outliers and the scope of each comparison.

## 0.2.0-dev · 2026-12-27

- Packed common cells into four bytes with bounded per-row storage for extra colors, styles and combining marks. Accelerated ASCII, multilingual output and control sequences.
- Added a native static library, generation-checked handles and incremental cell snapshots for independent clients.
- Added a standalone macOS Metal preview, a local shell, PNG capture and an offscreen pixel check. The core also cross-compiles to Linux x86-64 and arm64 archives.
- Recorded [Terminal Lab measurements](docs/lab.md) for headless replay against four adapters, aggregate memory, PTY echo latency under load and offscreen frame delivery.

## 0.1.0-dev · Replay performance

- Pinned Blood 0.0.23 and measured the previous sources on both 0.0.19 and 0.0.23.
- Batched one-column UTF-8 text alongside ASCII, preserving split sequences, delayed wrap and combining marks.
- Reused cleared lines with a uniform blank suffix that retains the erase background.
- Added [five checked workloads](docs/performance.md), separate core and process timings, and an optional locked vt100 reference. The earlier pipe-fed timing includes Python writes and uses a different measurement method.

## 0.1.0-dev · Initial headless prototype

- Added the original Blood terminal parser, styled primary and alternate screens, bounded scrollback and physical resize.
- Added raw replay, a JSON screen view and a persistent query interface with per-reader row updates.
- Added a disposable PTY capture, a live client check and a repeatable synthetic replay benchmark.
