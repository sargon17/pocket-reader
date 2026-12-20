//! The reader's page: the whole book in one column, the word being read in the accent colour, the
//! rest shaded by distance, the line of the word kept on the reading line.

use std::rc::Rc;
use std::time::Instant;

use rune::{Color, ColorSpan, El, Family, ImageCache, Live, GrowthSpec, ScrollSpec, TextHighlight, TextStyle, Tx, col, text};

use crate::model::Model;
use crate::text::{BookText, Ink, Shade};

/// Where the line being read stays, from the top of the page.
pub const READING_LINE: f32 = 0.42;
/// The longest line, for an easy read in a wide window.
pub const COLUMN: f32 = 660.0;
/// The smallest margin left and right of the column.
pub const MARGIN: f32 = 28.0;
/// The scroll that follows the word: a little under the time between two lines read aloud.
pub const FOLLOW_SECONDS: f64 = 0.35;

pub const PAGE: &str = "page";
pub const WORD: &str = "word";

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Colors {
    pub text: Color,
    pub accent: Color,
    pub background: Color,
}

impl Default for Colors {
    fn default() -> Self {
        Colors { text: Color::BLACK.alpha(0.85), accent: Color::srgb_u8(194, 64, 13), background: Color::WHITE }
    }
}

/// A scroll from one offset to another on the AppKit page's curve.
#[derive(Clone, Copy, Debug)]
pub struct Glide {
    pub from: f32,
    pub to: f32,
    pub start: Instant,
}

impl Glide {
    /// The offset at `now`, and whether the glide has landed.
    pub fn at(&self, now: Instant) -> (f32, bool) {
        let t = (now.duration_since(self.start).as_secs_f64() / FOLLOW_SECONDS).clamp(0.0, 1.0);
        let eased = cubic_bezier(0.45, 0.0, 0.2, 1.0, t) as f32;
        (self.from + (self.to - self.from) * eased, t >= 1.0)
    }
}

pub struct Page {
    pub book: BookText,
    /// Changes with each new text, so the rows know their keys are new.
    pub generation: u64,
    pub shade: Shade,
    pub text_size: f32,
    pub colors: Colors,
    /// The window's size in points.
    pub viewport: (f32, f32),
    /// The page's pane: the window right of the sidebar and below the header. The reading line and
    /// the column are measured in it.
    pub pane: (f32, f32),
    /// Whether the page keeps the word on the reading line: off at once on a hand scroll, and
    /// otherwise as `model.reader.follows` says when Swift changes it.
    pub follows: bool,
    pub reduce_motion: bool,
    /// Set when the word or the page moved and the word's line has to go back on the reading line.
    pub place: Option<Placement>,
    /// Where the follow scroll is going, once the word's line was measured after layout.
    pub measured: Option<Measured>,
    pub glide: Option<Glide>,
    /// The serif the text is set in, once registered (`use_font`); the sans slot until then.
    pub family: Family,
    /// What Swift last sent through `pr_ui_set_state`.
    pub model: Model,
    /// Height of the title bar and width its traffic lights take, from `pr_ui_set_title_bar`.
    pub title_bar: (f32, f32),
    /// Events the views raised; `lib.rs` hands them to Swift after the call that caused them.
    pub outbox: Vec<Out>,
    /// The screen's scale, for decoding covers at their size.
    pub scale: f32,
    pub images: ImageCache,
    /// The scrubber's place while the thumb is dragged (0...1).
    pub scrub: Option<f64>,
    pub scrub_hover: bool,
    /// A control took the click that is going on, so it is not a click on a word of the page.
    pub swallow: bool,
    /// The pointer left the view during a scrub, which then went to its place: ignore the rest of it.
    pub scrub_ended: bool,
    /// The last pointer position, for a menu whose control has no layout yet.
    pub pointer: (f32, f32),
    /// The spinner's turn in radians, set each frame while the importing overlay shows.
    pub spin: Live<f32>,
    /// Set while building the view when a cover is still being decoded (the headless preview waits).
    pub images_waiting: std::cell::Cell<bool>,
    /// The reader's header and control bar: shown, fading or hidden (chrome.rs).
    pub chrome: crate::chrome::Chrome,
    /// The sidebar sliding in or out.
    pub sidebar: Sidebar,
    /// The time on the clock `chrome` uses, as of the last input or frame.
    pub now: f64,
}

/// How long the sidebar slides when its toolbar button is clicked (a key or the menu: at once).
pub const SIDEBAR_SLIDE: f64 = 0.2;

/// The sidebar's share of its width, 0 hidden to 1 shown, and its slide.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Sidebar {
    pub from: f32,
    pub to: f32,
    pub start: f64,
    /// The toolbar button was clicked: the next change Swift sends slides.
    pub slide_next: bool,
}

