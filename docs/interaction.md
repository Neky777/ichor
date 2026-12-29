# ICHOR 0.3 · Terminal interaction

This page records the Alpha 13 baseline. See [0.4 changes and measurements](alpha17.md) for current behavior.

The standalone shell and the NEKYIA integration share `IchorView`. The shell owns its PTY. In NEKYIA Alpha 13 the host owns the PTY, window, input responder and geometry. The selected engine handles terminal interpretation, input encoding and replies.

## Embedding the view

Use `configureFont:cellSize:` to match the host grid in points. The Metal atlas follows the backing scale. Any partial cell at the edge stays in the margin. The optional `projectColor` block maps SGR values to RGB for display only. Its third argument is true for backgrounds eligible for adjustment. The renderer asks for the default background once per frame with `projectColor(0, 0, YES)`. It uses the result for the clear pass and for cells with no explicit background. Repeated runs share the projection. Equal foreground and background pairs stay hidden.

If a host owns the first responder, set `inputTarget` and forward keyboard, composition, mouse and wheel events to the view. Write `sendInput` bytes to the PTY exactly once. For an embedded view, the host owns horizontal gestures and unclaimed Command shortcuts. ICHOR consumes vertical scrolling locally or sends a mouse report. It must never return a forwarded event to the same responder chain. Forward focus changes with `updateFocus`. The view also observes window activation. `firstFrame` fires once after a successful Metal completion. Font masks use system smoothing at the current backing scale. The active cursor fills its cell and the inactive cursor has an outline.

### Terminal protocols

- `ichor_input_modes` reports mouse tracking 1000, 1002, 1003, SGR 1006 and focus 1004 in bits 0–4. Bits 8–12 hold the current Kitty keyboard flags. Bit 13 records origin mode. The keyboard stack tracks up to 16 levels per screen. The macOS encoder implements disambiguation, xterm modifiers, function keys and legacy control bytes. Full Kitty key release and alternate-key reporting remain open.
- `ichor_drain_replies` consumes pending device attributes, status, cursor position, grid size, keyboard and color replies. The queue is 4 KiB. A reply that cannot fit is omitted whole. OSC 10 and 11 report fixed white and black defaults. `ichor_drain_title` returns up to 1 KiB of sanitized UTF-8 from OSC 0 and 2. OSC 52 is ignored.
- `ichor_link` resolves OSC 8 by physical row and column. The last 256 targets are retained with a 2 KiB limit per payload. Eviction invalidates old labels. The host checks the target on click. Holding Option bypasses mouse reporting for selection.
- `ichor_active_view` and `ichor_primary_view` expose cursor and geometry. While an alternate screen is active, `ichor_read_primary_row` and `ichor_primary_cluster` read the saved primary screen. The macOS `checkpoint` reconstructs up to 1,200 history rows, both screens, cell attributes and common input modes on a switch. It excludes raw escape streams, hyperlinks, pending partial sequences, selection, scroll position and keyboard stack history.
- `liveRows` and `footerRows` read the current grid independently of the user's scroll position. Agent status checks need only the cursor neighborhood and the bottom five rows.

## Standalone shell

Run `make metal` and `build/ichor-metal --shell` on Apple silicon with macOS 26+. This starts an interactive instance of `$SHELL`. Use a disposable session. Press ⌘W to close the window and its PTY.

| Action | Control |
| --- | --- |
| Select text, a word or path, a physical row | Drag, double-click, triple-click |
| Extend a selection | Shift-click or drag above or below the view |
| Copy, paste, select all retained rows | ⌘C, ⌘V, ⌘A |
| Navigate history | Wheel, trackpad, Shift-Page Up or Shift-Page Down |
| Jump to the oldest retained line or follow output | ⌘↑ or ⌘↓ |

Each reader keeps its own position while output arrives. If the ring overwrites the selected line, the selection expires. Resizing or switching screens clears it. Copy preserves the stored text of a wide cell even if the selection starts on its trailing half. Physical rows are separated by newlines, including soft wraps.

The macOS view removes C0 and C1 controls except tab and line endings from pasted text, normalizes line endings and honors bracketed paste (DEC private mode 2004). Outside that mode it asks before a multiline paste. Input methods display preedit text locally and send committed characters. Cursor keys honor application mode. Hosts can handle file or image attachments before calling the text paste method.

A shell read callback yields after 8 reads of up to 16 KiB each or after a read crosses its 1 ms budget. A nonblocking input queue keeps accepted bytes in order across short writes and caps the backlog at 4 MiB. The view schedules draws on demand. It allocates the glyph atlas on first use and limits interactive submission to two outstanding frames. As the GPU catches up, the next draw takes the newest grid state. Every byte still passes through the parser.

## Text for native clients and agents

The common packed cell stays at four bytes. A row carries extra scalars only where needed. Common combining marks, skin tones, pairs of regional indicators, variation selectors, keycaps and joined emoji can share a cell. The limit is 16 Unicode scalars per cluster. Width and segmentation are heuristic. The current Metal glyph masks are monochrome. Physical resize clips or pads rows.

- `make library` emits `build/ichor.h` and `build/libichor.a`. `make metal-library` adds the AppKit archive and Swift module map.
- The 0.2 cell and snapshot layouts remain unchanged. `ichor_status` exposes the history count, cumulative archive counter, screen generation and input modes. Re-anchor on resize or screen generation changes.
- `ichor_read_row` and `ichor_cluster` use a physical ordinal starting at the oldest retained row. Add the current history count to a visible row index. Read on the owning thread without an intervening feed or resize. Supply one cell per column for rows and 16 scalar slots for clusters.
- The [session protocol](session.md) uses visible coordinates for `cluster`. A client can read one composed cell or ask for just the rows that changed since its own revision.

