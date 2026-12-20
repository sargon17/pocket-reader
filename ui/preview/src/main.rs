#![allow(dead_code)]
//! The reader's page, headless: `PR_BOOK=book.txt cargo run -- --snap page.png --scene dark`.
//! It compiles the app's own page modules, with a book from `PR_BOOK` (UTF-8, paragraphs on lines).

#[path = "../../src/page.rs"]
mod page;
#[path = "../../src/text.rs"]
mod text;

use page::{Colors, Page, Placement};
use rune::{AppSpec, Color, Tx};

fn init() -> Page {
    let path = std::env::var("PR_BOOK").unwrap_or_default();
    let body = std::fs::read_to_string(&path).unwrap_or_else(|_| "No book: set PR_BOOK.".into());
    let book = text::BookText::new(&body);
    // A word some way in, and its sentence up to the next full stop.
    let at = std::env::var("PR_AT").ok().and_then(|v| v.parse().ok()).unwrap_or(40_000).min(book.len16.saturating_sub(1));
    let whole: Vec<u16> = body.encode_utf16().collect();
    let is_space = |u: u16| u == b' ' as u16 || u == b'\n' as u16;
    let mut start = at;
    while start > 0 && !is_space(whole[start - 1]) { start -= 1; }
    let mut end = start;
    while end < whole.len() && !is_space(whole[end]) { end += 1; }
    let mut sentence_start = start;
    while sentence_start > 0 && whole[sentence_start - 1] != b'.' as u16 && whole[sentence_start - 1] != b'\n' as u16 { sentence_start -= 1; }
    let mut sentence_end = end;
    while sentence_end < whole.len() && whole[sentence_end - 1] != b'.' as u16 && whole[sentence_end] != b'\n' as u16 { sentence_end += 1; }
    let mut s = Page { book, generation: 1, viewport: (1040.0, 640.0), ..Page::default() };
    s.shade.word = (start, end - start);
    s.shade.sentence = (sentence_start, sentence_end);
    s.place = Some(Placement::Instant);
    s
}

fn light(_: &mut Page) {}

fn dark(s: &mut Page) {
    s.colors = Colors { text: Color::WHITE.alpha(0.85), accent: Color::srgb_u8(255, 158, 10), background: Color::srgb_u8(30, 30, 30) };
}

fn poll(s: &mut Page, _: f64, tx: &mut Tx) -> bool {
    if s.family == rune::Family::Sans {
        let path = std::env::var("PR_FONT").unwrap_or_else(|_| page::SERIF_FILE.into());
        eprintln!("font {path}: {}", page::use_font(s, tx, &path));
    }
    let placing = s.place.is_some();
    page::place(s, tx);
    placing
}

fn main() {
    rune::run(AppSpec::<Page> {
        scenes: &[("light", light), ("dark", dark)],
        poll: Some(poll),
        ..AppSpec::new("Page", (1040.0, 640.0), init, page::view)
    });
}
