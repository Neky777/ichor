"""Render the README example with the local ICHOR session and Metal binaries."""

import json
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
demo = subprocess.check_output(["./scripts/demo.sh"], cwd=root, text=True)
responses = (json.loads(line) for line in demo.splitlines() if line.startswith("{"))
before, delta = (frame for frame in responses if "lines" in frame)
change, = delta["lines"]
screen = ["\033[2J\033[?25l"]
white, grey, muted, gold = "f4f4f6", "a9a9b1", "868691", "ffd067"


def put(col, row, text, ink=white, background="000000"):
    fg = ";".join(map(str, bytes.fromhex(ink)))
    bg = ";".join(map(str, bytes.fromhex(background)))
    screen.append(f"\033[{row};{col}H\033[0;38;2;{fg};48;2;{bg}m{text}")


def frame(col, title, revision, rows):
    put(col, 11, title, white)
    put(col + 35, 11, f"rev. {revision:02}", grey)
    for line in rows:
        y, text = line["y"], line["text"]
        active = y == change["y"]
        bg = "252015" if active else "121214"
        for offset in range(3):
            put(col, 13 + y * 3 + offset, " " * 42, white, bg)
        put(col + 2, 14 + y * 3, f"{y:02}", gold if active else muted, bg)
        put(col + 9, 14 + y * 3, text, gold if active else white, bg)


put(6, 4, "I C H O R", gold)
put(6, 6, "$ build/ichor --cols 24 --rows 3 --session")
put(93, 4, "S E S S I O N   /   01", grey)
put(93, 6, "METAL        120 x 32", muted)
frame(6, "Screen", before["revision"], before["lines"])
frame(73, "Changed rows", delta["revision"], delta["lines"])
put(52, 17, "----  feed  ---->", gold)
put(6, 24, '{"op":"frame"}', grey)
put(73, 24, '{"op":"frame","since":' + str(delta["base"]) + '}', grey)
put(6, 29, "Response", muted)
put(18, 29, '"lines": ' + json.dumps(delta["lines"], separators=(",", ":")), gold)
put(93, 29, f"1 row sent  /  {before['rows']} rows", grey)
subprocess.run(["build/ichor-metal", "--png", "build/session.png"], cwd=root,
               input="".join(screen).encode(), check=True)