## Historical 0.3 measurements

Apple M1 Pro, 16 GiB, macOS arm64, Blood 0.0.23 release, 2026-12-27. The three experiments measure different parts of the terminal.

### Installed CLI applications

The [offline driver](../scripts/agent_replay.py) launches each installed executable in a fresh macOS sandbox, temporary home, clean environment and disposable PTY. It blocks external connections. OpenCode uses a loopback server. It resizes 120 × 32 → 112 × 30 → 120 × 32, types a fixed probe without Return and terminates the disposable process group. It saves [aggregate results](../benchmarks/results/m1-pro-03-agents.json) only.

| CLI | Screen reached | Probe visible | Revision-based views matching full frames |
| --- | --- | --- | ---: |
| Codex | Offline sign-in | No | 4/4 |
| OpenCode `--standalone` | Composer | Yes | 4/4 |
| Claude Code `--bare` | Theme onboarding | No | 4/4 |

During resize replay, the client rebuilt rows from deltas and full refreshes at each phase. A separate fixed-size replay compared final text, dimensions, cursor, active buffer and history count against fragmented pipe writes, session feeds, the in-memory adapter and vt100 0.18.1. All three matched. This comparison excludes cell attributes, pixels, authenticated sessions, long coding tasks and model latency.

### Foreground input under load

The [paced run](../benchmarks/results/m1-pro-03-paced.json) uses the **same ICHOR library and executable in both arms**. The variable is the PTY harness. All 100 PTYs start with a 120 × 32 grid and 1,200 history rows. One receives keys. Each of the other 99 is offered 640 bytes per 8 ms of elapsed time. Unsent work is carried as a byte count. Both arms consumed a median 7.92 MB/s.

The original producer echoes the foreground key and issues background writes on one thread with a 1 ms poll. The revised harness separates the blocking echo from the background producer, sleeps to the next burst and checks for a pending response between background reads. The reader waits for a key deadline or a ready descriptor. There are no priority overrides.

| Input write to verified grid cell | Original scheduling | Separate echo |
| --- | ---: | ---: |
| p50 | 0.182 ms | 0.199 ms |
| p95 | 2.185 ms | 2.005 ms |
| p99 | 17.922 ms | 7.007 ms |
| Worst single key | 27.155 ms | 23.709 ms |
| Peak RSS after prefill | 93.75 MiB | 93.75 MiB |

Values are medians of five per-run statistics except the absolute maximum. Order alternates each round. Every run verifies 160 keys against the expected cell and dirty row, 1,600 keys altogether. Timing starts at the master write and ends after the echo has passed through the PTY, parser and incremental snapshot. It excludes event delivery before the write, Metal and display scanout.

The median key became 0.017 ms slower. The median per-run p99 fell by 61%. There is substantial variation. Per-run p99 ranged from 5.870 to 24.274 ms for the original schedule and 4.066 to 15.210 ms for separate echo. In the latter arm the longest pre-echo interval was 20.195 ms. The longest measured feed and snapshot intervals were 0.315 and 0.478 ms. Stage maxima can occur on different keys and include descheduling. These data describe a scheduling experiment. They cannot establish an end-to-end speedup in NEKYIA.

Two earlier exploratory series explain why the paced run matters.

- [Background producer with short sleeps](../benchmarks/results/m1-pro-03-polling.json) measured 10.66 and 10.25 MB/s. The worst key rose from 26.191 to 30.761 ms despite improved median p95.
- [Background producer sleeping to a deadline](../benchmarks/results/m1-pro-03-latency.json) measured 10.21 and 9.38 MB/s in burst mode. The lower load in the second arm made direct comparison difficult. Use `--paced` for the controlled comparison.

### In-memory replay

[Three timed runs](../benchmarks/results/m1-pro-03-feed.json) per case, median milliseconds for 100,000 synthetic updates. The [0.2 method and adapter limitations](lab.md#headless-replay) apply. Each replay checks its final text and metadata. The scope excludes PTY, drawing and process launch.

| Workload | ICHOR 0.3 | ICHOR 0.2 | libghostty-vt 1.1.0 |
| --- | ---: | ---: | ---: |
| Colored ASCII scroll | 7.23 | 7.51 | 10.85 |
| Russian output | 14.46 | 15.04 | 25.75 |
| Mixed Unicode | 20.17 | 21.09 | 28.76 |
| Progress overwrite | 8.31 | 8.94 | 18.89 |
| Terminal UI redraw | 30.08 | 30.38 | 38.25 |

Small differences between ICHOR builds may reflect run-to-run noise. The adapters implement different feature sets. These streams cover a common subset.

## Reproduce

```sh
make check test native-test metal-check build/ichor-feed
python3 benchmarks/latency.py --paced --sessions 100 --trials 5 --save build/latency.json
python3 scripts/bench.py --memory --runs 3 --save build/feed.json
```

For the engine comparison, add `--baseline v0.2=/path/to/0.2/ichor-feed --engine ghostty=/path/to/ichor-ghostty` to the last command. Build the older adapter from [20aaf7c](https://github.com/Neky777/ichor/tree/20aaf7c70e30c69574c030a339f212689b07286f) in a separate checkout. See the [adapter instructions](lab.md#reproduction).

The following optional check starts actual CLI applications. It requires trusted executables on PATH and macOS `sandbox-exec`. To run just one, append `--only codex`, `--only opencode` or `--only claude`. The Cargo step enables the independent reference.

```sh
cargo build --release --locked --target-dir benchmarks/vt100/target --manifest-path benchmarks/vt100/Cargo.toml
python3 scripts/agent_replay.py --json --save build/agents.json
```
