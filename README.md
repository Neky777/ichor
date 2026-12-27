<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="brand/aion/Mark.png">
    <img src="brand/aion/Icon.png" width="128" height="128" alt="Aion, the ICHOR emblem">
  </picture>
</p>

<h1 align="center">ICHOR</h1>

<p align="center"><strong>A terminal engine for people and AI agents, written in Blood.</strong></p>

<p align="center">
  <a href="#try-it">Quick start</a> ·
  <a href="docs/standalone.md">macOS app</a> ·
  <a href="docs/lab.md#embedding">C interface</a> ·
  <a href="docs/alpha50.md">Benchmarks</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

While you watch a build scroll by, an agent can ask which rows changed since its last read. Both see the same terminal state. The headless core can run without a window.

The **0.11 developer build** includes a headless core, a C library, a Metal renderer and a reusable macOS view. [NEKYIA Alpha 73](https://github.com/Neky777/nekyia-2.0/blob/main/docs/ichor.md) uses ICHOR for local, worker and Linux-backed panes. Its holders keep the terminal running when you detach. A pane can switch to SwiftTerm on the same live PTY.

**[ICHOR for macOS · Preview 5](docs/standalone.md)** opens a standalone terminal with native tabs, search and local shells. On Apple silicon with macOS 26 or later, run `make app` and then `open build/ICHOR.app`.

## Try it

Use [Blood 0.0.23](https://github.com/anomalyco/blood/releases/tag/v0.0.23) and Make. Keep the compiler together with its bundled standard library. Put the executable on your path or pass its path to Make as `BLOOD=/path/to/blood`. The build also recognizes a local `.work/toolchain/blood`. There are no third-party terminal libraries or runtime model dependencies.

```sh
make
make demo
```

Replay a progress line that overwrites itself.

```sh
printf 'ICHOR\r\nBuild   0%%\r\033[32mBuild 100%%\033[0m\r\nReady' | build/ichor --cols 24 --rows 3
```

```text
ICHOR
Build 100%
Ready
```

A session client can ask for just the rows changed after a revision. This example uses a fresh instance, where the first nonempty feed advances revision 1 to 2.

```sh
build/ichor --cols 24 --rows 3 --session <<'JSON'
{"op":"feed","text":"ICHOR\r\nBuild   0%"}
{"op":"frame"}
{"op":"feed","text":"\r\u001b[32mBuild 100%\u001b[0m"}
{"op":"frame","since":2}
JSON
```

The last frame contains just one replacement row.

```json
{"version":1,"base":2,"revision":3,"cols":24,"rows":3,"cursor_x":10,"cursor_y":1,"cursor_visible":true,"alternate":false,"history_rows":0,"lines":[{"y":1,"text":"Build 100%"}]}
```

## Run the graphical preview

On Apple silicon with macOS 26+ and the command line tools, run the following from the repository root.

```sh
make metal
build/ichor-metal --shell
```

This opens a new interactive `$SHELL` on its own PTY. Type `exit` to close it. Drag to select, double-click a path or triple-click a logical line. Scroll back while a build runs and press ⌘↓ to return to live output. Use ⌘C and ⌘V for copy and paste. Search retained text with ⌘F. Move between results with ⌘G and ⇧⌘G. Closing the window closes this PTY. See [controls and limits](docs/interaction.md).

`make lab` renders the archived [0.2 benchmark results](docs/lab.md) through the terminal and Metal to `build/lab.png`. Use `build/ichor-metal --png frame.png < replay.ansi` for your own 120 × 32 frame.

[![The ICHOR Metal renderer displaying the recorded M1 Pro measurements](docs/lab.png)](docs/lab.md)

## What works

- A streaming UTF-8 decoder and VT parser with bounded parameters. Partial sequences survive fragmented reads. Unsupported control strings are discarded. An independent 32-event window preserves explicit OSC 133 command and exit hints.
- A primary grid and an independent alternate screen for modes 47, 1047 and 1049. The grid supports cursor positioning, delayed wrap, scroll margins, insertion, deletion, erasure and a bounded history ring.
- Default, standard, bright, indexed and RGB colors. Cells retain style information separately from the text snapshot.
- Text, JSON snapshots, newline-delimited updates and a local request loop. Readers keep independent revisions. The C interface can request a row mask before fetching just the changed rows of interest.
- Logical reflow for the primary grid and history. The alternate screen retains physical coordinates. Copy joins continuations across soft wraps.
- Custom tab stops, cursor save and restore, soft reset and mode queries. An unknown mode returns status 0. The parser keeps the same state across fragmented reads.
- The macOS view routes ⌘A, ⌘C and ⌘V to the focused terminal on Latin and Cyrillic layouts. A host can offer these shortcuts through `handleEditingKey:` and handle attachment paste itself.

Character tables in [width.blood](width.blood) and [unicode.blood](unicode.blood) derive from the [Unicode 17.0 character database](https://www.unicode.org/Public/17.0.0/ucd/) and its emoji properties. See the [Unicode data notice](LICENSE-UNICODE).

## Development

```sh
make check
make test
make bench
```

The tests and benchmark use Python 3.9+ with the standard library. The PTY test starts a disposable local shell with a fixed command. The benchmark checks the final frame after replaying five synthetic streams, including multilingual output and terminal UI redraws.

For embedding, `make library` builds `build/libichor.a` and `build/ichor.h`. See the [native example](tests/native.c) and [buffer contract](docs/lab.md#embedding). Run `make native-test` to check the C boundary. Use `make load` for the PTY harness and `make metal-check` on macOS for offscreen rendering. Run `make presentation` on a visible Mac desktop to time text insertion through PTY echo to Metal presentation. The [adapter setup](docs/lab.md#reproduction) covers `make compare-engines`.

Run `make compare` for a side-by-side comparison with vt100 0.18.1. This optional target uses Rust and Cargo for the reference adapter. It times both the in-memory core and a complete process replay. See [the original baseline](docs/performance.md).

| Code | Role |
| --- | --- |
| [parser.blood](parser.blood) | Streaming byte state machine |
| [packed.blood](packed.blood) | Compact cells and row-local styles |
| [grid.blood](grid.blood) · [resize.blood](resize.blood) | Cells, row editing, scrolling and resizing |
| [style.blood](style.blood) · [width.blood](width.blood) · [unicode.blood](unicode.blood) | SGR attributes, character widths and composed cells |
| [terminal.blood](terminal.blood) | Public terminal state and input |
| [output.blood](output.blood) · [session.blood](session.blood) | Screen snapshots, changes and local queries |
| [bridge.blood](bridge.blood) | C handles and incremental native snapshots |
| [macos](macos) | Core Text glyph atlas, Metal renderer and the local shell preview |
| [main.blood](main.blood) | Command-line entry point |

## Design and measurements

- [Design principles](docs/direction.md) · [Parser ownership](docs/ownership.md) · [Session protocol](docs/session.md) · [Aion artwork](brand/aion/README.md)
- [0.11 Keyboard echo and scrolling](docs/standalone.md#keyboard-echo-and-scrolling) · [0.10 Rendering and history](docs/alpha50.md) · [0.8 Agent replay, echo and resizing](docs/alpha35.md) · [0.6 Memory, input and color](docs/alpha25.md) · [0.5 Display, search and worker reads](docs/alpha21.md)
- [0.4 Interaction](docs/alpha17.md) · [0.3 Interaction](docs/interaction.md) · [0.2 Terminal Lab](docs/lab.md) · [0.1 Baseline](docs/performance.md)

## Current limits

Tested on Apple Silicon macOS. The core cross-compiles to static libraries for Linux x86-64 and arm64. NEKYIA links both Linux targets. The x86-64 holder has been exercised on Linux with a disposable worker under a real PTY. ARM64 runtime verification and a Linux graphical front end remain open.

ICHOR supports a VT subset. Width and cluster formation use heuristics with a 16-scalar limit per cell. Metal draws supported color emoji through the system font. Complete Unicode segmentation, full kitty keyboard event reporting and inline image protocols remain open. Shell command hints depend on the program emitting OSC 133. The core treats output as data.

The repository is private. No public license has been issued.
