#![allow(dead_code)]
//! The window, headless:
//!
//! ```sh
//! PR_BOOK=book.txt PR_COVER=cover.png \
//!   cargo run --release -- --snap out.png --scene reading --size 900x600 --scale 2 --theme dark
//! ```
//!
//! It compiles the app's own modules. `PR_FIXTURE` names a state in `states/` (`fixtures::NAMES`; `@COVER@` in it becomes `PR_COVER`), `PR_BOOK` the text of the page (UTF-8, paragraphs on lines), `PR_AT` a
//! UTF-16 offset in it for the word, `PR_TITLEBAR` "height,lights" (default "52,78").

#[path = "../../src/events.rs"]
mod events;
#[path = "../../src/fixtures.rs"]
mod fixtures;
#[path = "../../src/glyphs.rs"]
mod glyphs;
#[path = "../../src/layout.rs"]
mod layout;
#[path = "../../src/model.rs"]
mod model;
#[path = "../../src/page.rs"]
mod page;
#[path = "../../src/text.rs"]
mod text;
#[path = "../../src/window.rs"]
mod window;

use page::{Colors, Page, Placement};
use rune::{App, AppSpec, Color, Tx};

fn size() -> (f32, f32) {
    let args: Vec<String> = std::env::args().collect();
    args.iter()
        .position(|a| a == "--size")
        .and_then(|i| args.get(i + 1))
        .and_then(|v| v.split_once('x'))
        .and_then(|(w, h)| Some((w.parse().ok()?, h.parse().ok()?)))
        .unwrap_or((900.0, 600.0))
}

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
    let mut s = Page { book, generation: 1, ..Page::default() };
    if let Some((h, l)) = std::env::var("PR_TITLEBAR").ok().as_deref().and_then(|v| v.split_once(',')).and_then(|(h, l)| Some((h.parse().ok()?, l.parse().ok()?))) {
        s.title_bar = (h, l);
    } else {
        s.title_bar = (52.0, 78.0);
    }
    if dark_theme() {
        s.colors = Colors { text: Color::WHITE.alpha(0.85), accent: Color::srgb_u8(255, 158, 10), background: Color::srgb_u8(30, 30, 30) };
    }
    s.set_viewport(size());
    let name = std::env::var("PR_FIXTURE").unwrap_or_else(|_| "reading".into());
    s.model = fixtures::model(&name, &std::env::var("PR_COVER").unwrap_or_default());
    s.follows = s.model.reader.as_ref().is_none_or(|r| r.follows);
    s.shade.word = (start, end - start);
    s.shade.sentence = (sentence_start, sentence_end);
    s.place = Some(Placement::Instant);
    s
}

fn dark_theme() -> bool { std::env::args().zip(std::env::args().skip(1)).any(|(a, b)| a == "--theme" && b == "dark") }

fn cover() -> String { std::env::var("PR_COVER").unwrap_or_default() }

macro_rules! scenes {
    ($($name:literal),*) => {
        /// One scene per fixture state: `--scene empty`, `--scene contents`, ...
        const SCENES: &[(&str, fn(&mut Page))] = &[$(($name, |s: &mut Page| {
            s.model = fixtures::model($name, &cover());
            s.follows = s.model.reader.as_ref().is_none_or(|r| r.follows);
        })),*];
    };
}
scenes!("contents", "contents-empty", "cover-paused", "cover-plain", "cover-playing", "credits", "drop", "empty", "importing", "loading", "long", "longword", "notice", "pick", "playing", "reading", "scrolled", "word");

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
    // `--settle` waits for the covers to decode.
    App::new(AppSpec::<Page> {
        scenes: SCENES,
        poll: Some(poll),
        ..AppSpec::new("Pocket Reader", size(), init, window::view)
    })
    .settle_ready(std::time::Duration::from_secs(5), |s: &Page| !s.images_waiting.get())
    .run();
}
