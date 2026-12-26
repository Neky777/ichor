// Benchmark-only adapter. Match the stream and final text frame of ICHOR.
// No renderer or NEKYIA runtime is included in either measurement.
use serde_json::json;
use std::io::{self, Read};
use std::num::NonZeroU16;

const WIDTH: u16 = 120;
const HEIGHT: u16 = 32;

fn main() -> io::Result<()> {
    let mut terminal = vt100::Parser::new(
        NonZeroU16::new(HEIGHT).unwrap(),
        NonZeroU16::new(WIDTH).unwrap(),
        1200,
    );
    let mut input = io::stdin().lock();
    const CHUNK: usize = 16384;
    let mut revision = 1_u64;
    if std::env::args().nth(1).as_deref() == Some("--memory") {
        let mut data = Vec::new();
        input.read_to_end(&mut data)?;
        let start = std::time::Instant::now();
        for chunk in data.chunks(CHUNK) {
            terminal.process(chunk);
            revision += 1;
        }
        eprint!("{}", start.elapsed().as_nanos());
    } else {
        let mut buf = [0u8; CHUNK];
        loop {
            let size = input.read(&mut buf)?;
            if size == 0 {
                break;
            }
            terminal.process(&buf[..size]);
            revision += 1;
        }
    }

    let screen = terminal.screen();
    let (y, x) = screen.cursor_position();
    let lines: Vec<_> = screen
        .rows(0, WIDTH)
        .enumerate()
        .map(|(i, text)| json!({"y": i, "text": text}))
        .collect();
    let frame = json!({
        "version": 1, "base": 0, "revision": revision, "cols": WIDTH, "rows": HEIGHT,
        "cursor_x": x, "cursor_y": y, "cursor_visible": !screen.hide_cursor(),
        "alternate": screen.alternate_screen(), "history_rows": screen.scrollback_len(),
        "lines": lines
    });
    println!("{frame}");
    Ok(())
}
