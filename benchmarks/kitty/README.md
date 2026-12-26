# kitty feed adapter

Use the official [kitty 0.51.1 macOS disk image](https://github.com/kovidgoyal/kitty/releases/download/v0.51.1/kitty-0.51.1.dmg). Our copy had SHA-256 `7a1c492103d7e5ff825351bdda1833bdf6f95d33da9e1ae22e52f61cc5ec013e`. Copy `kitty.app` from the mounted image to `.work/kitty/vendor/`, or export `ICHOR_KITTY_EXE` pointing to an existing `kitty.app/Contents/MacOS/kitty`.

From the repository root, run a short validation.

```sh
make build/ichor-feed
python3 scripts/bench.py --memory --engine kitty=benchmarks/kitty/ichor-kitty-reference --lines 2000 --runs 1
```

The wrapper uses `+runpy` and kitty's own `fast_data_types.Screen`. The timer includes crossing from Python into the native test write buffer, copying each chunk, committing it and parsing it. It excludes startup, reading stdin and serializing the viewport. This path bypasses kitty's normal GUI, configuration and PTY event loop. The internal test hooks can change between releases.