impl Default for Sidebar {
    fn default() -> Self { Sidebar { from: 1.0, to: 1.0, start: 0.0, slide_next: false } }
}

impl Sidebar {
    /// The share at `now`, on a 200 ms ease-out.
    pub fn at(&self, now: f64) -> f32 {
        if self.from == self.to { return self.to; }
        let t = ((now - self.start) / SIDEBAR_SLIDE).clamp(0.0, 1.0);
        if t >= 1.0 { return self.to; }
        self.from + (self.to - self.from) * cubic_bezier(0.23, 1.0, 0.32, 1.0, t) as f32
    }

    pub fn sliding(&self, now: f64) -> bool { self.from != self.to && now - self.start < SIDEBAR_SLIDE }

    /// Shown or hidden from `now`: sliding from where it is, or at once.
    pub fn go(&mut self, shown: bool, now: f64, slide: bool) {
        let to = if shown { 1.0 } else { 0.0 };
        if self.to == to { return; }
        self.from = if slide { self.at(now) } else { to };
        self.to = to;
        self.start = now;
    }
}

/// An event for Swift: kind, a, b, text.
pub type Out = (u32, i64, i64, Option<String>);

/// The system serif, New York. Its family is hidden from the font lists, so it is registered from
/// its file.
pub const SERIF_FILE: &str = "/System/Library/Fonts/NewYork.ttf";

