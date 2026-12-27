"""Render the README chart and print the full table from the recorded feed times."""

import json
from pathlib import Path
from statistics import median

root = Path(__file__).resolve().parents[1]
data = json.loads((root / "benchmarks/results/m1-pro-011-feed.json").read_text())
names = {"agent": "Agent output", "scroll": "ASCII scrolling", "russian": "Cyrillic",
         "mixed": "Mixed Unicode", "progress": "Progress line", "repaint": "TUI repaint"}
columns = ["ichor", "talos", "ghostty", "alacritty", "kitty"]
rows = {}
for key, name in names.items():
    samples = data["cases"][key]["milliseconds"]
    rows[key] = {col: median(samples[col]) for col in columns}
    print("|", name, "|", " | ".join(f"{rows[key][col]:.3f}" for col in columns), "|")

# One standard build per engine in the chart. The table includes both ICHOR builds.
engines = [("ichor", "ICHOR"), ("ghostty", "libghostty-vt"),
           ("alacritty", "alacritty_terminal"), ("kitty", "kitty Screen")]
agent = rows["agent"]
count = len(data["cases"]["agent"]["milliseconds"]["ichor"])
desc = ", ".join(f"{label} {agent[key]:.1f} ms" for key, label in engines)
svg = [f'''<svg xmlns="http://www.w3.org/2000/svg" width="960" height="388" viewBox="0 0 960 388"
     role="img" aria-labelledby="title desc">
<title id="title">Time to process {data["lines"]:,} synthetic agent updates</title>
<desc id="desc">{desc}. In-memory replay on Apple M1 Pro. Lower is better.</desc>
<rect width="960" height="388" rx="14" fill="#090a0c"/>
<g font-family="ui-monospace, Menlo, Consolas, monospace" fill="#eff0f4">
<text x="36" y="45" fill="#ffd067" font-size="16" letter-spacing="2">ICHOR</text>
<text x="924" y="45" text-anchor="end" fill="#b5b8c1" font-size="16">Apple M1 Pro</text>
<text x="34" y="92" font-family="-apple-system, Helvetica, Arial, sans-serif" font-size="32" font-weight="600">{data["lines"]:,} agent updates</text>
<text x="924" y="91" text-anchor="end" fill="#b5b8c1" font-size="17">Lower is better</text>''']

for tick in range(0, 101, 25):
    x = 266 + tick * 5.4
    svg.append(f'<path stroke="#2f3137" d="M{x:g} 149V323"/>')
    svg.append(f'<text x="{x:g}" y="136" text-anchor="middle" fill="#a5a8b1" font-size="15">{tick}</text>')
for i, (key, label) in enumerate(engines):
    y = 167 + i * 46
    text, ink = ("#ffd067", "#ffd067") if key == "ichor" else ("#e5e6ec", "#838792")
    svg.append(f'''<g font-size="19" fill="{text}">
<text x="36" y="{y+6}">{label}</text>
<rect x="266" y="{y-7}" width="{agent[key]*5.4:.2f}" height="14" rx="2" fill="{ink}"/>
<text x="924" y="{y+6}" text-anchor="end">{agent[key]:.1f} ms</text>
</g>''')
svg.append(f'''<text x="36" y="362" fill="#b5b8c1" font-size="16">In-memory replay  ·  Median of {count} runs  ·  No rendering or PTY I/O</text>
</g></svg>''')
(root / "docs/agent-replay.svg").write_text("\n".join(svg) + "\n")
