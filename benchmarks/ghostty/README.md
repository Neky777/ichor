# Ghostty VT feed benchmark

This macOS adapter links the official [libghostty-vt 1.1.0](https://lib.ghostty.org/vt/installing.html)
C library from the release XCFramework. It runs headlessly with no PTY, renderer
or Ghostty app. Tested on macOS arm64.

## Build and check

From the repository root, use the macOS command line tools, curl, shasum,
unzip and Python 3. The first build downloads the archive into the ignored
`.work/ghostty/` directory. The script verifies the pinned [SHA-256](https://release.files.ghostty.org/libghostty-vt/1.1.0/SHA256SUMS)
on every build, extracts just the macOS slice, compiles the adapter with
Clang `-O3` and checks the linked library for ReleaseFast and SIMD.

```sh
benchmarks/ghostty/build.sh
ref=.work/ghostty/ichor-ghostty
"$ref" --version
make build/ichor-feed
python3 scripts/bench.py --memory --engine ghostty="$ref" --lines 2000 --runs 1
```

## Scope and history

With `--memory` or no arguments, the adapter preloads redirected stdin and
creates a fresh 120 × 32 terminal. It times only the loop feeding up to
16,384 bytes per call to `ghostty_terminal_vt_write` with a monotonic clock.
Stderr contains integer nanoseconds. Stdout contains a JSON frame queried
after timing, including zero-based cursor coordinates and one trimmed
plain-text selection per active row. The driver checks the five synthetic
workloads. It does not compare styles, scrollback contents or intermediate
frames.

Ghostty 1.1.0 evicts whole pages. At this width the scrolling workloads
evicted 396 rows at once. A native 1,200-line limit left only 1,177 rows
after 2,000 single-character lines ending in CRLF. To keep a logical window
of 1,200 real rows, the adapter disables the separate byte cap and sets the
native line limit to 1,595 (1,200 + 396 − 1). The JSON field
`ghostty_scrollback_rows` reports the raw retained count and `history_rows`
reports the smaller of that count and 1,200. No missing history is filled in.
This permits more physical storage than an exact 1,200-row ring. Recheck page
size for other geometry, styles, inputs or library versions.
