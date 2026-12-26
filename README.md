# ICHOR

**A terminal engine for people and AI agents, written in Blood.**

A person watches a build in a terminal. An agent wants the line that just changed. ICHOR gives both consumers a view of the same screen, even when no window is open.

The **0.3 developer build** includes a headless core, a C library, an interactive Metal terminal and a reusable macOS view. [NEKYIA Alpha 10](https://github.com/Neky777/nekyia-2.0/blob/main/docs/ichor.md) uses ICHOR to display local interactive sessions by default. Switch to SwiftTerm on the same live PTY. The host still handles keyboard input, terminal replies and session recovery.

[Design principles](docs/direction.md) · [Session protocol](docs/session.md) · [0.3 interaction and measurements](docs/interaction.md) · [0.2 Terminal Lab](docs/lab.md) · [0.1 baseline](docs/performance.md) · [Changelog](CHANGELOG.md)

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

This opens a new interactive `$SHELL` on its own PTY. Type `exit` to close it. Drag to select, double-click a path or triple-click a row. Scroll back while a build runs and press ⌘↓ to return to live output. Use ⌘C and ⌘V for copy and paste. Closing the window closes this PTY. See [controls and limits](docs/interaction.md).

`make lab` renders the archived [0.2 benchmark results](docs/lab.md) through the terminal and Metal to `build/lab.png`. Use `build/ichor-metal --png frame.png < replay.ansi` for your own 120 × 32 frame.

[![The ICHOR Metal renderer displaying the recorded M1 Pro measurements](docs/lab.png)](docs/lab.md)

## What works

- A streaming UTF-8 decoder and VT parser with bounded parameters. Partial sequences survive fragmented reads. Received control strings are discarded.
- A primary grid and an independent alternate screen for modes 47, 1047 and 1049. The grid supports cursor positioning, delayed wrap, scroll margins, insertion, deletion, erasure and a bounded history ring.
- Default, standard, bright, indexed and RGB colors. Cells retain style information separately from the text snapshot.
- Text, JSON snapshots, newline-delimited updates and a local request loop. Two readers can keep independent revisions.
- Physical row resize with cursor retention. Width changes clip or pad rows. History and the alternate buffer have separate lifetimes.

## Development

```sh
make check
make test
make bench
```

The tests and benchmark use Python 3.9+ with the standard library. The PTY test starts a disposable local shell with a fixed command. The benchmark checks the final frame after replaying five synthetic streams, including multilingual output and terminal UI redraws.

For embedding, `make library` builds `build/libichor.a` and `build/ichor.h`. See the [native example](tests/native.c) and [buffer contract](docs/lab.md#embedding). Run `make native-test` to check the C boundary. Use `make native-test` to check native clients, `make load` for the PTY harness and `make metal-check` on macOS for offscreen rendering. The [adapter setup](docs/lab.md#reproduction) covers `make compare-engines`.

Run `make compare` for a side-by-side comparison with vt100 0.18.1. This optional target uses Rust and Cargo for the reference adapter. It times both the in-memory core and a complete process replay. See [the original baseline](docs/performance.md).

| Code | Role |
| --- | --- |
| [parser.blood](parser.blood) | Streaming byte state machine |
| [packed.blood](packed.blood) | Compact cells and row-local styles |
| [grid.blood](grid.blood) · [resize.blood](resize.blood) | Cells, row editing, scrolling and physical resizing |
| [style.blood](style.blood) · [width.blood](width.blood) · [unicode.blood](unicode.blood) | SGR attributes, character widths and composed cells |
| [terminal.blood](terminal.blood) | Public terminal state and input |
| [output.blood](output.blood) · [session.blood](session.blood) | Screen snapshots, changes and local queries |
| [bridge.blood](bridge.blood) | C handles and incremental native snapshots |
| [macos](macos) | Core Text glyph atlas, Metal renderer and the local shell preview |
| [main.blood](main.blood) | Command-line entry point |

## Current limits

Tested on Apple Silicon macOS. The core cross-compiles to static libraries for Linux x86-64 and arm64. Native Linux linking, runtime checks and a graphical front end are pending.

ICHOR supports a VT subset. Width and cluster formation use heuristics with a 16-scalar limit per cell. The Metal atlas draws emoji in monochrome. Copy and resize work on physical rows. Logical reflow, complete Unicode segmentation, advanced keyboard and mouse protocols, terminal replies, image protocols and shell integration remain open. The core treats output as data.

The repository is private. No public license has been issued.
