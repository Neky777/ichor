# ICHOR 0.4 · NEKYIA Alpha 17

Two consumers use the core. A visible pane can draw and answer device queries. A holder keeps the screen current when the pane is closed, produces a recovery image on attachment and answers explicit requests for agent-readable rows. Only the attached renderer sends replies. [NEKYIA integration](https://github.com/Neky777/nekyia-2.0/blob/main/docs/ichor.md) covers the host protocol.

## Lines and keyboard input

Changing width reflows the primary screen and retained history at soft wraps. Explicit newlines remain boundaries. The alternate screen keeps physical coordinates for full-screen programs. History is bounded, so text that falls out of the ring during a resize cannot be recovered. A one-column grid retains a wide scalar for subsequent expansion. Cluster formation still uses heuristics and a 16-scalar limit.

Drag to select. Double-click a path or triple-click a logical line. Copy joins soft wraps, preserves hard breaks and skips a gap left by a wide character. URL lookup examines adjacent continuations in a bounded range. Keyboard tests cover Ctrl punctuation, shifted digits, xterm modifiers and the supported kitty disambiguation mode. See [input tests](../tests/key_encoding.mm).

The C ABI adds row boundary and resume queries. Use `ichor_wrap_columns` to distinguish a hard break (zero) from a continued row (one plus the written extent). `ichor_resume_columns` distinguishes unused space from explicitly written rows. `ichor_resume_state` exposes cursor, style and mode information for screen reconstruction. Match each query to its screen and revision. Discard stale rows after resize or a buffer switch.

`ichor_command_mark` returns the latest OSC 133 phase in the low byte (0 unknown, 1 prompt, 2 editing, 3 running, 4 finished). The upper bits contain the last exit code plus one, or zero if unavailable. A decimal status from 0 to 255 is accepted only after C followed by D. A new C clears the previous status. PTY programs can emit arbitrary markers. Never use them to authorize actions or infer worker lifetime.

## Measurements

These are local measurements on an Apple M1 Pro, macOS arm64, Blood 0.0.23. Each section measures a different path. The results do not establish an end-to-end ranking of terminal apps.

### Committed text to a presented Metal drawable

Run `make presentation` from a visible macOS desktop. A temporary nonactivating panel sends one character at a time through AppKit text insertion and a disposable PTY with kernel echo. The clock starts just before `insertText` and ends at the corresponding Metal drawable's `presentedTime`. A recent input allows one immediate draw when the visible view is idle. Output bursts continue to coalesce. A panel on a display reporting 120 Hz maximum produced the following two runs.

| Run | Valid echoes | Median | p95 | Missing or invalid presentation times | Extra frames in 1 s idle |
| --- | ---: | ---: | ---: | ---: | ---: |
| Development | 60 | 19.717 ms | 23.953 ms | 3 | 0 |
| Final core | 60 | 22.715 ms | 25.858 ms | 3 | 0 |

Six valid warmup samples per run precede the recorded samples. Missing or invalid timestamps are counted separately and excluded from percentiles. This excludes physical key travel, input-device scheduling, a real CLI, NEKYIA's session bridge and panel scanout. The refresh setting gives a ceiling. This test does not measure sustained frame rate.

### Incremental drawing

The Metal renderer reuses glyph instances for clean visible rows. Selection and scrollback bypass reuse. Cursor changes, palette changes, resizing and atlas replacement invalidate affected entries. With one dirty row in the 2160 × 1216 offscreen replay, three alternating pairs of 120 frames each gave the following median of run medians. The comparison used the same core, with the earlier Metal renderer from `b62405b` as the control.

| Interval | Earlier renderer | Row reuse |
| --- | ---: | ---: |
| Feed through CPU submission | 0.0360 ms | 0.0146 ms |
| Feed through GPU completion | 0.4188 ms | 0.4019 ms |

The CPU reduction is specific to sparse updates. GPU completion tails varied across runs. Neither interval includes display presentation.

### Independent PTYs

See [method and verification](multisession.md). The 120 × 32 grids each have 1,200 rows of history. Three measured trials follow one warmup. Each of the 123 session runs passed all 240 footer probes and the final screen check. The table gives medians across trials, with time from probe write to verified incremental snapshot. Peak RSS covers the single harness process with all PTY producers and terminal handles. These figures exclude independent holder processes, model execution and drawing.

| Concurrent PTYs | Median | p95 | p99 | Peak RSS | Aggregate MB/s |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 0.054 ms | 0.095 ms | 0.109 ms | 3.7 MiB | 27.12 |
| 10 | 0.364 ms | 0.774 ms | 1.100 ms | 13.4 MiB | 27.53 |
| 30 | 1.124 ms | 2.321 ms | 2.678 ms | 34.6 MiB | 27.46 |

### Single-session parser replay

The table gives median milliseconds for 100,000 updates after one warmup and five measured runs. Lower is faster. See [adapter setup](lab.md#reproduction). The adapters expose different VT subsets, memory layouts and language bindings. There is no graphical renderer, real CLI, PTY or network in this comparison.

| Stream | ICHOR | Ghostty VT 1.1.0 | alacritty_terminal 0.26.0 | kitty 0.51.1 |
| --- | ---: | ---: | ---: | ---: |
| Scrolling | 7.45 | 10.28 | 61.36 | 45.22 |
| Russian | 15.17 | 26.12 | 62.14 | 89.49 |
| Mixed | 20.60 | 28.83 | 68.06 | 88.05 |
| Progress | 10.87 | 18.54 | 38.37 | 31.67 |
| Repaint | 31.98 | 38.78 | 71.19 | 89.30 |

```sh
make library build/ichor-feed
python3 scripts/multisession.py --trials 3 --warmup 1 --compare --compare-runs 5 --compare-lines 100000
```

The macOS archive and header SHA-256 prefixes for the recorded multi-session run are `468a0dc96901c814` and `7ae387c995c9cfcd`. Use a local JSON report for a new machine. Run presentation and offscreen checks separately from CPU-heavy builds.
