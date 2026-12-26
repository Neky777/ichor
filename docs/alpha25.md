# ICHOR 0.6 · NEKYIA Alpha 22–25

## Scrollback and covered panes

A writable row needs its full width. A row entering history can give its allocation to the next writable row and keep a short prefix of cells. Unwritten positions still use the row's blank background. At 64 or more columns, newly archived rows up to half the screen width qualify. The ring reuses earlier prefixes as it wraps. Dense output and later reflow can use full-width allocations. The history limit still counts logical cell positions.

The following measurements were taken on one M1 Pro. They cover different processes and should not be added together.

| Workload | Before | After |
| --- | ---: | ---: |
| 12 headless grids retaining short logs, peak RSS | 119.77 MiB (0.5) | 27.39 MiB (0.6) |
| One 120 × 36 pane, Metal allocation | 18.25 MiB visible | 0.38 MiB covered |
| Same isolated pane, process footprint | 35.22 MiB visible | 10.45 MiB covered |

The first comparison runs the same [history workload](../benchmarks/history.c) against the two libraries in separate processes. Each 160 × 32 grid receives 12,000 identical 17-character lines with CRLF and retains 10,000 history rows. The fixture checks the oldest, middle and first visible rows, including trailing blanks. This is a short-line workload without PTYs, model processes, desktop UI or rendering. Rebuild against each checkout with the same fixture.

```sh
make library
cc -O2 -Ibuild benchmarks/history.c build/libichor.a -o build/history
build/history
```

The other two rows compare the same [Metal view](../tests/dormancy.mm) before and after occlusion on 0.6. A one-shot timer uses a two-second grace period. An initial handoff can finish while covered. Old frame completions cannot replace the recreated surface. The parser keeps consuming output, so the next render shows the current screen. AppKit occlusion, drawable caching and the process baseline vary by machine.

## Input and display coverage

- Color glyphs use four slots in the existing atlas with premultiplied channels. Monochrome glyphs keep the mask path. The [pixel test](../tests/color.mm) checks color, joined emoji, dim text and concealment. Glyph availability depends on macOS fonts.
- ICHOR handles more combining marks, presentation selectors and tagged sequences. The bounded cluster representation remains heuristic.
- Keypad and extended function keys follow the [kitty functional key table](https://sw.kovidgoyal.net/kitty/keyboard-protocol/) in disambiguation mode. Legacy applications keep their existing encoding. Full event reporting remains open.

```sh
make check
make build/ichor native-test metal-check
# Optional. Uses the locally installed CLIs and Vim with disposable homes.
python3 scripts/check-cli.py
```

The [synthetic checks](../tests/agent_cli.c) exercise agent-style redraws and edits with deterministic data. The separate CLI smoke check reads real help output for Codex, Claude Code, OpenCode, Grok and Cursor Agent, then types into a real Vim PTY and verifies the first screen row before closing. Neither check exercises authenticated model turns.

The NEKYIA host owns the [end-to-end echo and holder benchmarks](https://github.com/Neky777/nekyia-2.0/blob/main/docs/ichor.md#measure-a-build) and the [worker wait protocol](https://github.com/Neky777/nekyia-2.0/blob/main/docs/agents.md#wait-for-a-terminal-event). It uses the existing non-consuming event window. Ordinary ICHOR clients need no new polling loop.
