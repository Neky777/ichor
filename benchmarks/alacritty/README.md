# Alacritty feed adapter

Build the locked Rust release from the repository root with a toolchain supporting edition 2024.

```sh
CARGO_TARGET_DIR="$PWD/.work/alacritty/target" \
  cargo build --release --locked -j 2 --manifest-path benchmarks/alacritty/Cargo.toml
make build/ichor-feed
python3 scripts/bench.py --memory \
  --engine alacritty=.work/alacritty/target/release/ichor-alacritty-reference --lines 2000 --runs 1
```

`alacritty_terminal` 0.26.0 supplies the terminal and its re-exported `vte::ansi::Processor`. The adapter sets 1,200 history rows and leaves other settings at their defaults. An empty listener discards events. Timing covers the parser loop over preloaded 16 KiB chunks. The final visible lines are read from the active grid with wide-cell spacers skipped, combining marks preserved and trailing spaces trimmed.
