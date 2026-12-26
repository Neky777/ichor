# Changelog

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
