// Benchmark-only adapter for the upstream alacritty_terminal crate.
// Feed timing only: preload stdin, then advance the real VT parser in 16384-byte chunks.
use alacritty_terminal::event::VoidListener;
use alacritty_terminal::grid::Dimensions;
use alacritty_terminal::index::{Column, Line};
use alacritty_terminal::term::cell::Flags;
use alacritty_terminal::term::{Config, Term, TermMode};
use alacritty_terminal::vte::ansi::Processor;
use serde_json::json;
use std::io::{self, Read};
use std::time::Instant;

const COLS: usize = 120;
const ROWS: usize = 32;
const HISTORY: usize = 1200;
const CHUNK: usize = 16_384;

struct Size;

impl Dimensions for Size {
    fn total_lines(&self) -> usize {
        ROWS
    }

    fn screen_lines(&self) -> usize {
        ROWS
    }

    fn columns(&self) -> usize {
        COLS
    }
}

fn row_text(term: &Term<VoidListener>, y: usize) -> String {
    let row = &term.grid()[Line(y as i32)];
    let mut text = String::with_capacity(COLS);

    for column in 0..COLS {
        let cell = &row[Column(column)];
        if cell
            .flags
            .intersects(Flags::WIDE_CHAR_SPACER | Flags::LEADING_WIDE_CHAR_SPACER)
        {
            continue;
        }
        text.push(cell.c);
        if let Some(extra) = cell.zerowidth() {
            text.extend(extra);
        }
    }

    while text.ends_with(' ') {
        text.pop();
    }
    text
}

fn main() -> io::Result<()> {
    let mut args = std::env::args().skip(1);
    if args.next().as_deref() != Some("--memory") || args.next().is_some() {
        eprintln!("usage: ichor-alacritty-reference --memory");
        std::process::exit(2);
    }

    let config = Config {
        scrolling_history: HISTORY,
        ..Config::default()
    };
    let mut terminal: Term<VoidListener> = Term::new(config, &Size, VoidListener);
    let mut parser: Processor = Processor::new();

    let mut input = io::stdin().lock();
    let mut data = Vec::new();
    input.read_to_end(&mut data)?;

    let start = Instant::now();
    let mut revision = 1_u64;
    for chunk in data.chunks(CHUNK) {
        parser.advance(&mut terminal, chunk);
        revision += 1;
    }
    let elapsed = start.elapsed().as_nanos();
    eprint!("{elapsed}");

    let mode = *terminal.mode();
    let grid = terminal.grid();
    let cursor = grid.cursor.point;
    let lines: Vec<_> = (0..ROWS)
        .map(|y| json!({ "y": y, "text": row_text(&terminal, y) }))
        .collect();

    let frame = json!({
        "version": 1,
        "base": 0,
        "revision": revision,
        "cols": COLS,
        "rows": ROWS,
        "cursor_x": cursor.column.0,
        "cursor_y": cursor.line.0,
        "cursor_visible": mode.contains(TermMode::SHOW_CURSOR),
        "alternate": mode.contains(TermMode::ALT_SCREEN),
        "history_rows": grid.history_size(),
        "lines": lines
    });
    println!("{frame}");
    Ok(())
}
