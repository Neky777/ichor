"""Headless kitty VT parser adapter, run inside official kitty via +runpy.

This file is benchmark-only code. It uses kitty.fast_data_types.Screen from the
upstream binary; no kitty source or terminal logic is bundled in this repository.
"""

import json
import sys
import time

from kitty.fast_data_types import Screen

COLS = 120
ROWS = 32
HISTORY = 1200
CHUNK = 16384


def parse_bytes(screen, data):
    """Mirror kitty_tests.base.parse_bytes using fast_data_types.Screen methods."""
    data = memoryview(data)
    while data:
        dest = screen.test_create_write_buffer()
        size = screen.test_commit_write_buffer(data, dest)
        data = data[size:]
        screen.test_parse_written_data()


def main():
    memory = "--memory" in sys.argv[1:]
    # A fresh Screen matching the ICHOR/vt100 adapter geometry and history cap.
    screen = Screen(None, ROWS, COLS, HISTORY, 10, 20, 0, None)
    revision = 1

    if memory:
        raw = sys.stdin.buffer.read()
        view = memoryview(raw)
        start = time.perf_counter_ns()
        for offset in range(0, len(view), CHUNK):
            parse_bytes(screen, view[offset:offset + CHUNK])
            revision += 1
        elapsed = time.perf_counter_ns() - start
    else:
        start = time.perf_counter_ns()
        stdin = sys.stdin.buffer
        while True:
            chunk = stdin.read(CHUNK)
            if not chunk:
                break
            parse_bytes(screen, chunk)
            revision += 1
        elapsed = time.perf_counter_ns() - start

    sys.stderr.write(str(elapsed))
    sys.stderr.flush()

    lines = [{"y": y, "text": str(screen.line(y))} for y in range(ROWS)]
    frame = {
        "version": 1,
        "base": 0,
        "revision": revision,
        "cols": screen.columns,
        "rows": screen.lines,
        "cursor_x": screen.cursor.x,
        "cursor_y": screen.cursor.y,
        "cursor_visible": bool(screen.cursor_visible),
        "alternate": bool(screen.is_using_alternate_linebuf()),
        "history_rows": screen.historybuf.count,
        "lines": lines,
    }
    sys.stdout.write(json.dumps(frame, ensure_ascii=False, separators=(",", ":")) + "\n")
    sys.stdout.flush()


if __name__ == "__main__":
    main()
