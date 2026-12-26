# Where should ICHOR parse terminal output?

A single parser cuts CPU time in memory. For a visible attached pane, changing how the grid crosses a process boundary can give back those savings. Alpha 21 retains the existing raw PTY attach protocol. Agent reads use the holder directly. The experiments here are local and do not change that protocol.

Run `make ownership`. Both programs generate synthetic ANSI and Unicode data. Each writes newline-delimited JSON. The samples below are from Apple M1 Pro, macOS arm64 and Blood 0.0.23. Timing and peak RSS vary across runs.

## Two consumers in one process

[ownership.c](../benchmarks/ownership.c) prefills 1,300 lines of a 120 × 32 terminal with a history limit of 1,200. Each trial processes 192 chunks of about 2 KiB. With two parsers each takes an incremental snapshot. With one parser a second grid copies the changed rows. Both variants also pass an untimed comparison of dirty masks, cursor and all cells against full snapshots at every step. CPU times are medians of nine runs per variant in alternating order, excluding setup and validation.

| Updates | Dirty rows | Two parsers | One parser |
| --- | ---: | ---: | ---: |
| Status line | 192 | 2.266 ms | 1.239 ms |
| Cursor only | 0 | 2.830 ms | 1.429 ms |
| Heavy scrolling | 6,144 | 5.260 ms | 2.653 ms |

Fresh child processes running just the scroll variant peaked at 4.09 MiB with two parsers and 3.11 MiB with one. These numbers include the benchmark itself. The in-process experiment deliberately takes two snapshots for the independent readers. A real holder does not export a grid on every packet.

## Holder and desktop in separate processes

[ownership_ipc.c](../benchmarks/ownership_ipc.c) sends 1,500 updates through a Unix socket pair with an acknowledgement after each update. The desktop builds a visible 100 × 32 grid. The holder checks its final view and every final styled cell against the desktop. The two parsers in `raw` receive identical text. The other paths use one parser. `rows` sends changed rows as native cells, while `spans` predicts scrolling from the archive counter and compares rows before sending only the range from the first changed cell to the last in each row.

| Workload | Delivery | Forward bytes | CPU total | Round trip p50 / p95 |
| --- | --- | ---: | ---: | ---: |
| Edit | raw | 111,000 | 16.89 ms | 8 / 19 µs |
| Edit | rows | 3,260,000 | 15.01 ms | 8 / 16 µs |
| Edit | spans | 484,880 | 14.20 ms | 7 / 18 µs |
| Scroll | raw | 100,500 | 26.32 ms | 15 / 29 µs |
| Scroll | rows | 94,338,000 | 82.53 ms | 49 / 92 µs |
| Scroll | spans | 1,581,120 | 33.42 ms | 19 / 35 µs |

Forward bytes include the length header. CPU sums user and system time in both processes including startup and final verification. Latency starts before feeding a generated packet and ends on acknowledgement. The JSON also includes separate process peak RSS values. On scroll the raw holder and desktop peaked at 2.72 and 2.50 MiB. The span pair peaked at 2.72 and 1.22 MiB. Peaks need not occur at the same time.

The two experiments have different workloads and should only be compared within each table. Neither includes Metal, remote networking, keyboard input or display refresh. The local packet layout omits history transfer, hyperlink tables, multi-scalar cluster payloads, terminal replies and reconnect recovery. It assumes one producer and a reader that acknowledges each update. A future shared-state design should also measure slow consumers, resizing, recovery and access to retained history before replacing a live attach path.