/// Registers the font file at `path` and sets the page in its family. False when it can't be read.
pub fn use_font(s: &mut Page, tx: &mut Tx, path: &str) -> bool {
    let Ok(bytes) = std::fs::read(path) else { return false };
    let Some(name) = tx.add_font(bytes).into_iter().next() else { return false };
    s.family = Family::intern(&name);
    true
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Placement {
    Animated,
    Instant,
}

#[derive(Clone, Copy, Debug)]
pub struct Measured {
    pub offset: f32,
    pub target: f32,
}

impl Default for Page {
    fn default() -> Self {
        Page {
            book: BookText::default(),
            generation: 0,
            shade: Shade::default(),
            text_size: 19.0,
            colors: Colors::default(),
            viewport: (800.0, 600.0),
            pane: (800.0, 600.0),
            follows: true,
            reduce_motion: false,
            place: None,
            measured: None,
            glide: None,
            family: Family::Sans,
            model: Model::default(),
            title_bar: (28.0, 78.0),
            outbox: Vec::new(),
            scale: 2.0,
            images: ImageCache::new(std::sync::Arc::new(|| {})),
            scrub: None,
            scrub_hover: false,
            swallow: false,
            scrub_ended: false,
            pointer: (0.0, 0.0),
            spin: Live::new(0.0),
            images_waiting: std::cell::Cell::new(false),
            chrome: crate::chrome::Chrome::default(),
            sidebar: Sidebar::default(),
            now: 0.0,
        }
    }
}

impl Page {
    /// The header's height: the title bar's, or a default one.
    pub fn header(&self) -> f32 { self.title_bar.0.max(crate::layout::MIN_HEADER) }

    /// Sets the window's size and works out the page's pane.
    pub fn set_viewport(&mut self, viewport: (f32, f32)) {
        self.viewport = viewport;
        self.pane = crate::layout::pane(viewport, self.header(), self.sidebar_width());
    }

    /// The sidebar's width as drawn now: its full width times its share while it slides.
    pub fn sidebar_width(&self) -> f32 { (crate::layout::sidebar_width(self.viewport.0) * self.sidebar.at(self.now)).round() }

    pub fn emit(&mut self, kind: u32, a: i64, b: i64, text: Option<String>) { self.outbox.push((kind, a, b, text)); }

    pub fn font(&self) -> TextStyle {
        // New York, the system serif, as the AppKit page asks for with `.serif` design.
        TextStyle::new(self.text_size, 400.0).family(self.family).lh(self.line_height())
    }

    /// The font's own line plus the AppKit page's line spacing (0.4 of the size).
    pub fn line_height(&self) -> f32 { (self.text_size * 1.2 + self.text_size * 0.4).round() }

    pub fn paragraph_gap(&self) -> f32 { (self.text_size * 0.8).round() }

    pub fn column_width(&self) -> f32 { COLUMN.min(self.pane.0 - 2.0 * MARGIN).max(1.0) }

    /// An estimate of a paragraph's height before it is laid out, so the scroller is about right.
    fn estimate(&self, i: usize) -> f32 {
        let chars = self.book.paragraphs.get(i).map_or(0, |p| p.len16) as f32;
        let per_line = (self.column_width() / (self.text_size * 0.47)).max(1.0);
        (chars / per_line).ceil().max(1.0) * self.line_height()
    }

    fn row(&self, i: usize) -> El {
        // The virtual list asks by index; a stale index (the text just changed) draws nothing.
        let Some(p) = self.book.paragraphs.get(i) else { return col() };
        let base = self.colors.text;
        let spans: Rc<[ColorSpan]> = self
            .shade
            .runs(p)
            .into_iter()
            .map(|(range, ink)| {
                let color = match ink {
                    Ink::Spoken => self.colors.accent,
                    Ink::Text(strength) => base.alpha(base.a * strength),
                };
                ColorSpan::new(range.start as u32, range.end as u32, color)
            })
            .collect();
        let mut row = text(Rc::clone(&p.text)).font(self.font()).color(base).wrap().w_full().color_spans_shared(spans);
        // The word carries a keyed, invisible highlight: where it is drawn, for the follow scroll.
        if let Some((_, range)) = self.book.locate_range(self.shade.word.0..self.shade.word.0 + self.shade.word.1.max(1)).filter(|(at, _)| *at == i) {
            row = row.text_highlight(TextHighlight::new(range, Color::TRANSPARENT).key(WORD));
        }
        row
    }
}

/// The page: the scrolling column of the book's paragraphs, filling its parent.
pub fn content(s: &Page) -> El {
    let (_, h) = s.pane;
    let rows = col()
        .key("rows")
        .w_full()
        .max_w(COLUMN + 2.0 * MARGIN)
        .px(MARGIN)
        // Room for the first and the last line to reach the reading line.
        .pt((h * READING_LINE).round())
        .pb((h * (1.0 - READING_LINE)).round())
        .gap(s.paragraph_gap())
        .growth(GrowthSpec::default())
        .virtual_rows_version((s.generation, s.book.paragraphs.len()))
        .virtual_row_estimates(|s: &Page, i| s.estimate(i))
        .virtual_rows_key_with(
            s.book.paragraphs.len(),
            s.line_height() * 3.0,
            |_: &Page, i, emit| emit(&format!("p{i}")),
            |s: &Page, i| s.row(i),
        );
    // The text fades out over its top 24 points, where it goes under the header.
    col().key(PAGE).w_full().h_full().items_center().scroll(ScrollSpec { stick_bottom: false }).mask_fade_y(24.0 / h.max(1.0), 0.0).child(rows)
}

/// Asks for the word's line to be put on the reading line in this transaction: at once, or measured
/// after layout and then glided to (`Page::measured`).
pub fn place(s: &mut Page, tx: &mut Tx) {
    let Some(how) = s.place.take() else { return };
    if !s.follows || s.book.is_empty() { return; }
    let Some((i, _)) = s.book.locate(s.shade.word.0) else { return };
    let line = (s.pane.1 * READING_LINE).round();
    if how == Placement::Instant || s.reduce_motion {
        s.glide = None;
        tx.scroll_key_center_at(format!("p{i}/{WORD}"), line);
        return;
    }
    tx.read_highlights_after_layout(PAGE, [WORD], move |s: &mut Page, batch, tx| {
        tx.live_only();
        match batch.highlights.first().and_then(|h| h.as_ref()) {
            Some(h) if batch.viewport_rect.is_some() => {
                let rect = h.lines.first().copied().unwrap_or(h.viewport_rect);
                let offset = batch.scroll_offset[1];
                let target = (offset + rect[1] + rect[3] / 2.0 - line).clamp(0.0, batch.scroll_max[1].max(0.0));
                s.measured = Some(Measured { offset, target });
            }
            // Not laid out (far away): jump there.
            _ => {
                s.glide = None;
                tx.scroll_key_center_at(format!("p{i}/{WORD}"), line);
            }
        }
    });
}

/// The UTF-16 offset (in the whole text) of the character at window point (`x`, `y`), or of the
/// nearest one: where a click on the page goes.
pub fn offset_at(rt: &rune::Runtime<Page>, x: f32, y: f32) -> Option<usize> {
    let hit = rt.text_at_in(PAGE, x, y, true)?;
    let i: usize = hit.key()?.strip_prefix('p')?.parse().ok()?;
    let book = &rt.state.book;
    (i < book.paragraphs.len()).then(|| book.offset16(i, hit.offset()))
}

/// `cubic-bezier(x1, y1, x2, y2)` at time `t`, as Core Animation's timing functions.
pub fn cubic_bezier(x1: f64, y1: f64, x2: f64, y2: f64, t: f64) -> f64 {
    let bez = |a: f64, b: f64, u: f64| 3.0 * a * u * (1.0 - u).powi(2) + 3.0 * b * u * u * (1.0 - u) + u.powi(3);
    // Solve x(u) = t by bisection: 30 steps are far below a pixel.
    let (mut lo, mut hi) = (0.0, 1.0);
    for _ in 0..30 {
        let mid = (lo + hi) / 2.0;
        if bez(x1, x2, mid) < t { lo = mid } else { hi = mid }
    }
    bez(y1, y2, (lo + hi) / 2.0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use rune::{Env, Runtime};

    fn book() -> String {
        (0..400).map(|i| format!("Paragraph {i}: “It is a truth universally acknowledged,” said he — that a single man in possession of a good fortune must be in want of a wife.")).collect::<Vec<_>>().join("\n")
    }

    fn view(s: &Page, _: &mut rune::Cx<Page>) -> El {
        col().w_full().h_full().fill(s.colors.background).child(content(s))
    }

    fn runtime() -> Runtime<Page> {
        let text = book();
        let state = Page { book: BookText::new(&text), generation: 1, viewport: (800.0, 600.0), pane: (800.0, 600.0), ..Page::default() };
        let mut rt = Runtime::new(state, view, (800.0, 600.0), Env::new(false, 2.0));
        rt.frame(0.0);
        rt
    }

    fn word_at(rt: &mut Runtime<Page>, offset: usize, how: Placement) {
        rt.update(|s, tx| {
            s.shade.word = (offset, 4);
            s.shade.sentence = (offset, offset + 40);
            s.place = Some(how);
            place(s, tx);
        });
        rt.frame(1.0 / 60.0);
        rt.frame(1.0 / 60.0);
    }

    #[test]
    fn the_word_is_measured_after_layout_for_the_glide() {
        let mut rt = runtime();
        word_at(&mut rt, 0, Placement::Instant);
        let p = rt.state.book.paragraphs[3].start16;
        word_at(&mut rt, p, Placement::Animated);
        let m = rt.state.measured.expect("measured");
        assert!(m.target > m.offset + 50.0, "{m:?}");
    }

    #[test]
    fn measured_like_the_app() {
        let text = book();
        let state = Page { book: BookText::new(&text), generation: 1, viewport: (349.0, 476.0), pane: (349.0, 476.0), ..Page::default() };
        let mut rt = Runtime::new(state, view, (349.0, 476.0), Env::new(true, 1.0));
        rt.frame(0.0);
        rt.update(|s, tx| { assert!(use_font(s, tx, SERIF_FILE)); });
        rt.frame(1.0 / 60.0);
        let p = rt.state.book.paragraphs[100].start16;
        word_at(&mut rt, p, Placement::Instant);
        for _ in 0..3 { rt.frame(1.0 / 60.0); }
        for k in 1..6 {
            word_at(&mut rt, p + k * 30, Placement::Animated);
            let m = rt.state.measured.take();
            assert!(m.is_some(), "word {k}: {m:?}");
        }
    }

    #[test]
    fn the_glide_moves_the_page() {
        let mut rt = runtime();
        let p = rt.state.book.paragraphs[100].start16;
        word_at(&mut rt, p, Placement::Instant);
        for _ in 0..3 { rt.frame(1.0 / 60.0); }
        let p = rt.state.book.paragraphs[103].start16;
        word_at(&mut rt, p, Placement::Animated);
        let m = rt.state.measured.take().expect("measured");
        for y in [m.offset + (m.target - m.offset) / 2.0, m.target] {
            rt.update(|_, tx| { tx.live_only(); tx.scroll_to_instant(PAGE, 0.0, y); });
            rt.frame(1.0 / 60.0);
        }
        let hit = rt.text_at_in(PAGE, 400.0, 600.0 * READING_LINE, true).expect("text on the reading line");
        assert_eq!(hit.key(), Some("p103"), "{m:?}");
    }

    #[test]
    fn an_instant_placement_puts_the_word_on_the_reading_line() {
        let mut rt = runtime();
        let p = rt.state.book.paragraphs[200].start16;
        word_at(&mut rt, p, Placement::Instant);
        for _ in 0..5 { rt.frame(1.0 / 60.0); }
        let hit = rt.text_at_in(PAGE, 400.0, 600.0 * READING_LINE, true).expect("text on the reading line");
        assert_eq!(hit.key(), Some("p200"));
    }

    #[test]
    fn a_click_gives_the_utf16_offset_of_the_word_after_curly_quotes() {
        let mut rt = runtime();
        let text: Vec<u16> = book().encode_utf16().collect();
        let p = rt.state.book.paragraphs[200].start16;
        word_at(&mut rt, p, Placement::Instant);
        for _ in 0..5 { rt.frame(1.0 / 60.0); }
        let said: Vec<u16> = "said".encode_utf16().collect();
        let line = 600.0 * READING_LINE;
        let hits: Vec<usize> = (0..400).filter_map(|x| offset_at(&rt, x as f32 * 2.0, line)).collect();
        assert!(hits.iter().all(|&o| o >= p && o < p + rt.state.book.paragraphs[200].len16 + 1));
        assert!(hits.iter().any(|&o| text[o..].starts_with(&said)), "a click lands on the start of “said”");
    }
}
