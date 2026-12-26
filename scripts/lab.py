"""Print a 120x32 ANSI report from the recorded M1 Pro baseline."""

import json
import sys
from pathlib import Path
from statistics import median

results = Path(__file__).resolve().parents[1] / "benchmarks" / "results"
feed = json.loads((results / "m1-pro-02-feed.json").read_text())
load = json.loads((results / "m1-pro-02-load.json").read_text())
pty = load["pty"][-1]
gpu = load["metal"]
white, grey, dim, red = "f4f4f1", "b4b4b9", "87878f", "ff624a"
screen = ["\033[2J\033[H"]


def put(x, y, s, ink=white, bold=False, fill=False):
    r, g, b = bytes.fromhex(ink)
    color = 48 if fill else 38
    screen.append(f"\033[{y};{x}H\033[0;{int(bold)};{color};2;{r};{g};{b}m{s}")


def right(y, s, ink=grey):
    put(117 - len(s), y, s, ink)


letters = [
    ("111", "010", "010", "010", "111"),
    ("01111", "10000", "10000", "10000", "01111"),
    ("10001", "10001", "11111", "10001", "10001"),
    ("01110", "10001", "10001", "10001", "01110"),
    ("11110", "10001", "11110", "10010", "10001"),
]
for y in range(5):
    for x, bit in enumerate("0".join(letter[y] for letter in letters)):
        if bit == "1":
            put(5 + x * 2, 3 + y, "  ", white, fill=True)

right(3, "TERMINAL LAB    /    0.2.0-dev", white)
right(5, f"{load['cpu']}    /    {load['platform']}")
right(7, "BLOOD 0.0.23    +    METAL", red)
put(5, 10, "01   HEADLESS REPLAY", white, True)
right(10, f"{feed['lines']:,} updates    /    7 runs    /    median ms")
put(5, 12, "Workload", dim)
columns = [(47, "ichor", "ICHOR"), (64, "ghostty", "Ghostty"), (81, "alacritty", "Alacritty"),
           (98, "kitty", "kitty"), (116, "vt100", "vt100")]
for edge, _, name in columns:
    put(edge-len(name)+1, 12, name, red if name == "ICHOR" else grey, True)
for y, (name, title) in enumerate([("scroll", "ASCII scroll"), ("russian", "Cyrillic"),
                                   ("mixed", "Mixed Unicode"), ("progress", "Progress line"),
                                   ("repaint", "TUI redraw")], 14):
    put(5, y, title, grey)
    for edge, key, _ in columns:
        value = f"{median(feed['cases'][name]['milliseconds'][key]):.2f}"
        put(edge-len(value)+1, y, value, red if key == "ichor" else white, key == "ichor")

put(5, 21, f"02   {pty['sessions']} LOCAL PTYs", white, True)
put(66, 21, "03   OFFSCREEN METAL", white, True)
for y, (a, b, c, d) in enumerate([
    ("Peak RSS, v0.1", f"{median(pty['peak_rss_before_bytes']) / 2**20:.1f} MiB",
     "Target", f"{gpu['width']} × {gpu['height']}"),
    ("Peak RSS, v0.2", f"{median(pty['peak_rss_bytes']) / 2**20:.1f} MiB",
     "Completed frames", str(gpu["frames"])),
    ("Echo to grid, p95", f"{pty['p95_ms']:.3f} ms",
     "Update to GPU, p95", f"{gpu['p95_ms']:.3f} ms"),
], 23):
    put(5, y, a, grey)
    put(52-len(b), y, b)
    put(66, y, c, grey)
    right(y, d, white)
put(5, 28, "2026-12-27     Synthetic replay     /     See docs/lab.md for scope and raw samples.", dim)
put(5, 30, "❯", red, True)
screen.append("\033[0m\033[30;7H")
sys.stdout.buffer.write("".join(screen).encode("utf-8"))
