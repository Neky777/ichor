# Why ICHOR exists

A person types into one terminal while a team of agents works in a dozen others. A background job should keep running without a window. When the person comes back, the screen and the agent's account of it should agree. This is the workload we want to optimize.

The name connects ichor, the blood of the gods in Greek mythology, with NEKYIA and the Blood language.

## One screen, two consumers

The process owner feeds each output byte to a single authoritative state machine. A human client can render cells, styles and the cursor. An agent can request a bounded region or ask what changed after a revision. Both consumers can attach to a current snapshot. A slow or disconnected consumer must never stall the PTY.

Keep commands visible to the person. A screen is evidence of what a program displayed. Exit status, command boundaries and permission requests need explicit signals from the process owner, shell integration or agent. Treat terminal output as data. Replaying it must never execute it, open URLs, read the clipboard or emit a terminal reply to a real process.

## Keep the pieces independent

- **Core** — build our own parser, grid, history and change tracking in Blood. Keep windowing, network access and model calls out of this layer. Start with bounded memory and deterministic replay.
- **Sessions** — NEKYIA can retain its Rust PTY and transport code. A renderer can disconnect without owning the session lifecycle.
- **Front ends** — target macOS and Linux. Share the core across a NEKYIA pane, a standalone ICHOR terminal and headless tools. Use platform libraries for fonts and graphics where they help.
- **Agent access** — expose small, explicit reads. Keep histories local to the owning session. Do not broadcast transcripts or automatically send them to models.

## Evidence before adoption

Develop away from the live workspace. Feed the same synthetic streams to competing implementations and compare results across chunk boundaries, redraws, Unicode, resizes, alternate screens and reconnections. Use disposable PTYs and opt-in, sanitized workloads.

Measure input latency under load, resident memory, CPU, frame delivery and idle wakeups separately. Count the cost of background sessions. Record hardware, compiler, build mode and workload alongside each result. High refresh rates and dozens of active shells are goals to validate.

NEKYIA should only switch once compatibility, session recovery and performance justify it. Keep a reversible path while comparing in Terminal Lab. The repository remains private until its owner chooses otherwise.
