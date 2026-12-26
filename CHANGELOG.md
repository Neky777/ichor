# Changelog

## Unreleased · Replay performance

- Pinned Blood 0.0.23 and measured the previous sources on both 0.0.19 and 0.0.23.
- Batched one-column UTF-8 text alongside ASCII, preserving split sequences, delayed wrap and combining marks.
- Reused cleared lines with a uniform blank suffix that retains the erase background.
- Added [five checked workloads](docs/performance.md), separate core and process timings, and an optional locked vt100 reference. The earlier pipe-fed timing includes Python writes and uses a different measurement method.

## 0.1.0-dev · Initial headless prototype

- Added the original Blood terminal parser, styled primary and alternate screens, bounded scrollback and physical resize.
- Added raw replay, a JSON screen view and a persistent query interface with per-reader row updates.
- Added a disposable PTY capture, a live client check and a repeatable synthetic replay benchmark.
