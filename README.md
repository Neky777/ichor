# ICHOR

**A terminal engine for people and AI agents, written in Blood.**

A person watches a build in a terminal. An agent wants the line that just changed. ICHOR gives both consumers a view of the same screen, even when no window is open.

This private developer prototype implements a headless core and a small replay executable. Its first intended client is NEKYIA. The standalone graphical terminal and NEKYIA integration are future work.

[Design principles](docs/direction.md) · [Session protocol](docs/session.md) · [Performance](docs/performance.md) · [Changelog](CHANGELOG.md)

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

Run `make compare` for a side-by-side comparison with vt100 0.18.1. This optional target uses Rust and Cargo for the reference adapter. It times both the in-memory core and a complete process replay. See [measurements and reproduction steps](docs/performance.md).

| Code | Role |
| --- | --- |
| [parser.blood](parser.blood) | Streaming byte state machine |
| [grid.blood](grid.blood) · [resize.blood](resize.blood) | Cells, row editing, scrolling and physical resizing |
| [style.blood](style.blood) · [width.blood](width.blood) | SGR attributes, scalar widths and UTF-8 output |
| [terminal.blood](terminal.blood) | Public terminal state and input |
| [output.blood](output.blood) · [session.blood](session.blood) | Screen snapshots, changes and local queries |
| [main.blood](main.blood) | Command-line entry point |

## Current limits

The first build was exercised on Apple Silicon macOS. Linux x86-64 and arm64 are targets. Both have passed compiler IR generation only. Native build and runtime checks are outstanding on Linux.

This is a VT subset. Full grapheme clusters, arbitrary combining sequences, logical-line reflow, keyboard and mouse protocols, terminal replies, image protocols, shell integration and GPU rendering remain open. Character width is heuristic. A cell retains one combining mark. The engine does not launch agents or interpret the meaning of their output.

The repository is private. No public license has been issued.
