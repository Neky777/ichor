# ICHOR session protocol · v1

ICHOR reads terminal **output**. Feeding a command-shaped string paints characters into memory. This program never forwards the string to a shell. The embedding application controls the PTY separately.

## Replay modes

`build/ichor` reads raw bytes until EOF and writes a UTF-8 screen with one newline per visible row. Trailing unmarked spaces are trimmed. Use `--json` for the last frame. Use `--stream` for an initial snapshot and then one frame per input read. Buffering affects these boundaries. Use `--session` when an application must decide when to read changes. These three options are mutually exclusive.

| Setting | Default | Range |
| --- | --- | --- |
| `--cols` | 80 | 1–1024 |
| `--rows` | 24 | 1–512 |
| `--history` | 1200 | 0–100000 rows, capped at 2097152 history cells |

The CLI rejects out-of-range sizes. The Blood constructor and resize API clamp dimensions. The main history ring grows on demand. History is local to this process and disappears on exit. The alternate screen has no history.

## Local request loop

Send one UTF-8 JSON object followed by LF per request on stdin. Read one response line on stdout. The maximum encoded request size is 65536 bytes excluding LF. Oversized records are drained through the next LF. EOF discards an unfinished record with an error. Malformed requests leave the screen untouched. This local protocol has no network listener or access controls. The session owner is responsible for authorizing each consumer.

| Request | Response |
| --- | --- |
| `{"op":"feed","text":"hello\r\n"}` | Revision after parsing terminal output. Encode control bytes as JSON escapes. |
| `{"op":"frame"}` | Full visible screen |
| `{"op":"frame","since":2}` | Changed rows since a revision, or a new full screen |
| `{"op":"resize","cols":80,"rows":24}` | Current revision after changing the size |
| `{"op":"line","y":0}` | Revision and plain text of one visible row |
| `{"op":"history","y":0}` | Revision and plain text of the oldest retained row |
| `{"op":"cell","x":4,"y":0}` | Revision, scalar, first extra scalar, foreground, background and style bits |
| `{"op":"cluster","x":4,"y":0}` | Revision and full stored text of the visible cell, up to 16 Unicode scalars |

Rows and columns start at zero. An omitted coordinate defaults to zero. Use raw replay for arbitrary byte streams. The request loop accepts valid UTF-8 text after JSON decoding.

Errors include `invalid_request`, `invalid_utf8`, `invalid_size`, `outside_buffer`, `request_too_large`, `incomplete_request` and `unknown_operation`. Errors have one field named `error`.

## Applying frames

1. Start with `since=0` for each new process or after losing client state. Revisions only have meaning in the original terminal instance.
2. If `base=0`, discard the old grid and install all rows. Buffer switches, resize, reset, ring rotation and a future revision cause a full refresh.
3. Otherwise, apply a frame only when its base matches the client's last revision. Replace each listed row in full, including empty strings. A row can be dirty even when only its style changed.
4. Always update cursor, dimensions, alternate-screen state, history count and revision. An empty line list can still carry a cursor movement. Keep each reader's last revision independently.

A history index can change on scroll. Check the revision when reading multiple lines. The text view omits blank padding and continuation cells. It is unsuitable for inferring process state or command success. Text can contain sensitive content, including cells with the conceal attribute. Do not forward it indiscriminately.

## Cell representation

`scalar` is a Unicode scalar, with 0 reserved for the continuation of a wide glyph. The `mark` field is the first additional scalar, or 0 if none. Use `cluster` to retain all marks, modifiers and joiners. A wide continuation returns `""` and an empty column returns `" "`. For example, feeding `👩🏽‍💻A` to a fresh grid of at least three columns makes the cluster at column 0 the whole emoji, column 1 the continuation and column 2 the letter A. The high byte of each color is 0 for default, 1 for the low-byte palette index and 2 for RGB packed into the remaining 24 bits.

| Flag | Meaning |
| --- | --- |
| 1 | Bold |
| 2 | Faint |
| 4 | Italic |
| 8 | Underline |
| 16 | Blink |
| 32 | Inverse |
| 64 | Conceal |
| 128 | Strike |

## Reference points

The implementation follows a subset of [xterm control sequences](https://invisible-island.net/xterm/ctlseqs/ctlseqs.html). OSC, DCS, SOS, PM and APC bodies never become printable content. Unknown CSI commands and colon subparameters are ignored. The public Blood entry points are in [terminal.blood](../terminal.blood), [resize.blood](../resize.blood) and [output.blood](../output.blood).
