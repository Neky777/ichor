# ICHOR

**A terminal engine for people and AI agents, written in Blood.**

A person watches a build in a terminal. An agent wants the line that just changed. ICHOR gives both consumers a view of the same screen, even when no window is open.

The 0.2 developer build includes a headless core, a C library, a replay tool and a standalone Metal preview for macOS. NEKYIA still uses its current terminal stack. The preview starts a separate local session.

[Design principles](docs/direction.md) · [Session protocol](docs/session.md) · [Terminal Lab](docs/lab.md) · [0.1 baseline](docs/performance.md) · [Changelog](CHANGELOG.md)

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

On Apple Silicon with the macOS command line tools, run the following from the repository root.

```sh
make metal
build/ichor-metal --shell
```

This opens a new interactive `$SHELL` on its own PTY. Type `exit` to close it. Basic typing, arrows, colors and window resizing work. Use a disposable session while testing. Closing the window closes the PTY.

`make lab` renders the recorded [benchmark results](docs/lab.md) through the terminal and Metal to `build/lab.png`. Use `build/ichor-metal --png frame.png < replay.ansi` for your own 120 × 32 frame.

[![The ICHOR Metal renderer displaying the recorded M1 Pro measurements](docs/lab.png)](docs/lab.md)

## What works

- A streaming UTF-8 decoder and VT parser with bounded parameters. Partial sequences survive fragmented reads. Received control strings are discarded.
- A primary grid and an independent alternate screen for mode 1049. The grid supports cursor positioning, delayed wrap, scroll margins, insertion, deletion, erasure and a bounded history ring.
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

For embedding, `make library` builds `build/libichor.a` and `build/ichor.h`. See the [native example](tests/native.c) and [buffer contract](docs/lab.md#embedding). Run `make native-test` to check the C boundary. Use `make load` for the PTY harness and `make metal-check` on macOS for offscreen rendering. The [adapter setup](docs/lab.md#reproduction) covers `make compare-engines`.

Run `make compare` for a side-by-side comparison with vt100 0.18.1. This optional target uses Rust and Cargo for the reference adapter. It times both the in-memory core and a complete process replay. See [the original baseline](docs/performance.md).

| Code | Role |
| --- | --- |
| [parser.blood](parser.blood) | Streaming byte state machine |
| [packed.blood](packed.blood) | Compact cells and row-local styles |
| [grid.blood](grid.blood) · [resize.blood](resize.blood) | Cells, row editing, scrolling and physical resizing |
| [style.blood](style.blood) · [width.blood](width.blood) | SGR attributes, scalar widths and UTF-8 output |
| [terminal.blood](terminal.blood) | Public terminal state and input |
| [output.blood](output.blood) · [session.blood](session.blood) | Screen snapshots, changes and local queries |
| [bridge.blood](bridge.blood) | C handles and incremental native snapshots |
| [macos](macos) | Core Text glyph atlas, Metal renderer and the local shell preview |
| [main.blood](main.blood) | Command-line entry point |

## Current limits

Tested on Apple Silicon macOS. The core cross-compiles to static libraries for Linux x86-64 and arm64. Native Linux linking, runtime checks and a graphical front end are pending.

This is a VT subset. Full grapheme clusters, arbitrary combining sequences, logical-line reflow, advanced keyboard and mouse protocols, terminal replies, image protocols and shell integration remain open. The preview lacks selection, clipboard commands, IME composition and scrollback navigation. Character width is heuristic. A cell retains one combining mark. The engine does not launch agents or interpret the meaning of their output.

The repository is private. No public license has been issued.
